import Combine
import SwiftUI
import DoBearCore
import DoBearAI

/// One item in the coach thread: a chat turn or a reviewable result.
enum CoachItem: Identifiable {
  case user(UUID, String)
  case coach(UUID, String)
  case plan(UUID, ChangeSet)
  case tasks(UUID, [TaskItem])
  case milestones(UUID, [MilestoneDraft])
  case review(UUID, String, [String])
  /// "What’s changed": what happened since the owner last looked. Computed on the device when it shows.
  case catchUp(UUID)
  var id: UUID {
    switch self {
    case .user(let id, _), .coach(let id, _), .plan(let id, _), .tasks(let id, _), .milestones(let id, _), .review(let id, _, _), .catchUp(let id): id
    }
  }
}

/// The coach thread for this app session. Owned by `AppEnvironment` so it survives tab switches.
/// Memory only: never written to disk. Request bookkeeping (which chat a reply belongs to, failed messages,
/// unread) lives in `CoachChatState` so it can be tested without SwiftUI.
@MainActor final class CoachConversation: ObservableObject {
  @Published var items: [CoachItem] = []
  @Published var tab = CoachTab.chat
  @Published private(set) var state = CoachChatState()
  /// Kept here (not in the view) so a reply that lands after a tab switch still reaches the thread.
  let runner = CoachRunner()
  /// Ask before sending once per chat (owner, 2026-11-30).
  let approvals = CoachApprovalMemory()
  private var closing: AnyCancellable?
  init() {
    runner.approvals = approvals
    runner.noticeWhenAway = true
    // Watched here, not in the page: the page isn't redrawn when only the runner changes.
    closing = runner.$preview.dropFirst().filter { $0 == nil }.receive(on: DispatchQueue.main).sink { [weak self] _ in
      guard let self, runner.preview == nil else { return }
      previewClosed()
    }
  }
  /// Sent messages that got no reply (request failed or was cancelled); each offers a retry.
  var failed: Set<UUID> { state.failed }
  /// The message awaiting a reply.
  var pending: UUID? { state.pending }
  /// A reply or failure landed while the owner was on another screen.
  var unread: Bool { state.unread }
  struct Retry { var shown: String; var question: String; var facts: [CoachFact] }
  var retries: [UUID: Retry] = [:]

  /// What each reply proposed, so the next message knows whether it was kept, discarded or is still waiting.
  struct Proposed { let id: UUID; let lines: [String]; let targets: Set<UUID>; var changes: [UUID] = []; var bookings: [UUID: Block] = [:] }
  private var proposed: [UUID: Proposed] = [:]
  /// Pages behind a reply that searched the web. Empty = it searched for nothing it could name.
  private(set) var sources: [UUID: [URL]] = [:]

  var history: [CoachTurn] { turns(of: items) }
  /// History with the outcome of each proposal: "[You proposed: … Kept.]".
  func history(in store: DataStore) -> [CoachTurn] {
    items.compactMap { item in
      switch item {
      case .user(let id, let t): return failed.contains(id) ? nil : CoachTurn(.user, t)
      case .coach(let id, let t):
        let online = sources[id]?.isEmpty == false
        guard let p = proposed[id] else { return CoachTurn(.coach, t, online: online) }
        let record = (store.data.appliedSuggestions ?? []).last { ($0.changeSetId == p.id || ($0.includes ?? []).contains(p.id)) && !$0.isDeleted }
        let waiting = store.pendingChangeSet?.covers(p.id) == true || items.contains { if case .plan(_, let plan) = $0 { plan.covers(p.id) } else { false } }
        let state: String
        if let record {
          state = CoachProposalText.outcome(lines: p.lines, changes: p.changes, bookings: p.bookings, kept: record.kept, blocks: store.data.blocks)
        } else {
          state = waiting ? "Waiting for the owner; nothing has changed yet." : "The owner did not keep this, so nothing changed."
        }
        return CoachTurn(.coach, t + "\n[Proposed: " + p.lines.joined(separator: "; ") + ". " + state + "]", online: online)
      default: return nil
      }
    }
  }

  /// Every change still waiting for Keep or Discard, under review or on a card in the chat.
  func waiting(_ store: DataStore) -> [ChangeSet] {
    (store.pendingChangeSet.map { [$0] } ?? []) + items.compactMap { if case .plan(_, let plan) = $0 { plan } else { nil } }
  }

