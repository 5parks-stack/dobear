import Combine
import Foundation
import DoBearCore

public struct CoachSendFailure: LocalizedError {
  public let log: AIRequestLogEntry
  public let underlying: Error
  public var errorDescription: String? { underlying.localizedDescription }
}

@MainActor
public final class CoachService: ObservableObject {
  @Published public private(set) var thinking: String?
  private let currentData: () -> AppData
  private let providers: (AISettings) -> [any SealedProvider]
  // In-memory only. A title already used in this session can later be renamed and made private.
  private var names: [UUID: Set<String>] = [:]
  private var grants: [UUID: (Date, CoachInput)] = [:]
  public var isEnabled: Bool { currentData().settings.ai.enabled }
  /// Receives log entries for extra attempts (a failed first try before the repair retry).
  /// The final attempt's entry still comes back on `SkillResult.log` / `CoachSendFailure.log`.
  public var logSink: ((AIRequestLogEntry) -> Void)?

  public init(
    data: @escaping () -> AppData,
    providers: @escaping (AISettings) -> [any SealedProvider] = {
      [ClaudeCodeProvider(model: $0.claudeModel), CodexProvider(), LMStudioProvider(settings: $0)]
    }
  ) {
    currentData = data
    self.providers = providers
  }

  /// A queued request: the owner approved this exact preview, so it stays sendable until it is sent (up to 12 h).
  /// `send` still rebuilds it and refuses if anything in it changed.
  public func keep(_ preview: GatewayPreview) {
    guard let grant = grants[preview.id] else { return }
    grants[preview.id] = (Date().addingTimeInterval(12 * 3600), grant.1)
  }

  public func preview(skill: CoachSkill, input: CoachInput) -> GatewayPreview {
    var input = input
    input.data = currentData()
    if skill == .coachChat {
      for t in input.data.tasks {
        names[t.id, default: []].insert(t.title)
        names[t.id, default: []].formUnion(t.subtasks.map(\.title))
      }
      for g in input.data.goals { names[g.id, default: []].insert(g.title) }
      for m in input.data.milestones { names[m.id, default: []].insert(m.title) }
      for h in input.data.habits ?? [] { names[h.id, default: []].insert(h.title) }
      input.previousNames = names
    }
    let preview = ContextGateway.preview(skill: skill, input: input)
    grants = grants.filter { $0.value.0 > Date() }
    grants[preview.id] = (preview.expires, input)
    return preview
  }

  /// Explicit setup checks only the selected provider, without granting access to any planner data.
  public func setUp(_ kind: AIProviderKind, update: ((inout AISettings) -> Void) -> Void) async -> String? {
    update { $0.provider = kind; $0.enabled = false; $0.providerChosen = false }
    let provider = providers(currentData().settings.ai).first { $0.kind == kind }
    let status = await provider?.status() ?? ProviderStatus(available: false, detail: "Provider unavailable")
    let ai = currentData().settings.ai
    guard ai.provider == kind, ai.needsSetup, !Task.isCancelled else { return nil }
    guard status.available else { return status.detail }
    update { $0.enabled = true; $0.providerChosen = true }
    return nil
  }

  public func providerStatuses() async -> [AIProviderKind: ProviderStatus] {
    let settings = currentData().settings.ai
    guard settings.enabled else { return [:] }
    let available = providers(settings).filter { $0.kind == settings.provider }
    return await withTaskGroup(of: (AIProviderKind, ProviderStatus).self) { group in
      for provider in available { group.addTask { (provider.kind, await provider.status()) } }
      var statuses: [AIProviderKind: ProviderStatus] = [:]
      for await (kind, status) in group { statuses[kind] = status }
      return statuses
    }
  }

