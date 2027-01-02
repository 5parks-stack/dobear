import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Runs any coach skill through ContextGateway, honouring "Ask before sending".
@MainActor final class CoachRunner: ObservableObject {
  @Published var preview: GatewayPreview?
  @Published var error: String?
  @Published var busy = false
  @Published var nextChatScope: CoachScope?
  /// The owner's words ask for web search but they switched it off for this message.
  @Published var webDeclined = false
  private var completion: ((SkillResult) -> Void)?
  /// Called when the request fails; cleared after every send.
  var onFailure: (() -> Void)?
  /// Called when the owner stops the request (`cancel()`); falls back to `onFailure`. Cleared after every send.
  var onCancel: (() -> Void)?
  static let repliedAway = "Coach replied", failedAway = "Coach couldn’t reply. Open it to try again."
  /// The request in flight, so the owner can stop it.
  private var task: Task<Void, Never>?
  /// Chat only: what the owner already approved in this conversation, so the preview is asked once per chat.
  var approvals: CoachApprovalMemory?
  /// Chat only: a reply that lands while the owner is on another screen shows a "Coach replied" notice.
  var noticeWhenAway = false
  /// Chat only: what the owner chose to share so far in this conversation (widened per message, never narrowed
  /// behind their back). Reset with the chat.
  var chatScope: CoachScope?
  /// The request behind the open preview, so the scope buttons can rebuild it.
  private(set) var pendingInput: CoachInput?
  private var pendingSkill: CoachSkill?

  func prepare(
    _ skill: CoachSkill, env: AppEnvironment, words: String = "", history: [CoachTurn] = [],
    facts: [CoachFact] = [], goalID: UUID? = nil, interval: DateInterval? = nil,
    completion: @escaping (SkillResult) -> Void
  ) {
    guard env.coach.isEnabled, !busy else { return }
    if skill == .coachChat {
      let ahead = CoachRules.habitTasks(for: words, data: env.store.data, now: AppClock.now, calendar: env.calendar)
      if !ahead.isEmpty { env.store.mutate(undoable: false) { $0.tasks += ahead } }
    }
    var input = CoachInput(data: env.store.data)
    let today = env.calendar.startOfDay(for: AppClock.now)
    let ahead = DateInterval(start: today, end: env.calendar.date(byAdding: .day, value: 14, to: today)!)
    input.events = skill == .coachChat ? env.busyForCoach(interval ?? ahead)
      : skill.scheduling ? env.busyForCoach(interval ?? env.plannerInput.interval) : env.calendarEvents
    input.interval = interval
    input.seasonID = env.displayedSeason?.id
    input.words = words
    input.history = history
    input.facts = facts
    input.now = AppClock.now
    input.selectedOnboardingGoal = goalID
    input.goalStatuses = env.trajectories().mapValues(\.status)
    // Claude, Codex and Smart Model chat choose from all free time. One planned slot per task would tie every task to
    // the time the planner happened to pick ("only today at 16:30 was offered").
    let ai = input.data.settings.ai
    if skill.scheduling && !(skill == .coachChat && (ai.isSmartModel || ai.provider != .lmStudio)) {
      var snapshot = env.plannerInput
      if let interval { snapshot.interval = interval }
      let plan = PlannerService(preferences: snapshot.preferences, calendar: snapshot.calendar, now: snapshot.now) { _ in snapshot }
        .plan(.range(snapshot.interval), skill == .coachChat ? .fill : .pick)
      input.candidates = plan.changeSet.ops.compactMap { op in
        guard let block = op.after, let task = block.taskId,
          let item = snapshot.tasks.first(where: { $0.id == task }),
          block.minutes >= (item.routine?.minutes ?? TaskRules.remainingMinutes(item))
        else { return nil }
        return CandidateSlot(
          taskID: task, blockID: op.before?.id, window: DateInterval(start: block.start, end: block.end))
      }
    }
    if skill == .coachChat {
      input.waiting = env.coachChat.waiting(env.store)
      input.scope = chosenChatScope(for: words, env: env)
      nextChatScope = nil
      webDeclined = false
    }
    self.completion = completion
    pendingSkill = skill
    pendingInput = input
    let payload = env.coach.preview(skill: skill, input: input)
    let settings = env.store.settings.ai
    let allowed = CoachAction(skill: skill)?.allowed(settings) == true
    let familiar = input.scope.map { approvals?.grant.covers($0, settings: settings) == true } ?? false
    if !allowed && !familiar {
      preview = payload
    } else {
      send(payload, env: env)
    }
  }