  /// Everything waiting for review sits in one place. A new plan joins the changes under review, else the card in the
  /// chat, and wins only for the items both of them change.
  func place(_ plan: ChangeSet, whole: Bool = false, env: AppEnvironment) {
    var plan = plan
    for case .plan(let id, let old) in items {
      plan = env.store.combined(old, with: plan, whole: whole)
      items.removeAll { $0.id == id }
    }
    if env.store.pendingChangeSet != nil {
      env.proposeCoachPlan(plan, whole: whole)
    } else {
      env.store.offer(plan)
      items.append(.plan(UUID(), plan))
    }
  }

  /// Adds a reply and its plan.
  func deliver(_ message: String, plan: ChangeSet?, sources: [URL]? = nil, env: AppEnvironment) {
    let reply = UUID()
    self.sources[reply] = sources
    guard let plan = CoachPlanHygiene.effective(plan) else {
      items.append(.coach(reply, message))
      return
    }
    let targets = CoachProposalText.targets(plan)
    proposed[reply] = Proposed(id: plan.id, lines: CoachProposalText.lines(plan), targets: targets,
                               changes: plan.ops.map(\.id) + (plan.edits ?? []).map(\.id), bookings: CoachProposalText.bookings(plan))
    items.append(.coach(reply, message))
    place(plan, env: env)
  }
  private func turns(of list: [CoachItem]) -> [CoachTurn] {
    list.compactMap {
      switch $0 {
      case .user(let id, let t): failed.contains(id) ? nil : CoachTurn(.user, t)
      case .coach(_, let t): CoachTurn(.coach, t)
      default: nil
      }
    }
  }

  /// Starts a request for this chat and wires the runner so the result lands here, or is dropped if the chat moved on.
  /// `deliver` runs only while the request is still the current one of this chat.
  func start(message: UUID? = nil, deliver: @escaping (SkillResult) -> Void) -> (SkillResult) -> Void {
    // Callers check `runner.busy` first; a running request keeps its ticket.
    let ticket = state.begin(message: message)
    runner.onFailure = { [weak self] in self?.state.settle(ticket, .failed) }
    runner.onCancel = { [weak self] in self?.state.settle(ticket, .cancelled) }
    return { [weak self] result in
      guard let self, self.state.settle(ticket, .replied) else { return }
      deliver(result)
    }
  }

  /// Closing "Check what gets sent" without sending: the waiting message keeps a retry.
  func previewClosed() {
    guard !runner.busy, let ticket = state.inFlight else { return }
    state.settle(ticket, .cancelled)
  }

  /// A result made on the device (no request) for this chat.
  func appendLocal(_ new: [CoachItem]) {
    items += new
    state.deliveredLocally()
  }

  /// Cards in the thread still waiting for Keep or Discard, oldest first.
  var decisions: [UUID] {
    items.compactMap {
      switch $0 {
      case .plan(let id, _), .tasks(let id, _), .milestones(let id, _), .review(let id, _, _): id
      default: nil
      }
    }
  }

  func forget(_ message: UUID) { state.forget(message) }
  func setViewing(_ on: Bool) { state.setViewing(on) }
  /// Stop: the message gets a retry at once; whatever the provider still sends back is dropped.
  func stop() {
    if let ticket = state.inFlight { state.settle(ticket, .cancelled) }
    runner.cancel()
  }

  func remove(_ id: UUID) { items.removeAll { $0.id == id }; state.forget(id) }
  /// "New chat": stops any request in flight; its reply can no longer land in the new thread.
  func clear() {
    runner.cancel()
    runner.preview = nil
    items = []; retries = [:]; proposed = [:]; sources = [:]; state.reset(); approvals.reset(); runner.chatScope = nil; runner.nextChatScope = nil; runner.webDeclined = false
  }
}


/// Sidebar Coach row: a small working bear while a reply loads on another tab, then a dot until Coach is opened.
struct CoachBusyBadge: View {
  @ObservedObject var chat: CoachConversation
  @ObservedObject private var runner: CoachRunner
  init(chat: CoachConversation) {
    self.chat = chat
    runner = chat.runner
  }
  var body: some View {
    if runner.busy {
      CoachMark(size: 15, mood: .for(context: .thinking), headphones: true, animating: true)
        .help("Coach is writing a reply")
        .accessibilityLabel("Coach is writing a reply")
    } else if chat.unread {
      Circle().fill(Theme.accent).frame(width: 7, height: 7)
        .help("New from Coach")
        .accessibilityLabel("New from Coach")
    }
  }
}