  public func send(_ preview: GatewayPreview) async throws -> SkillResult {
    var log = AIRequestLogEntry(
      skill: preview.skill.rawValue, provider: preview.destination,
      sharedSummary: preview.sharedSummary,
      characterCount: preview.characterCount, outcome: "Sent")
    do {
      let data = currentData()
      // Busy is checked first and keeps the approval, so the same preview can be sent once the other request ends.
      guard thinking == nil else { throw CoachError.invalid("Coach is busy with another request. Try again in a moment.") }
      guard isEnabled else { throw CoachError.invalid("Turn Coach on in Settings to send this.") }
      guard let grant = grants.removeValue(forKey: preview.id), grant.0 > Date() else {
        throw CoachError.invalid("This preview expired. Preview it again.")
      }
      guard preview.settings == data.settings.ai else {
        throw CoachError.invalid("Coach settings changed since this preview. Preview it again.")
      }
      var input = grant.1
      input.data = data
      let fresh = ContextGateway.preview(skill: preview.skill, input: input)
      guard fresh.request.sha256 == preview.request.sha256, fresh.slots == preview.slots,
        fresh.goalIDs == preview.goalIDs,
        let provider = providers(data.settings.ai).first(where: { $0.kind == preview.destination })
      else {
        throw CoachError.invalid("The context changed. Preview it again.")
      }
      switch preview.skill {
      case .draftManifesto: thinking = "Writing your season letter…"
      case .brainDump: thinking = "Finding tasks…"
      case .coachChat: thinking = preview.request.web ? "Checking online…" : "Reading your message…"
      default: thinking = "Reading your week…"
      }
      defer { thinking = nil }
      func checked(_ result: SkillResult) -> SkillResult {
        result.checkingChanges(since: input, current: currentData())
      }
      let reply = try await provider.complete(preview.request)
      try Task.checkCancellation()
      var usable: SkillResult?
      var refused: [String] = []
      var problem = ""
      do {
        let first = try SkillValidator.decode(reply, preview: fresh, log: log)
        // Local models are slow, so a partly usable plan is kept as it is; Claude and Codex get one chance to fix it.
        if first.refusals.isEmpty || !fresh.rich { return checked(first) }
        usable = first
        refused = first.refusals
        problem = "Some changes were refused."
      } catch let first where !(first is CancellationError) {
        if case CoachError.refused(let reasons) = first { refused = reasons }
        problem = "Failed: \(first.localizedDescription)"
      }
      // One automatic repair: same gateway request and data, plus a short note (JSON only, or what was refused and why).
      // Never replay a grant after a change to the shared data or privacy settings.
      var again = input
      again.data = currentData()
      guard again.data.settings.ai == preview.settings,
            ContextGateway.preview(skill: preview.skill, input: again).request.sha256 == preview.request.sha256 else {
        if let usable { return checked(usable) }
        throw CoachError.invalid("The context changed. Preview it again.")
      }
      var failed = log
      failed.outcome = problem + " Retrying."
      logSink?(failed)
      let repair = fresh.repairRequest(refused)
      log = AIRequestLogEntry(
        skill: preview.skill.rawValue, provider: preview.destination,
        sharedSummary: preview.sharedSummary + [refused.isEmpty ? "Retry: asked for JSON only" : "Retry: asked to fix \(refused.count) refused"],
        characterCount: String(decoding: repair.bytes, as: UTF8.self).count, outcome: "Sent (retry)")
      do {
        let second = try await provider.complete(repair)
        try Task.checkCancellation()
        let result = try SkillValidator.decode(second, preview: fresh, log: log, allowIncompleteFallback: true)
        if let usable, result.refusals.count > usable.refusals.count { return checked(usable) }
        return checked(result)
      } catch let second where !(second is CancellationError) && !Task.isCancelled {
        // The repair try is a bonus: what already worked is still offered.
        guard let usable else { throw second }
        return checked(usable)
      }
    } catch {
      log.outcome = error is CancellationError ? "Cancelled" : "Failed"
      throw CoachSendFailure(log: log, underlying: error)
    }
  }
}

private extension SkillResult {
  /// Keep checks again from the moment a card enters review. Also honour manual
  /// changes between sending the question and receiving the card.
  func checkingChanges(since input: CoachInput, current: AppData) -> SkillResult {
    guard var plan = changeSet else { return self }
    let original = input.data
    guard original.tasks != current.tasks || original.blocks != current.blocks else { return self }
    var skipped = [String]()
    func changed(_ id: UUID?, booking: Bool) -> Bool {
      guard let id, let old = original.tasks.first(where: { $0.id == id }) else { return false }
      let live = current.tasks.first { $0.id == id && !$0.isDeleted }
      var reason: String?
      if live == nil { reason = "deleted" }
      else if live != old { reason = live?.isDone == true ? "already done" : "changed since you asked" }
      else if booking {
        let booked = current.blocks.filter {
          $0.taskId == id && TaskRules.isOpenBlock($0, now: input.now)
        }
        let new = booked.contains { block in !original.blocks.contains { $0.id == block.id && $0 == block } }
        if new && booked.reduce(0, { $0 + $1.minutes }) >= BlockLength.required(for: old) {
          reason = "already booked"
        }
      }
      guard let reason else { return false }
      let line = old.title + " (" + reason + ")"
      if !skipped.contains(line) { skipped.append(line) }
      return true
    }
    plan.ops.removeAll { changed(($0.after ?? $0.before)?.taskId, booking: $0.kind == .add) }
    plan.edits?.removeAll { changed($0.taskId, booking: $0.kind == .create) }
    guard !skipped.isEmpty else { return self }
    var result = self
    result.message = "Left out: " + skipped.joined(separator: ", ") + "."
    plan.summary = result.message
    result.changeSet = plan.changeCount == 0 ? nil : plan
    return result
  }
}