  /// What this message will share: the owner's own choice, or the suggestion. "Check online" switches web search on
  /// even after they opened the panel, unless they switched it off there.
  func chosenChatScope(for words: String, env: AppEnvironment) -> CoachScope {
    var scope = nextChatScope ?? suggestedChatScope(for: words, env: env)
    scope.web = CoachScope.canSearchWeb(env.store.settings.ai) && !webDeclined && (scope.web || ChatIntent.asksForWeb(words))
    return scope
  }

  func choose(_ scope: CoachScope, for words: String) {
    nextChatScope = scope
    webDeclined = !scope.web && ChatIntent.asksForWeb(words)
  }

  func suggestedChatScope(for words: String, env: AppEnvironment) -> CoachScope {
    let suggested = CoachScope.suggested(for: words, goals: env.store.goals, habits: env.store.habits, rules: CoachRules.all(env.store.settings))
    guard var scope = chatScope else { return suggested }
    scope.moreHistory = false
    scope.web = suggested.web
    scope.shares.formUnion(suggested.shares)
    if let mine = scope.goalIDs { scope.goalIDs = suggested.goalIDs.map { mine.union($0) } ?? mine }
    scope.range = suggested.range
    return scope
  }

  /// The scope buttons in the preview: rebuild the request with the new choice.
  func rescope(_ scope: CoachScope, env: AppEnvironment) {
    guard var input = pendingInput, let skill = pendingSkill else { return }
    input.scope = scope
    pendingInput = input
    preview = env.coach.preview(skill: skill, input: input)
  }

  func send(_ payload: GatewayPreview, env: AppEnvironment) {
    guard !busy else { return }
    if let scope = pendingInput?.scope, pendingSkill == .coachChat { chatScope = scope }
    preview = nil
    if let scope = pendingInput?.scope, pendingSkill == .coachChat {
      approvals?.grant.record(scope, settings: env.store.settings.ai)
    }
    busy = true
    // Taken now so a later prepare() can't swap the callbacks under a request that is still running.
    let completion = self.completion, onFailure = self.onFailure, onCancel = self.onCancel
    self.completion = nil
    self.onFailure = nil
    self.onCancel = nil
    task = Task {
      defer {
        busy = false
        task = nil
      }
      do {
        let result = try await env.coach.send(payload)
        env.store.mutate(undoable: false) { $0.aiLog.append(result.log) }
        // Stopped after the provider answered: keep the log, drop the reply.
        if Task.isCancelled { (onCancel ?? onFailure)?(); return }
        completion?(result)
        if noticeWhenAway && env.screen != .coach { env.notice = Self.repliedAway }
      } catch let failure as CoachSendFailure {
        env.store.mutate(undoable: false) { $0.aiLog.append(failure.log) }
        if Task.isCancelled || failure.underlying is CancellationError { (onCancel ?? onFailure)?(); return }
        error = failure.localizedDescription
        if noticeWhenAway && env.screen != .coach { env.notice = Self.failedAway }
        onFailure?()
      } catch {
        if Task.isCancelled || error is CancellationError { (onCancel ?? onFailure)?(); return }
        self.error = error.localizedDescription
        onFailure?()
      }
    }
  }

  /// Stops the request in flight. Its reply, if one still arrives, is dropped.
  func cancel() { task?.cancel() }
}

struct CoachRunnerPresentation: ViewModifier {
  @ObservedObject var runner: CoachRunner
  @EnvironmentObject var env: AppEnvironment
  func body(content: Content) -> some View {
    content.sheet(
      isPresented: Binding(
        get: { runner.preview != nil }, set: { if !$0 { runner.preview = nil } })
    ) {
      if let payload = runner.preview {
        VStack(alignment: .leading, spacing: 14) {
          HStack(spacing: 8) {
            CoachMark()
            Text("Check what gets sent").font(Theme.Font.title)
            Spacer()
            ProviderMark(provider: payload.destination)
            Text(payload.destination.displayName).font(Theme.Font.uiMedium)
            IconButton("xmark", label: "Close", size: 24) { runner.preview = nil }
          }
          ScrollView {
            VStack(alignment: .leading, spacing: 8) {
              if let scope = runner.pendingInput?.scope, payload.skill == .coachChat {
                CoachScopePicker(
                  scope: scope, workdayOnly: runner.pendingInput?.interval != nil,
                  historyCount: runner.pendingInput?.history.count ?? 0
                ) {
                  runner.rescope($0, env: env)
                }
                Hairline().padding(.vertical, 8)
              }
              Text("What’s shared").font(Theme.Font.uiStrong)
              ForEach(payload.sharedSummary.indices, id: \.self) {
                Text(payload.sharedSummary[$0]).font(Theme.Font.ui)
              }
              if !payload.hiddenItems.isEmpty {
                Label("Hidden", systemImage: "eye.slash").font(Theme.Font.uiStrong).padding(.top, 6)
                Text(payload.hiddenItems.joined(separator: ", ")).font(Theme.Font.ui)
                  .foregroundStyle(Theme.muted)
              }
              DisclosureGroup("Show full text") {
                Text(verbatim: payload.rawPrompt).font(.system(.caption, design: .monospaced))
                  .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
              }.padding(.top, 6)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
          }.background(Theme.surface2, in: RoundedRectangle(cornerRadius: Theme.Radius.card))
          HStack {
            Spacer()
            Button("Cancel") { runner.preview = nil }.buttonStyle(.ds(.secondary)).keyboardShortcut(.cancelAction)
            Button("Send") { runner.send(payload, env: env) }.buttonStyle(.ds(.accent))
              .keyboardShortcut(.defaultAction)
          }
        }.padding(22).frame(width: 560, height: 560).background(Theme.surface)
      }
    }.alert(
      "Coach",
      isPresented: Binding(get: { runner.error != nil }, set: { if !$0 { runner.error = nil } })
    ) { Button("OK") {} } message: { Text(runner.error ?? "") }
  }
}


@MainActor final class CoachApprovalMemory {
  var grant = ConversationGrant()
  func reset() { grant = ConversationGrant() }
}

/// The share buttons in "Check what gets sent": data groups, an optional goal focus, and today or this week.
/// Only what is switched on goes to the model; the privacy settings still apply underneath.
struct CoachScopePicker: View {
  let scope: CoachScope
  var workdayOnly = false
  /// Chat only: messages already in this chat. "Earlier messages" shows once there are more than the default sends.
  var historyCount = 0
  let change: (CoachScope) -> Void
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment

  private var goals: [Goal] {
    store.goals.filter { !$0.isPrivate && !$0.isCompleted && $0.seasonId == env.displayedSeason?.id && !store.settings.ai.privateGoalIds.contains($0.id) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Share").font(Theme.Font.uiStrong)
      FlowLayout(spacing: 6) {
        ForEach(CoachScope.Share.allCases) { s in
          chip(s.label, symbol: s.symbol, on: scope.shares.contains(s)) {
            var next = scope
            if next.shares.contains(s) { next.shares.remove(s) } else { next.shares.insert(s) }
            change(next)
          }
        }
      }
      if historyCount > CoachInput(data: AppData()).historyLimit {
        FlowLayout(spacing: 6) {
          chip("Include earlier messages", symbol: "text.bubble", on: scope.moreHistory) {
            var next = scope
            next.moreHistory.toggle()
            change(next)
          }
        }
      }
      if CoachScope.canSearchWeb(store.settings.ai) {
        Text("Online").font(Theme.Font.uiStrong).padding(.top, 2)
        chip("Search the web", symbol: "globe", on: scope.web) {
          var next = scope
          next.web.toggle()
          change(next)
        }
        .help("For this message only. Searches can include words from it.")
      }
      if (scope.shares.contains(.goals) || scope.shares.contains(.tasks)) && !goals.isEmpty {
        Text("Focus on").font(Theme.Font.uiStrong).padding(.top, 2)
        FlowLayout(spacing: 6) {
          chip("All goals", symbol: nil, on: scope.goalIDs == nil) {
            var next = scope
            next.goalIDs = nil
            change(next)
          }
          ForEach(goals) { g in
            chip(g.title, symbol: nil, on: scope.goalIDs?.contains(g.id) == true) {
              var next = scope
              var ids = next.goalIDs ?? []
              if ids.contains(g.id) { ids.remove(g.id) } else { ids.insert(g.id) }
              next.goalIDs = ids.isEmpty ? nil : ids
              change(next)
            }
          }
        }
      }
      if scope.shares.contains(.schedule) && !workdayOnly {
        Picker("", selection: Binding(get: { scope.range }, set: { r in
          var next = scope
          next.range = r
          change(next)
        })) {
          Text("Today").tag(CoachScope.Range.today)
          Text(store.settings.ai.provider == .lmStudio ? "This week" : "Next 2 weeks").tag(CoachScope.Range.week)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
      }
    }
  }

  private func chip(_ title: String, symbol: String?, on: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .medium)) }
        Text(title).lineLimit(1)
      }
      .font(Theme.Font.bodyMedium)
      .foregroundStyle(on ? Theme.onInk : Theme.ink)
      .padding(.horizontal, 10).frame(height: 28)
      .background(on ? Theme.primaryFill : Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
      .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(on ? Color.clear : Theme.line2))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}

