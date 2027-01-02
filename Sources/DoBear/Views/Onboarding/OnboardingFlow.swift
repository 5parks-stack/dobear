import AppKit
import Foundation
import DoBearAI
import DoBearFocus
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Drives setup: navigation, the two coach requests (one approval covers the whole setup), deterministic
/// fallbacks, the honest time check, persistence and the two modes (first time, new season).
@MainActor
final class OnboardingFlow: ObservableObject {
  @Published var journey: SeasonJourney { didSet { if journey != oldValue { saveDraft() } } }
  @Published var forward = true
  @Published var pendingPreview: GatewayPreview?
  @Published var busySkill: CoachSkill?
  /// The goals the running request is for. nil = the whole page waits.
  @Published var askingFor: Set<UUID>?
  /// Why one goal's redraft failed, shown on its card.
  @Published var goalNotice: (id: UUID, text: String)?
  /// Goals whose cards show the loading state while the rest of the plan stays in use.
  var loadingGoals: Set<UUID> { busySkill == nil || journey.step != .goals ? [] : askingFor ?? [] }
  /// The page is replaced by the loading state.
  var wholePageLoading: Bool { busySkill != nil && loadingGoals.isEmpty }
  @Published var notice: String?
  /// Week one's sums: minutes the goals ask for and minutes free, for the pace switch and the line under it.
  @Published var weekSums: (asked: Int, free: Int, recommended: FirstWeekPlanner.Fill)?
  var weekFill: FirstWeekPlanner.Fill { journey.firstWeekFill ?? weekSums?.recommended ?? .easeIn }
  var editingSite = false
  var searchingApps = false
  @Published var calendars: [CalendarInfo] = []
  @Published var lists: [CalendarInfo] = []
  /// The list Reminders puts new reminders in (Reminders › Settings › Default List).
  @Published var defaultList: String?
  @Published var calendarState = AccessState.notDetermined
  @Published var remindersState = AccessState.notDetermined
  /// nil until this Mac's apps have been read.
  @Published var apps: [InstalledApp]?
  private var completion: ((SkillResult) -> Void)?
  private var fallback: (() -> Void)?
  /// Undoes "already asked" when the user goes back before an answer, so the next Continue asks again.
  private var abandon: (() -> Void)?
  /// The request being waited for; an answer to an older one is ignored.
  private var request = 0
  private var unplanned = Set<UUID>()
  private var declined = false
  /// Tests answer for the coach.
  var answer: ((GatewayPreview) async throws -> SkillResult)?
  private(set) weak var env: AppEnvironment?
  /// Snapshot fixtures don't touch disk, services or the coach.
  let fixture: Bool
  /// Finished or left: a late Coach answer must not write the draft again.
  private var closed = false

  init(journey: SeasonJourney = SeasonJourney(), fixture: Bool = false) {
    self.journey = journey
    self.fixture = fixture
  }

  var store: DataStore? { env?.store }
  var aiOn: Bool { env?.store.settings.ai.enabled ?? false }
  var isNewSeason: Bool { journey.mode == .newSeason }

  // MARK: Lifecycle

  func attach(_ env: AppEnvironment) {
    guard self.env == nil else { return }
    self.env = env
    guard !fixture else { return }
    let today = AppCalendar.today(now: AppClock.now)
    if let data = try? Data(contentsOf: draftURL),
       let saved = try? JSONDecoder().decode(SeasonJourney.self, from: data), !isOver(saved, today: today) {
      var restored = saved
      if restored.typedByUser == nil && restored.signedAt == nil && restored.signature == env.store.settings.userName {
        restored.signature = ""
      }
      restored.rejoin(env.store.data, since: SetupDraft.savedAt(env.store), today: today)
      if restored.mode == .newSeason && restored.step == .start {
        let chosen = Dictionary(restored.carry.map { ($0.id, $0.action) }, uniquingKeysWith: { a, _ in a })
        // Goals setup already finished or moved are no longer "open", but stay listed so the choice can change.
        let mine = restored.carry.filter { c in
          env.store.data.goals.contains { $0.id == c.id && !$0.isDeleted && (c.finished == true || $0.seasonId == restored.seasonID) }
        }
        restored.carry = mine + openCarry(env.store, except: restored.seasonID).filter { c in !mine.contains { $0.id == c.id } }.map { c in
          var c = c
          c.action = chosen[c.id] ?? c.action
          return c
        }
      }
      journey = restored
    } else {
      begin(env.pendingSetupMode ?? (env.store.data.goals.contains { !$0.isDeleted } ? .newSeason : .firstTime))
    }
    env.pendingSetupMode = nil
    env.selectedSeasonID = journey.seasonID
    refreshServices()
  }

  /// The season this draft was for has already ended, so carrying on would plan the past.
  private func isOver(_ draft: SeasonJourney, today: Date) -> Bool {
    let seasons = store?.data.seasons.filter { !$0.isDeleted } ?? []
    if let own = seasons.first(where: { $0.id == draft.seasonID }) { return own.end <= today }
    return draft.mode == .firstTime && !seasons.isEmpty && seasons.allSatisfy { $0.end <= today }
  }

  /// The latest season's open goals, each kept unless the user says otherwise.
  private func openCarry(_ store: DataStore, except draft: UUID? = nil) -> [CarryChoice] {
    let last = store.data.seasons.filter { !$0.isDeleted && $0.id != draft }.max { $0.start < $1.start }
    return store.data.goals.filter { g in
      !g.isDeleted && !g.archived && !g.isCompleted && (last == nil || g.seasonId == last?.id)
    }.map { g in
      CarryChoice(id: g.id, title: g.title, colour: g.colorIndex, openMilestones: store.data.openMilestones(g.id), season: g.seasonId)
    }
  }

  /// A fresh journey for the mode. New season: starts the day after the current season and lists its goals to carry.
  func begin(_ mode: SetupMode) {
    var j = SeasonJourney()
    j.mode = mode
    if mode == .newSeason, let store {
      let seasons = store.data.seasons.filter { !$0.isDeleted }.sorted { $0.start < $1.start }
      let last = seasons.last
      j.seasonTitle = Self.nextTitle(after: last?.title, count: seasons.count)
      let today = AppCalendar.today(now: AppClock.now)
      j.start = max(today, last.map { AppCalendar.current.startOfDay(for: $0.end) } ?? today)
      j.coachChosen = true
      j.carry = openCarry(store)
      j.calendarLinked = true
      j.remindersLinked = true
    }
    journey = j
  }

  /// The day after the latest season ends, for "After this season".
  var afterLastSeason: Date? {
    store?.data.seasons.filter { !$0.isDeleted }.max { $0.start < $1.start }.map { AppCalendar.current.startOfDay(for: $0.end) }
  }

  static func nextTitle(after title: String?, count: Int) -> String {
    if let title, let r = title.range(of: #"\d+$"#, options: .regularExpression), let n = Int(title[r]), n < Int.max {
      return title.replacingCharacters(in: r, with: String(n + 1))
    }
    return "Season \(count + 1)"
  }

  private var draftURL: URL {
    (env?.store.fileURL ?? DataStore.defaultURL).deletingLastPathComponent().appendingPathComponent("season-setup.json")
  }

  // MARK: Welcome and later

  /// The first screen a new user sees, before any questions.
  var welcoming: Bool { !fixture && journey.mode == .firstTime && journey.step == .start && journey.welcomed != true }

  /// Leaves setup where it is and opens the app. Nothing is made up for the parts not answered yet.
  func setUpLater() {
    guard let env, !fixture else { return }
    cancelCoach()
    journey.welcomed = true
    saveDraft()
    closed = true
    env.store.updateSettings { $0.onboardingCompleted = true }
    env.selectedSeasonID = nil
    env.screen = .week
    UserDefaults.standard.set(false, forKey: SetupLaterCard.hiddenKey)
    env.showOnboarding = false
  }

  private func saveDraft() {
    guard !fixture, !closed, env != nil else { return }
    do { try JSONEncoder().encode(journey).write(to: draftURL, options: .atomic) }
    catch { notice = "Your progress couldn’t be saved. " + error.localizedDescription }
  }

  func refreshServices() {
    guard let env, !fixture else { return }
    calendarState = env.calendarService?.calendarAccess() ?? .denied
    remindersState = env.remindersService?.remindersAccess() ?? .denied
    if calendarState == .granted { calendars = env.calendarService?.calendars() ?? [] }
    if remindersState == .granted { readLists(env.remindersService) }
  }

  /// Shown as connected only once linked in this setup (first time), so nothing arrives pre-connected.
  var calendarShown: AccessState { calendarState == .granted && !journey.calendarLinked ? .notDetermined : calendarState }
  var remindersShown: AccessState { remindersState == .granted && !journey.remindersLinked ? .notDetermined : remindersState }


  func loadApps() {
    guard apps == nil, !fixture else { return }
    Task { apps = await AppCatalog.load() }
  }

  // MARK: Navigation

  var hasSignature: Bool {
    journey.drawSignature ? journey.strokes.contains { $0.points.count >= 4 } : !journey.signature.trimmingCharacters(in: .whitespaces).isEmpty
  }

  var canContinue: Bool {
    guard busySkill == nil, pendingPreview == nil else { return false }
    switch journey.step {
    case .start: return isNewSeason || !(store?.settings.userName.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
    case .dream:
      return journey.coachChosen
        && (journey.ramble.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3 || journey.goals.contains(where: \.isCarried))
    case .questions: return !journey.keptGoals.isEmpty
    case .goals: return !journey.focusGoals.isEmpty
    case .promise: return !journey.identity.trimmingCharacters(in: .whitespaces).isEmpty && !(journey.letterBody ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasSignature
    default: return true
    }
  }

  var continueTitle: String {
    switch journey.step {
    case .start: return isNewSeason ? "Plan the season" : "Start"
    case .dream: return "Continue"
    case .week: return aiOn && !journey.planned ? "Draft my season" : "Continue"
    case .promise: return "Sign and continue"
    case .launch: return "Start season"
    default: return "Continue"
    }
  }

  func advance() {
    guard canContinue else { return }
    forward = true
    switch journey.step {
    case .start: applyCarry(); commitSeason()
    case .goals: commitSeason(); commitMilestones()
    case .promise: sign()
    case .launch:
      guard keepPlan() else {
        planFirstWeek()
        notice = "Your calendar changed. Check the week again."
        return
      }
      finish()
      return
    default: break
    }
    move(to: OnboardingStep(rawValue: journey.step.rawValue + 1) ?? .launch)
  }

  func back() {
    forward = false
    signingSince = nil
    cancelCoach()
    guard let previous = OnboardingStep(rawValue: journey.step.rawValue - 1) else { return }
    move(to: previous)
  }

  private func move(to step: OnboardingStep) {
    notice = nil
    if journey.step == .goals && journey.planned { journey.plannedGoals = Set(journey.keptGoals.map(\.id)).subtracting(unplanned) }
    unplanned = []
    journey.step = step
    enter(step)
  }

  /// Runs the drafting work a chapter needs the first time it opens.
  func enter(_ step: OnboardingStep) {
    guard !fixture else { return }
    switch step {
    case .questions where needsReading: scan(force: journey.scanned, fresh: false)
    case .week:
      refreshServices()
      if calendarState == .granted && journey.calendarChoiceMade != true { prepareCalendar() }
      if remindersState == .granted { prepareReminders() }
      measureFreeTime()
    case .goals:
      measureFreeTime()
      if !journey.planned { draftPlan() } else { refit(); readNewAnswers(); planNewGoals() }
    case .promise where journey.letterBody == nil: writeLetter(nil)
    case .promise where !letterEdited && journey.letterWeeks != journey.weeks: refitLetter()
    case .launch where !journey.planKept: planFirstWeek()
    default: break
    }
  }

  // MARK: Coach requests

  /// Prepares a request through the Context Gateway. With "Ask before sending" on, the first request of the setup is
  /// previewed; approving it covers the rest of this setup with the same provider.
  func ask(_ skill: CoachSkill, words: String, goal: UUID? = nil, only: Set<UUID>? = nil,
           abandon: (() -> Void)? = nil, fallback: @escaping () -> Void, completion: @escaping (SkillResult) -> Void) {
    guard let env, env.coach.isEnabled, busySkill == nil else { fallback(); return }
    // Setup composes its own message, outside the gateway’s structured goal filtering.
    let settings = env.store.settings.ai
    let privateIDs = settings.privateGoalIds.union(env.store.data.goals.filter(\.isPrivate).map(\.id))
    if settings.isLabelsOnly || journey.goals.contains(where: { privateIDs.contains($0.id) }) {
      notice = "Using local setup to keep private goals and labels on this Mac."
      fallback()
      return
    }
    var input = CoachInput(data: env.store.data)
    input.words = words
    input.seasonID = journey.seasonID
    input.selectedOnboardingGoal = goal
    self.completion = completion
    self.fallback = fallback
    self.abandon = abandon
    askingFor = only
    goalNotice = nil
    let preview = env.coach.preview(skill: skill, input: input)
    if needsApproval(skill, destination: preview.destination, settings: settings) {
      pendingPreview = preview
      busySkill = nil
    } else {
      send(preview)
    }
  }

  func needsApproval(_ skill: CoachSkill, destination: AIProviderKind, settings: AISettings) -> Bool {
    !journey.sendingApproved(to: destination) && CoachAction(skill: skill)?.allowed(settings) != true
  }

  /// The user pressed Send on the preview card.
  func approve(_ preview: GatewayPreview) {
    journey.approveSending(to: preview.destination)
    send(preview)
  }

  private func send(_ preview: GatewayPreview) {
    guard let env else { return }
    pendingPreview = nil
    busySkill = preview.skill
    request += 1
    let mine = request
    Task {
      do {
        let result = if let answer { try await answer(preview) } else { try await env.coach.send(preview) }
        env.store.mutate(undoable: false) { $0.aiLog.append(result.log) }
        guard !closed, mine == request else { return }
        busySkill = nil
        completion?(result)
      } catch let failure as CoachSendFailure {
        env.store.mutate(undoable: false) { $0.aiLog.append(failure.log) }
        guard !closed, mine == request else { return }
        busySkill = nil
        couldNotAsk(failure.localizedDescription, destination: preview.destination)
      } catch {
        guard !closed, mine == request else { return }
        busySkill = nil
        couldNotAsk(error.localizedDescription, destination: preview.destination)
      }
      completion = nil
      fallback = nil
      abandon = nil
    }
  }

  /// The user declined to send: use the deterministic path instead.
  func skipCoach() {
    pendingPreview = nil
    declined = true
    fallback?()
    declined = false
    fallback = nil
    completion = nil
    abandon = nil
  }

  /// The user left before the coach answered. Nothing is filled in; coming back asks again.
  func cancelCoach() {
    guard pendingPreview != nil || busySkill != nil else { return }
    request += 1
    pendingPreview = nil
    busySkill = nil
    abandon?()
    abandon = nil
    fallback = nil
    completion = nil
  }

  private func couldNotAsk(_ detail: String, destination: AIProviderKind) {
    let d = detail.lowercased()
    let auth = d.contains("not logged in") || d.contains("login") || d.contains("sign in") || d.contains("unauthor") || d.contains("401")
    var hint: String
    switch destination {
    case .lmStudio: hint = "Start LM Studio’s server and load a model."
    case .claudeCode: hint = auth ? "Run claude in Terminal to sign in." : ""
    case .codex: hint = auth ? "Run codex login in Terminal." : ""
    }
    if d.contains("timed out") { hint = "It took too long." }
    else if d.contains("invalid") || d.contains("incomplete") { hint = "Its reply didn’t fit the format." }
    if let goal = askingFor?.first, askingFor?.count == 1, !journey.milestones(for: goal).isEmpty {
      goalNotice = (goal, ("Coach couldn’t answer, so nothing changed here. " + hint).trimmingCharacters(in: .whitespaces))
      fallback?()
      return
    }
    notice = ("Coach couldn’t answer. This is the standard version. " + hint).trimmingCharacters(in: .whitespaces)
    fallback?()
  }

  // MARK: Questions

  /// The words changed since they were last read, or the user moved on with an AI that hasn't read them.
  var needsReading: Bool {
    !journey.scanned || journey.readText != journey.words
      || (forward && aiOn && journey.readWith != store?.settings.ai.provider)
  }

  /// Finds the goals in the dump and the questions that make the plan realistic.
  /// `fresh`: the user asked for a new reading, so removed goals may return and untouched titles may change.
  func scan(force: Bool = false, fresh: Bool = true) {
    guard force || !journey.scanned else { return }
    if fresh { journey.removedGoals = nil }
    if journey.scanned && journey.readText == nil && !journey.questionsFromCoach {
      // Drafts from before readings were remembered: find the goals the local rules heard.
      let heard = Set(JourneyFallbacks.goals(from: journey.ramble).map(\.title))
      for i in journey.goals.indices where heard.contains(journey.goals[i].title) { journey.goals[i].heard = journey.goals[i].title }
    }
    let words = journey.words, provider = store?.settings.ai.provider
    let request = journey.scanned ? journey.readingText(fresh: fresh) : journey.scanText
    let wasScanned = journey.scanned
    journey.scanned = true
    let local = { [weak self] in
      guard let self else { return }
      let before = self.journey.readText
      self.journey.readText = words
      self.journey.readWith = self.declined ? provider : nil
      if self.journey.questionsFromCoach {
        // The coach's goals and questions stay; only lines written since are added.
        let old = Set(JourneyFallbacks.goals(from: before ?? "").map { $0.title.lowercased() })
        for g in JourneyFallbacks.goals(from: self.journey.ramble) where !old.contains(g.title.lowercased()) {
          self.journey.goals.append(DraftGoal(title: g.title, colour: self.freeColour(in: self.journey.goals), kind: g.goalKind, heard: g.title))
        }
        self.rankPriorities()
        return
      }
      self.mergeScanned(JourneyFallbacks.goals(from: self.journey.ramble).map { ScannedGoal(title: $0.title, kind: $0.goalKind) })
      self.setQuestions(JourneyFallbacks.questions(for: self.journey.goals), byCoach: false)
      self.journey.questionsFromCoach = false
    }
    guard aiOn else { local(); return }
    ask(.seasonInterview, words: request, abandon: { [weak self] in self?.journey.scanned = wasScanned }, fallback: local) { [weak self] result in
      guard let self, case .scan(let scan)? = result.seasonDraft else { local(); return }
      self.journey.readText = words
      self.journey.readWith = provider
      self.mergeScanned(scan.goals)
      self.setQuestions(scan.questions, byCoach: true)
      self.journey.questionsFromCoach = true
    }
  }

  /// Keeps every goal the user carried over, added, edited or that was heard again, in their order. Then adds the new
  /// ones. Only goals setup heard before, left untouched and no longer hears, go.
  private func mergeScanned(_ scanned: [ScannedGoal]) {
    func same(_ a: String?, _ b: String) -> Bool { a?.lowercased() == b.lowercased() }
    let removed = journey.removedGoals ?? []
    let heard = scanned.filter { s in !removed.contains { same($0, s.title) } }
    var goals = journey.goals.filter { g in
      !g.isUntouched || !journey.milestones(for: g.id).allSatisfy { $0.starter == true && $0.title == $0.tasksFor }
        || heard.isEmpty || heard.contains { same(g.title, $0.title) }
    }
    for s in heard where !goals.contains(where: { same($0.title, s.title) || same($0.heard, s.title) }) {
      goals.append(DraftGoal(title: s.title, colour: freeColour(in: goals), kind: s.kind, heard: s.title))
    }
    let ids = Set(goals.map(\.id)), gone = Set(journey.goals.map(\.id)).subtracting(ids)
    journey.milestones.removeAll { gone.contains($0.goalID) }
    journey.goals = goals
    rankPriorities()
  }

  /// New questions, after the ones already answered. The coach may have retitled a goal, so its answers stay, for the season.
  private func setQuestions(_ new: [InterviewQuestion], byCoach: Bool) {
    let titles = Set(journey.goals.map { $0.title.lowercased() })
    let answered = journey.questions.filter { journey.answer(for: $0) != nil }
    func listed(_ q: InterviewQuestion) -> Bool { q.goal.map { titles.contains($0.lowercased()) } ?? true }
    let kept = answered.filter(listed)
    let retitled = byCoach ? answered.filter { !listed($0) }.map { InterviewQuestion(prompt: $0.prompt, options: $0.options) } : []
    let old = Set((kept + retitled).map(\.prompt))
    journey.questions = kept + new.filter { !old.contains($0.prompt) } + retitled
  }

  func removeGoal(_ id: UUID) {
    if loadingGoals == [id] { cancelCoach() }
    guard let i = journey.goals.firstIndex(where: { $0.id == id }) else { return }
    let goal = journey.goals.remove(at: i)
    if let c = journey.commitments?.firstIndex(where: { $0.id == id }), let gone = journey.commitments?.remove(at: c) {
      journey.removedWindows = (journey.removedWindows ?? []) + [gone.rule]
      saveCommitments()
    }
    if let heard = goal.heard { journey.removedGoals = (journey.removedGoals ?? []) + [heard] }
    journey.milestones.removeAll { $0.goalID == id }
    journey.questions.removeAll { $0.goal == goal.title }
    if let c = journey.carry.firstIndex(where: { $0.id == id }) {
      journey.carry[c].action = .leave
      returnToItsSeason(journey.carry[c])
    }
    rankPriorities()
  }

  /// A carried goal taken out after Continue goes back to the season it came from.
  private func returnToItsSeason(_ c: CarryChoice) {
    guard isNewSeason, !fixture, let store, let old = c.season,
          store.data.goals.contains(where: { $0.id == c.id && $0.seasonId == journey.seasonID }) else { return }
    store.mutate(undoable: false) { d in
      guard let i = d.goals.firstIndex(where: { $0.id == c.id }) else { return }
      d.goals[i].seasonId = old; d.goals[i].updatedAt = Date()
    }
  }

  func freeColour(in goals: [DraftGoal]) -> Int {
    let used = goals.map(\.colour)
    func count(_ c: Int) -> Int { used.filter { $0 == c }.count }
    return (0..<7).min { count($0) < count($1) } ?? 0
  }

  /// Order sets priority: the top two (or the top half) are must, the rest worth.
  func rankPriorities() {
    let focus = journey.goals.indices.filter { !journey.goals[$0].isSupportArea }
    let musts = max(1, min(2, (focus.count + 1) / 2))
    for (rank, i) in focus.enumerated() { journey.goals[i].priority = rank < musts ? .must : .worth }
  }

  func moveGoal(_ id: UUID, to index: Int) {
    guard let from = journey.goals.firstIndex(where: { $0.id == id }) else { return }
    let goal = journey.goals.remove(at: from)
    journey.goals.insert(goal, at: max(0, min(journey.goals.count, index)))
    rankPriorities()
  }

  // MARK: Full plan

  /// One request drafts every goal: kind, honest hours, done, if-then plans, weighted milestones and the letter.
  func draftPlan(force: Bool = false) {
    guard force || !journey.planned else { return }
    journey.planned = true
    journey.plannedWeeks = journey.weeks
    journey.plannedAnswers = answers
    let local: () -> Void = { [weak self] in self?.localPlan() }
    guard aiOn else { localPlan(); return }
    ask(.draftSeasonGoals, words: planWords, abandon: { [weak self] in self?.journey.planned = false }, fallback: local) { [weak self] result in
      guard let self, case .plan(let plan)? = result.seasonDraft else { self?.localPlan(); return }
      self.apply(plan)
    }
  }

  /// What the coach drafts the plan from, with the season's "Not doing" list.
  var planWords: String { ([journey.planText] + notDoingLine).joined(separator: "\n") }

  private var notDoingLine: [String] {
    let limits = Season.limits(from: notDoing.wrappedValue)
    return limits.isEmpty ? [] : ["Not doing this season: " + limits.joined(separator: "; ")]
  }

  private var answers: [String: String] {
    Dictionary(journey.questions.compactMap { q in journey.answer(for: q).map { (q.prompt, $0) } }, uniquingKeysWith: { a, _ in a })
  }

  /// The season got longer or shorter since the plan: keep each milestone at the same point in it.
  func refit() {
    guard let was = journey.plannedWeeks, was != journey.weeks else { return }
    for i in journey.milestones.indices {
      guard let w = journey.milestones[i].dueWeek else { continue }
      journey.milestones[i].dueWeek = max(1, min(journey.weeks, Int((Double(w * journey.weeks) / Double(was)).rounded())))
    }
    journey.plannedWeeks = journey.weeks
  }

  /// Answers changed after the plan: take them again, redoing only untouched starter plans.
  func readNewAnswers() {
    guard let old = journey.plannedAnswers else { return }
    var changed = Set<UUID>()
    for q in journey.questions where journey.answer(for: q) != old[q.prompt] {
      guard let i = journey.goals.firstIndex(where: { $0.title == q.goal }) else { continue }
      if q.prompt.hasPrefix("When is the exam") || q.prompt.hasSuffix("when is the exam or result?") { journey.goals[i].resultDue = nil }
      else if q.options.contains("Mostly revising") { journey.goals[i].materialProgress = nil; journey.goals[i].started = nil }
      else if q.prompt.localizedCaseInsensitiveContains("what does finished") { journey.goals[i].doneDefinition = nil }
      else { journey.goals[i].started = nil }
      changed.insert(journey.goals[i].id)
    }
    journey.plannedAnswers = answers
    guard !changed.isEmpty else { return }
    let byCoach = journey.planByCoach
    if !byCoach { journey.milestones.removeAll { changed.contains($0.goalID) && $0.starter == true && $0.title == $0.tasksFor } }
    localPlan(only: changed)
    journey.planByCoach = byCoach
  }

  /// Goals added after the plan was drafted get their own plan. The others keep theirs, edits included.
  func planNewGoals() {
    guard let planned = journey.plannedGoals else { return }
    let new = Set(journey.focusGoals.map(\.id)).subtracting(planned)
    guard !new.isEmpty else { return }
    if new.count == journey.focusGoals.count { draftPlan(force: true); return }
    let byCoach = journey.planByCoach
    let local: () -> Void = { [weak self] in
      self?.localPlan(only: new)
      self?.journey.planByCoach = byCoach
    }
    guard aiOn else { local(); return }
    ask(.draftSeasonGoals, words: planWords, only: new, abandon: { [weak self] in self?.unplanned = new }, fallback: local) { [weak self] result in
      guard let self, case .plan(let plan)? = result.seasonDraft else { local(); return }
      self.apply(plan, only: new)
    }
  }

  func apply(_ plan: SeasonPlanDraft, only: Set<UUID>? = nil) {
    var goals = journey.goals
    var matched = Set<UUID>()
    for p in plan.goals {
      // Same title first; else the next unmatched goal in the user's order (the coach may have reworded it).
      let i = goals.firstIndex { !matched.contains($0.id) && $0.title.lowercased() == p.title.lowercased() }
        ?? goals.firstIndex { g in !matched.contains(g.id) && !g.isSupportArea
          && !plan.goals.contains { $0.title.lowercased() == g.title.lowercased() } }
      guard let i else { continue }
      if let only, !only.contains(goals[i].id) { matched.insert(goals[i].id); continue }
      var g = goals[i]
      if g.weekCount > 0 {
        g.weekSessions = g.weekCount
        g.sessionLength = g.weekLength
      }
      g.kind = p.kind
      if g.why.isEmpty { g.why = p.why }
      g.weeklyHours = p.weeklyHours
      g.hoursBasis = p.hoursBasis.isEmpty ? nil : p.hoursBasis
      if (g.doneDefinition ?? "").isEmpty { g.doneDefinition = p.done.isEmpty ? nil : p.done }
      if let t = p.target, let u = p.unit { g.target = t; g.unit = u; g.measure = .count }
      g.resultDue = p.resultDue ?? g.resultDue
      // A target the coach made up must fit the week. One the user gave stays, and the card says it falls short.
      if let short = journey.shortfall(g), short.reached > 0, !GoalSums.mentions(short.target, in: ([g.title, journey.ramble] + answers.values).joined(separator: "\n")) { aim(&g, for: short) }
      g.outlook = p.outlook
      g.judged = journey.judged(g)
      if (g.obstacles ?? []).isEmpty { g.obstacles = p.ifThen }
      matched.insert(g.id)
      goals[i] = g
      let hasOwn = g.isCarried && (journey.carry.first { $0.id == g.id }?.openMilestones ?? 0) > 0
      if !hasOwn {
        journey.milestones.removeAll { $0.goalID == g.id }
        journey.milestones += p.milestones.map { m in
          DraftMilestone(goalID: g.id, title: m.title, tasks: m.tasks.map { DraftTask(title: $0.title, minutes: $0.minutes, note: $0.note.isEmpty ? nil : $0.note, beforeOthers: $0.beforeOthers) },
                         weight: m.weight, dueWeek: m.dueWeek.map { min(journey.lastWeek(for: g), $0) }, tasksFor: m.title)
        }
      }
    }
    journey.goals = goals
    rankPriorities()
    let missed = Set(journey.focusGoals.map(\.id)).subtracting(matched)
    if !missed.isEmpty { localPlan(only: only.map { $0.intersection(missed) }) }
    journey.planByCoach = true
    if only != nil { return }
    if letterEdited { return }
    if let letter = plan.letter, journey.letterTone == nil || journey.letterTone == letter.tone {
      writeLetter(letter)
    } else {
      writeLetter(nil)
    }
  }

  /// Keep date, progress and routine answers separate, including when the user skips a question.
  func localPlan(only: Set<UUID>? = nil) {
    let derail = journey.questions.first { $0.goal == nil }.flatMap { journey.answer(for: $0) }
    for i in journey.goals.indices where only?.contains(journey.goals[i].id) ?? true {
      var g = journey.goals[i]
      if g.kind == nil { g.kind = g.isSupportArea ? .standard : JourneyFallbacks.kind(for: g.title) }
      if !g.isSupportArea {
        if g.weeklyHours == nil { g.weeklyHours = JourneyFallbacks.hours(for: g.goalKind) }
        if (g.obstacles ?? []).isEmpty, let o = JourneyFallbacks.obstacle(from: derail) { g.obstacles = [o] }
      }
      for q in journey.questions where q.goal == g.title {
        guard let answer = journey.answer(for: q) else { continue }
        if q.prompt.hasPrefix("When is the exam") || q.prompt.hasSuffix("when is the exam or result?") {
          if g.resultDue == nil {
            let parsed = QuickCaptureParser.parse(answer, now: journey.start)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_GB")
            formatter.calendar = AppCalendar.current
            formatter.defaultDate = journey.start
            var date = parsed.dueDate ?? parsed.date
            for format in ["d MMMM yyyy", "d MMM yyyy", "d/M/yyyy", "d MMMM", "d MMM", "d/M"] where date == nil {
              formatter.dateFormat = format
              date = formatter.date(from: answer)
            }
            if let d = date, d < journey.start, answer.range(of: #"[0-9]{4}"#, options: .regularExpression) == nil {
              date = AppCalendar.current.date(byAdding: .year, value: 1, to: d)
            }
            g.resultDue = date
          }
        } else if q.options.contains("Mostly revising") {
          g.materialProgress = journey.choices[q.prompt] ?? answer
          if g.started == nil { g.started = journey.notes[q.prompt] }
        } else if q.prompt.localizedCaseInsensitiveContains("what does finished") {
          if g.doneDefinition == nil { g.doneDefinition = answer }
        } else if g.started == nil { g.started = answer }
      }
      updateDraftGoal(g)
      let carriedOwn = g.isCarried && (journey.carry.first { $0.id == g.id }?.openMilestones ?? 0) > 0
      if journey.milestones(for: g.id).isEmpty && !carriedOwn { journey.milestones += starterDraft(g) }
    }
    journey.planByCoach = false
  }

  private func starterDraft(_ goal: DraftGoal) -> [DraftMilestone] {
    // A support area is there to keep in view. Tasks nobody asked for would only be noise.
    guard !goal.isSupportArea else { return [] }
    var weeks = journey.weeks
    if let date = goal.resultDue {
      let days = AppCalendar.current.dateComponents([.day], from: journey.start, to: date).day ?? 0
      weeks = min(weeks, max(1, days / 7))
    }
    let stages = StarterPlans.make(title: goal.title, kind: goal.goalKind, weeks: weeks, support: goal.isSupportArea,
      done: goal.doneDefinition, started: goal.started, routine: goal.routine, progress: goal.materialProgress,
      weeklyMinutes: goal.weekMinutes, sessions: goal.weekCount, length: goal.sessionLength ?? (goal.weekCount > 0 ? goal.weekLength : nil),
      days: goal.sessionDays ?? [], timing: goal.preferredTime?.rawValue)
    return stages.map { stage in
      DraftMilestone(goalID: goal.id, title: stage.title, tasks: stage.steps.map { step in
        let routineMinutes = step.title == goal.routine ? TaskText.minutes(in: step.title) : nil
        return DraftTask(title: step.title, minutes: min(120, max(10, routineMinutes ?? step.minutes)))
      }, dueWeek: stage.week, starter: true, tasksFor: stage.title)
    }
  }

  /// Refresh only untouched local plans. Keep IDs stable for expanded rows and previously committed drafts.
  func updateDraftGoal(_ new: DraftGoal) {
    guard let i = journey.goals.firstIndex(where: { $0.id == new.id }) else { return }
    let old = journey.goals[i]
    journey.goals[i] = new
    if old.title != new.title {
      // A commitment is its support area, so a new name here is its name on the week page too.
      if !new.title.trimmingCharacters(in: .whitespaces).isEmpty, let c = journey.commitments?.firstIndex(where: { $0.id == new.id }) {
        journey.commitments?[c].title = new.title
      }
      for k in journey.questions.indices where journey.questions[k].goal == old.title {
        let q = journey.questions[k], prompt = q.prompt.replacingOccurrences(of: "“\(old.title)”", with: "“\(new.title)”")
        journey.questions[k] = InterviewQuestion(prompt: prompt, options: q.options, goal: new.title)
        if prompt != q.prompt {
          journey.choices[prompt] = journey.choices.removeValue(forKey: q.prompt)
          journey.notes[prompt] = journey.notes.removeValue(forKey: q.prompt)
          journey.plannedAnswers?[prompt] = journey.plannedAnswers?.removeValue(forKey: q.prompt)
        }
      }
    }
    guard journey.planned, !journey.planByCoach, !new.isCarried, !new.title.isEmpty else { return }
    let existing = journey.milestones(for: new.id)
    if existing.isEmpty {
      if old.title.isEmpty { journey.milestones += starterDraft(new) }
      return
    }
    guard existing.allSatisfy({ $0.starter == true }) else { return }
    func preservingIDs(_ goal: DraftGoal) -> [DraftMilestone] {
      var result = starterDraft(goal)
      for i in result.indices where existing.indices.contains(i) {
        result[i].id = existing[i].id
        for j in result[i].tasks.indices where existing[i].tasks.indices.contains(j) {
          result[i].tasks[j].id = existing[i].tasks[j].id
        }
      }
      return result
    }
    guard preservingIDs(old) == existing else { return }
    journey.milestones.removeAll { $0.goalID == new.id }
    journey.milestones += preservingIDs(new)
  }

  /// New tasks for one renamed milestone, from its title. Works without the coach.
  func updateTasks(of id: UUID) {
    guard let i = journey.milestones.firstIndex(where: { $0.id == id }) else { return }
    let m = journey.milestones[i], goal = journey.goals.first { $0.id == m.goalID }
    let length = goal.map { $0.weekCount > 0 ? $0.weekLength : 60 } ?? 60
    journey.milestones[i].tasks = StarterPlans.steps(for: m.title, minutes: length).map { DraftTask(title: $0.title, minutes: $0.minutes) }
    journey.milestones[i].tasksFor = m.title
  }

  func redraftMilestones(for goal: UUID) {
    guard aiOn, let draft = journey.goals.first(where: { $0.id == goal }) else { return }
    commitSeason()
    let words = (["Season: \(journey.weeks) weeks."] + (draft.context.isEmpty ? [] : [draft.context]) + notDoingLine).joined(separator: "\n")
    ask(.draftMilestones, words: words, goal: goal, only: [goal], fallback: {}) { [weak self] result in
      guard let self, case .milestones(let drafts)? = result.seasonDraft,
            self.journey.goals.contains(where: { $0.id == goal }) else { return }
      self.journey.milestones.removeAll { $0.goalID == goal }
      let share = (100.0 / Double(max(1, drafts.count))).rounded()
      let weeks = self.journey.goals.first { $0.id == goal }.map { self.journey.lastWeek(for: $0) } ?? self.journey.weeks
      self.journey.milestones += drafts.enumerated().map { i, m in
        DraftMilestone(goalID: goal, title: m.title, tasks: m.tasks.map { DraftTask(title: $0.title, minutes: $0.minutes, note: $0.note.isEmpty ? nil : $0.note, beforeOthers: $0.beforeOthers) },
                       weight: share, dueWeek: max(1, Int((Double(i + 1) / Double(drafts.count) * Double(weeks)).rounded())))
      }
    }
  }

  // MARK: Other commitments

  func addCommitment(_ title: String) {
    journey.commitments = (journey.commitments ?? []) + [Commitment(title: title, endMinute: title == "Job" ? 17 * 60 : 15 * 60)]
    saveCommitments()
  }
  func removeCommitment(_ id: UUID) {
    if journey.goals.contains(where: { $0.id == id }) { return removeGoal(id) }
    journey.commitments?.removeAll { $0.id == id }
    saveCommitments()
  }
  func setCommitment(_ new: Commitment) {
    guard let i = journey.commitments?.firstIndex(where: { $0.id == new.id }) else { return }
    journey.commitments?[i] = new
    saveCommitments()
  }

  /// Each one is a support area, and its hours a repeating protected window only that area's tasks may use. Saved as they
  /// change, so the free time shown is right at once.
  func saveCommitments() {
    let list = journey.commitments ?? []
    for c in list where c.named {
      if let i = journey.goals.firstIndex(where: { $0.id == c.id }) { journey.goals[i].title = c.title }
      else { journey.goals.append(DraftGoal(id: c.id, title: c.title, priority: .worth, colour: 7, isSupportArea: true)) }
    }
    let live = Set(list.filter(\.named).map(\.id))
    for id in list.map(\.id) where !live.contains(id) { journey.goals.removeAll { $0.id == id } }
    guard let env, !fixture else { return }
    commitSeason()
    measureFreeTime()
    env.mirror([])
  }

  /// Puts the windows in step with the commitments. Only windows setup made are changed.
  private func writeCommitments(_ d: inout AppData) {
    let now = AppClock.now, cal = AppCalendar.current
    var rules = d.protectedRules ?? []
    let before = rules
    let wanted = (journey.commitments ?? []).filter { c in c.named && !c.days.isEmpty && journey.goals.contains { $0.id == c.id } }
    for c in wanted {
      var rule = rules.first { $0.id == c.rule }
        ?? ProtectedRule(id: c.rule, weekdays: c.days, startMinute: c.startMinute, endMinute: c.endMinute, startDay: cal.startOfDay(for: now), now: now)
      let same = rule.weekdays == c.days && rule.startMinute == c.startMinute && rule.endMinute == c.endMinute && !rule.isDeleted
      rule.weekdays = c.days; rule.startMinute = c.startMinute; rule.endMinute = c.endMinute
      rule.protectedGoalId = c.id
      rule.deletedAt = nil
      if !same { rule.updatedAt = now }
      if let i = rules.firstIndex(where: { $0.id == c.rule }) { rules[i] = rule } else { rules.append(rule) }
    }
    let keep = Set(wanted.map(\.rule)), mine = Set((journey.commitments ?? []).map(\.rule)).union(journey.removedWindows ?? [])
    for i in rules.indices where mine.contains(rules[i].id) && !keep.contains(rules[i].id) && !rules[i].isDeleted {
      rules[i].deletedAt = now; rules[i].updatedAt = now
    }
    guard rules != before else { return }
    d.protectedRules = rules
    ProtectedWindows.sync(&d, now: now, calendar: cal)
  }

  // MARK: Time check

  var firstWeek: DateInterval {
    let today = AppCalendar.today(now: AppClock.now)
    let start = max(journey.start, today)
    let week = AppCalendar.current.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)
    // Nothing is planned past a season that ends sooner.
    return DateInterval(start: start, end: journey.end > start ? min(week, journey.end) : week)
  }

  /// Free hours in the first week after work hours, timed events (when linked) and existing blocks.
  func measureFreeTime() {
    if fixture { return }
    guard let env else { return }
    var input = env.input(firstWeek)
    if !journey.calendarLinked { input.events = [] }
    input.now = max(input.now, firstWeek.start)
    journey.freeHours = Double(FirstWeekPlanner.freeMinutes(input: input, mealGaps: env.store.settings.planner.avoidsMeals, budgets: weekBudgets(env))) / 60
  }

  var overBy: Double {
    guard let free = journey.freeHours else { return 0 }
    let over = max(0, journey.neededHours - free)
    // "Keep anyway" covers the overrun it was said to, not a larger one later.
    return journey.overAccepted && over <= (journey.acceptedOver ?? over) + 0.01 ? 0 : over
  }
  func keepAnyway() { journey.overAccepted = false; journey.acceptedOver = overBy; journey.overAccepted = true }

  /// Keep explicitly sized sessions intact and divide the balance among flexible goals.
  var fittedHours: [UUID: Double]? {
    guard let free = journey.freeHours else { return nil }
    let fixed = journey.focusGoals.filter { $0.weekCount > 0 }.reduce(0) { $0 + $1.weekMinutes }
    let flexible = journey.focusGoals.filter { $0.weekCount == 0 }
    guard let minutes = FirstWeekPlanner.fit(minutes: Int((free * 60).rounded()) - fixed,
                                              weights: flexible.map(\.weekMinutes)) else { return nil }
    return Dictionary(uniqueKeysWithValues: zip(flexible.map(\.id), minutes.map { Double($0) / 60 }))
  }

  /// The most sessions a week a goal's days allow; training keeps a rest day.
  private func maxSessions(_ goal: DraftGoal) -> Int {
    let days = goal.sessionDays?.count ?? store?.settings.planner.workDays.count ?? 7
    return min(days, FirstWeekPlanner.isWorkout(goal.title) ? 6 : 7)
  }

  /// Sessions or hours a week that reach the target, when the week has room.
  func weeklyFix(_ goal: DraftGoal, _ short: GoalSums.Shortfall) -> Double? {
    switch short.unit {
    case .sessions:
      guard Int(short.weekly) <= maxSessions(goal) else { return nil }
      let extra = Double((Int(short.weekly) - goal.weekCount) * goal.weekLength) / 60
      return journey.neededHours + extra <= (journey.freeHours ?? .infinity) ? short.weekly : nil
    case .hours:
      guard goal.weekCount == 0 else { return nil }
      return GoalSums.raised(Double(goal.weekMinutes) / 60, to: short.weekly, total: journey.neededHours, free: journey.freeHours)
        .flatMap { $0 >= short.weekly ? $0 : nil }
    }
  }

  func setWeekly(_ amount: Double, for id: UUID) {
    guard var goal = journey.goals.first(where: { $0.id == id }) else { return }
    if goal.weekCount > 0 { goal.weekSessions = Int(amount) } else { goal.weeklyHours = amount; goal.hoursBasis = nil }
    updateDraftGoal(goal)
    journey.plan = nil
  }

  /// Lowers the target to what the week reaches, in the title and "Done when" too.
  func aimLower(_ id: UUID) {
    guard var goal = journey.goals.first(where: { $0.id == id }), let short = journey.shortfall(goal) else { return }
    aim(&goal, for: short)
    updateDraftGoal(goal)
  }

  private func aim(_ goal: inout DraftGoal, for short: GoalSums.Shortfall) {
    goal.target = Double(short.reached)
    goal.title = GoalSums.replacing(short.target, with: short.reached, in: goal.title)
    goal.doneDefinition = goal.doneDefinition.map { GoalSums.replacing(short.target, with: short.reached, in: $0) }
  }

  /// The coach's safer hours, within a comfortable week.
  func saferHours(_ goal: DraftGoal, _ outlook: GoalOutlook) -> Double? {
    guard goal.weekCount == 0, let wanted = outlook.saferHours else { return nil }
    return GoalSums.raised(goal.weeklyHours ?? 0, to: wanted, total: journey.neededHours, free: journey.freeHours)
  }

  func fitHours() {
    guard let targets = fittedHours else { return }
    for i in journey.goals.indices {
      var goal = journey.goals[i]
      guard let target = targets[goal.id] else { continue }
      goal.weeklyHours = target
      goal.hoursBasis = "Cut to fit your free time."
      updateDraftGoal(goal)
    }
    journey.overAccepted = false
    journey.plan = nil
  }

  /// The season length that would let goals without a fixed date spread their total time, if 26 weeks or fewer.
  var spreadWeeks: Int? {
    guard let free = journey.freeHours, free > 0 else { return nil }
    let flexible = journey.focusGoals.filter { $0.weekCount == 0 && $0.goalKind != .outcome && $0.resultDue == nil }
    let fixed = journey.focusGoals.filter { $0.weekCount > 0 || $0.goalKind == .outcome || $0.resultDue != nil }.reduce(0.0) { $0 + Double($1.weekMinutes) / 60 }
    let flexNeed = flexible.reduce(0) { $0 + ($1.weeklyHours ?? 0) }
    guard flexNeed > 0, free > fixed else { return nil }
    let weeks = Int((Double(journey.weeks) * flexNeed / (free - fixed)).rounded(.up))
    return weeks > journey.weeks && weeks <= 26 ? weeks : nil
  }

  func spread(to weeks: Int) {
    let ratio = Double(journey.weeks) / Double(weeks)
    for i in journey.goals.indices where !journey.goals[i].isSupportArea && journey.goals[i].weekCount == 0 && journey.goals[i].goalKind != .outcome && journey.goals[i].resultDue == nil {
      if let h = journey.goals[i].weeklyHours {
        var goal = journey.goals[i]
        goal.weeklyHours = max(0.5, (h * ratio * 2).rounded() / 2)
        updateDraftGoal(goal)
      }
    }
    journey.weeks = weeks
    journey.customWeeks = true
    refit()
  }

  func dropLowest() {
    guard journey.focusGoals.count > 1, let last = journey.focusGoals.last else { return }   // the one the button names
    removeGoal(last.id)
  }

  // MARK: Persistence

  /// New season: carried goals join the season (and the ranking); finished goals are marked complete;
  /// habits and the hours/blocking setup stay or reset as chosen.
  func applyCarry() {
    guard isNewSeason, let store, !fixture else {
      if isNewSeason { addCarriedDrafts() }
      return
    }
    let j = journey
    var putAway = j.archivedHabits ?? []
    store.mutate(undoable: false) { d in
      for c in j.carry {
        guard let i = d.goals.firstIndex(where: { $0.id == c.id }) else { continue }
        if c.action == .finish, d.goals[i].completedAt == nil {
          d.goals[i].completedAt = Date(); d.goals[i].updatedAt = Date()
        } else if c.action != .finish, c.finished == true {
          d.goals[i].completedAt = nil; d.goals[i].updatedAt = Date()
        }
        if c.action != .keep, d.goals[i].seasonId == j.seasonID, let old = c.season {
          d.goals[i].seasonId = old; d.goals[i].updatedAt = Date()
        }
      }
      if !j.keepHabits, var habits = d.habits {
        for i in habits.indices where !habits[i].archived { habits[i].archived = true; habits[i].updatedAt = Date(); putAway.append(habits[i].id) }
        d.habits = habits
      } else if j.keepHabits, !putAway.isEmpty, var habits = d.habits {
        for i in habits.indices where putAway.contains(habits[i].id) { habits[i].archived = false; habits[i].updatedAt = Date() }
        d.habits = habits
        putAway = []
      }
    }
    journey.archivedHabits = putAway.isEmpty ? nil : putAway
    for i in journey.carry.indices {
      let c = journey.carry[i]
      journey.carry[i].finished = c.action == .finish
    }
    if !j.keepSetup && j.setupReset != true {
      journey.setupReset = true
      journey.setupBefore = .init(store.settings)
      store.updateSettings { s in
        let fresh = AppData().settings
        s.planner.workDays = Defaults.workDays(calendar: AppCalendar.current)
        s.planner.hours = fresh.planner.hours
        s.planner.deepWorkStartMinute = fresh.planner.deepWorkStartMinute
        s.planner.deepWorkEndMinute = fresh.planner.deepWorkEndMinute
        s.focus.presets = fresh.focus.presets
      }
    } else if j.keepSetup, let old = j.setupBefore {
      // Anything set again since the reset stays.
      let fresh = SeasonJourney.SetupBefore(AppData().settings)
      store.updateSettings { s in
        if s.planner.workDays == Defaults.workDays(calendar: AppCalendar.current) { s.planner.workDays = old.workDays }
        if s.planner.hours == fresh.hours { s.planner.hours = old.hours }
        if s.planner.deepWorkStartMinute == fresh.focusStart && s.planner.deepWorkEndMinute == fresh.focusEnd {
          s.planner.deepWorkStartMinute = old.focusStart; s.planner.deepWorkEndMinute = old.focusEnd
        }
        if s.focus.presets == fresh.presets { s.focus.presets = old.presets }
      }
      journey.setupReset = nil
      journey.setupBefore = nil
    }
    addCarriedDrafts()
  }

  private func addCarriedDrafts() {
    let keep = journey.carry.filter { $0.action == .keep }
    let dropped = Set(journey.carry.filter { $0.action != .keep }.map(\.id))
    journey.goals.removeAll { dropped.contains($0.id) }
    for c in keep where !journey.goals.contains(where: { $0.id == c.id }) {
      let existing = store?.data.goals.first { $0.id == c.id }
      var g = DraftGoal(id: c.id, title: c.title, colour: c.colour, carried: true)
      if let existing { g.take(existing) }
      journey.goals.insert(g, at: journey.goals.filter(\.isCarried).count)
    }
  }

  /// The "Not doing this season" box: what's typed here, else what this season already has.
  var notDoing: Binding<String> {
    Binding(get: { [self] in
      journey.notDoing ?? store?.data.seasons.first { $0.id == journey.seasonID }?.limits.joined(separator: "\n") ?? ""
    }, set: { [self] in journey.notDoing = $0 })
  }

  /// Writes the season and its goals. Goals setup wrote and the user then removed from the draft are tombstoned;
  /// carried goals and goals made elsewhere never are.
  func commitSeason() {
    guard let store, !fixture else { return }
    if journey.seasonTitle.trimmingCharacters(in: .whitespaces).isEmpty {
      let others = store.data.seasons.filter { !$0.isDeleted && $0.id != journey.seasonID }.sorted { $0.start < $1.start }
      journey.seasonTitle = store.data.seasons.first { $0.id == journey.seasonID }?.title ?? Self.nextTitle(after: others.last?.title, count: others.count)
    }
    let j = journey
    let written = j.committed ?? []
    store.mutate(undoable: false) { d in
      var season = d.seasons.first { $0.id == j.seasonID } ?? Season(id: j.seasonID, title: j.seasonTitle, start: j.start, end: j.end)
      season.title = j.seasonTitle.trimmingCharacters(in: .whitespaces)
      season.start = j.start
      season.end = j.end
      if let text = j.notDoing { season.notDoing = Season.limits(from: text) }
      season.deletedAt = nil
      season.updatedAt = Date()
      if let i = d.seasons.firstIndex(where: { $0.id == j.seasonID }) { d.seasons[i] = season } else { d.seasons.append(season) }
      for (index, draft) in j.keptGoals.enumerated() {
        var goal = d.goals.first { $0.id == draft.id } ?? Goal(id: draft.id, seasonId: j.seasonID, title: draft.title)
        goal.seasonId = j.seasonID
        goal.title = draft.title.trimmingCharacters(in: .whitespaces)
        goal.priority = draft.priority
        goal.colorIndex = draft.colour
        goal.isSupportArea = draft.isSupportArea
        // Older drafts mirrored the reason into the notes; notes the user wrote stay.
        if !draft.isCarried, goal.notes.isEmpty || goal.notes == goal.why { goal.notes = draft.why }
        if !draft.why.isEmpty { goal.why = draft.why }
        goal.kind = draft.kind == .standard ? nil : draft.kind
        goal.weeklyHours = draft.savedWeeklyHours
        goal.weekRhythm = draft.rhythm
        goal.doneDefinition = draft.doneDefinition.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        if let obstacles = draft.obstacles {
          goal.obstacles = obstacles.filter {
            !$0.obstacle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
          }
        }
        if draft.goalKind == .outcome { goal.resultDue = draft.resultDue ?? goal.resultDue }
        if !draft.isCarried {
          draft.measureChoice.apply(to: &goal, target: draft.target, unit: draft.unit, weeklyHours: draft.savedWeeklyHours,
                                    weeklySessions: draft.weekCount, weeks: j.weeks)
        }
        goal.deletedAt = nil
        goal.updatedAt = Date().addingTimeInterval(Double(index) * 0.001)
        if let i = d.goals.firstIndex(where: { $0.id == draft.id }) { d.goals[i] = goal } else { d.goals.append(goal) }
      }
      let ids = Set(j.keptGoals.map(\.id))
      let carried = Set(j.carry.map(\.id))
      for i in d.goals.indices where d.goals[i].seasonId == j.seasonID && !ids.contains(d.goals[i].id)
        && !carried.contains(d.goals[i].id) && written.contains(d.goals[i].id) && d.goals[i].deletedAt == nil {
        d.goals[i].deletedAt = Date(); d.goals[i].updatedAt = Date()
      }
      writeCommitments(&d)
    }
    journey.committed = written.union(j.keptGoals.map(\.id)).union([j.seasonID])
  }

  /// Due date for a milestone: its own week, else spread evenly.
  func due(_ m: DraftMilestone, order: Int, of count: Int) -> Date {
    let cal = AppCalendar.current
    if let saved = m.savedDue, m.savedWeek == m.dueWeek { return saved }
    if let w = m.dueWeek {
      let due = cal.startOfDay(for: cal.date(byAdding: .day, value: min(journey.weeks, max(1, w)) * 7 - 1, to: journey.start)!)
      let goal = journey.goals.first { $0.id == m.goalID }
      if m.starter == true, let goal, let date = goal.resultDue {
        return StarterPlans.due(kind: goal.goalKind, order: order, count: count, start: journey.start,
                                deadline: date, calendar: cal)
      }
      // In the exam's own week, the work is due by the exam, not by that Sunday.
      if let goal, goal.goalKind == .outcome, let date = goal.resultDue, journey.lastWeek(for: goal) == w {
        return min(due, max(journey.start, cal.startOfDay(for: date)))
      }
      return due
    }
    let fraction = Double(order + 1) / Double(max(1, count))
    return cal.startOfDay(for: journey.start.addingTimeInterval(journey.end.timeIntervalSince(journey.start) * fraction - 3600))
  }

  /// Writes drafted milestones (weights and due dates) and their key tasks. Carried goals keep their own.
  func commitMilestones() {
    guard let store, !fixture else { return }
    commitSeason()
    let j = journey
    let drafted = j.keptGoals.filter { !j.milestones(for: $0.id).isEmpty || !$0.isCarried }
    let written = j.committed ?? []
    // Goals setup just removed take their milestones and tasks with them.
    let goalIDs = Set(j.keptGoals.map(\.id)).union((store.data.goals.filter { $0.isDeleted && written.contains($0.id) }).map(\.id))
    var saved = written
    let dues = Dictionary(uniqueKeysWithValues: drafted.flatMap { g -> [(UUID, Date)] in
      let list = j.milestones(for: g.id)
      return list.enumerated().map { ($0.element.id, due($0.element, order: $0.offset, of: list.count)) }
    })
    store.mutate(undoable: false) { d in
      var keepMilestones = Set<UUID>(), keepTasks = Set<UUID>()
      for goal in drafted {
        let base = d.milestones.filter { $0.goalId == goal.id && !$0.isDeleted && !j.milestones.map(\.id).contains($0.id) }.count
        let list = j.milestones(for: goal.id).filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
        let first = list.flatMap(\.tasks).filter {
          !$0.title.trimmingCharacters(in: .whitespaces).isEmpty &&
            ($0.beforeOthers ?? TaskText.mustComeFirst($0.title + " " + ($0.note ?? "")))
        }.map(\.id)
        var byId = Dictionary(d.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (order, m) in list.enumerated() {
          var milestone = d.milestones.first { $0.id == m.id } ?? Milestone(id: m.id, goalId: goal.id, title: m.title)
          milestone.title = m.title.trimmingCharacters(in: .whitespaces)
          milestone.order = base + order
          milestone.dueDate = dues[m.id]
          milestone.weight = m.weight
          milestone.isPreparation = goal.goalKind == .outcome && m.starter == true ? true : nil
          milestone.deletedAt = nil
          milestone.updatedAt = Date()
          if let i = d.milestones.firstIndex(where: { $0.id == m.id }) { d.milestones[i] = milestone } else { d.milestones.append(milestone) }
          keepMilestones.insert(m.id)
          for t in m.tasks where !t.title.trimmingCharacters(in: .whitespaces).isEmpty {
            var task = d.tasks.first { $0.id == t.id } ?? TaskItem(id: t.id, title: t.title)
            let split = TaskText.split(t.title, note: t.note)
            if task.title != t.title { task.title = split.title }
            if !split.note.isEmpty { task.notes = split.note }
            task.goalId = goal.id
            task.milestoneId = m.id
            for prerequisite in first.prefix(while: { $0 != task.id }) {
              task = TaskRules.addingDependency(task, on: prerequisite, byId: byId) ?? task
            }
            byId[task.id] = task
            task.estimateMinutes = max(5, min(600, t.minutes))
            task.deletedAt = nil
            task.updatedAt = Date()
            if let i = d.tasks.firstIndex(where: { $0.id == t.id }) { d.tasks[i] = task } else { d.tasks.append(task) }
            keepTasks.insert(t.id)
          }
        }
      }
      for i in d.milestones.indices where goalIDs.contains(d.milestones[i].goalId) && !keepMilestones.contains(d.milestones[i].id)
        && written.contains(d.milestones[i].id)
        && d.milestones[i].deletedAt == nil {
        d.milestones[i].deletedAt = Date(); d.milestones[i].updatedAt = Date()
      }
      for i in d.tasks.indices where d.tasks[i].goalId.map(goalIDs.contains) == true && d.tasks[i].milestoneId != nil
        && !keepTasks.contains(d.tasks[i].id) && written.contains(d.tasks[i].id)
        && d.tasks[i].deletedAt == nil && d.tasks[i].completedAt == nil {
        d.tasks[i].deletedAt = Date(); d.tasks[i].updatedAt = Date()
      }
      saved.formUnion(keepMilestones)
      saved.formUnion(keepTasks)
    }
    journey.committed = saved
  }

  // MARK: Promise

  /// Fills the letter: the coach's version when it wrote one, else the template.
  func writeLetter(_ letter: SeasonLetter?) {
    let l = letter ?? JourneyFallbacks.letter(goals: journey.keptGoals, weeks: journey.weeks, end: journey.lastDay, tone: journey.letterTone)
    journey.identity = l.identity
    journey.letterBody = l.body
    journey.whenHard = l.whenHard
    journey.letterByCoach = letter != nil
    journey.letterAsWritten = l.identity + l.body
    journey.letterWeeks = journey.weeks
  }
  /// The season got longer or shorter: a letter the user hasn’t touched follows.
  private func refitLetter() {
    guard journey.letterByCoach, let was = journey.letterWeeks, let body = journey.letterBody else { writeLetter(nil); return }
    journey.letterBody = body.replacingOccurrences(of: "\(was) weeks", with: "\(journey.weeks) weeks")
    journey.letterWeeks = journey.weeks
    journey.letterAsWritten = journey.identity + (journey.letterBody ?? "")
  }
  var letterEdited: Bool {
    journey.letterAsWritten.map { $0 != journey.identity + (journey.letterBody ?? "") } ?? false
  }

  func promise(for goal: DraftGoal) -> String {
    journey.promises[goal.id] ?? JourneyFallbacks.promise(for: goal, weeks: journey.weeks, start: journey.start)
  }

  /// Renders the drawn strokes to PNG for the manifesto.
  func signatureImage() -> Data? {
    guard journey.drawSignature, hasSignature else { return nil }
    let view = SignatureShape(strokes: journey.strokes).stroke(Color(hex: 0x1D1A16), style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
      .frame(width: DrawnSignature.box.width, height: DrawnSignature.box.height)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 3
    guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff) else { return nil }
    return rep.representation(using: .png, properties: [:])
  }

  /// Set while the bear writes the signature, just before setup moves on.
  @Published var signingSince: Date?
  static let signingTime = 1.5

  /// "Sign and continue": the signature is written on the bear's page first.
  func signThenAdvance(animated: Bool, then: @escaping () -> Void) {
    guard animated, journey.step == .promise, canContinue, signingSince == nil else {
      if signingSince == nil { then() }
      return
    }
    signingSince = Date()
    Task { [weak self] in
      try? await Task.sleep(for: .seconds(Self.signingTime + 0.6))
      guard let self else { return }
      let stillHere = signingSince != nil && journey.step == .promise && !closed
      signingSince = nil
      if stillHere { then() }
    }
  }

  func sign() {
    if journey.signedAt == nil { journey.signedAt = Date() }
    guard let store, !fixture else { return }
    let j = journey
    let goals = j.focusGoals
    let promises = goals.map { ManifestoCommitment(goalId: $0.id, why: $0.why, target: promise(for: $0)) }
    let body = (j.letterBody ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    let image = signatureImage()
    let name = j.drawSignature ? "Signed" : j.signature
    store.mutate(undoable: false) { d in
      guard let i = d.seasons.firstIndex(where: { $0.id == j.seasonID }) else { return }
      var m = Manifesto(title: j.identity, body: body, signedName: name, signedAt: j.signedAt, draftedByCoach: j.letterByCoach)
      m.identity = j.identity
      m.whenBehind = j.whenHard
      m.commitments = promises
      m.signatureImage = image
      d.seasons[i].manifesto = m
      d.seasons[i].updatedAt = Date()
    }
  }

  // MARK: Week one

  /// Plans the first week from each goal's hours a week: key tasks first, then goal sessions, spread over the days.
  func planFirstWeek() {
    guard let env, !fixture else { return }
    commitMilestones()
    let input = weekInput(env)
    let meals = env.store.settings.planner.avoidsMeals
    let asked = weekBudgets(env)
    let free = FirstWeekPlanner.freeMinutes(input: input, mealGaps: meals, budgets: asked)
    weekSums = (asked.reduce(0) { $0 + max(0, $1.minutes) }, free, FirstWeekPlanner.recommendedFill(asked, freeMinutes: free))
    let budgets = FirstWeekPlanner.budgets(asked, fill: weekFill, freeMinutes: free)
    journey.plan = FirstWeekPlanner.planHours(input: input, budgets: budgets, mealGaps: meals)
  }

  private func weekInput(_ env: AppEnvironment) -> PlanningInput {
    var input = journey.calendarLinked ? env.liveInput(firstWeek) : env.input(firstWeek)
    if !journey.calendarLinked { input.events = [] }
    input.now = max(input.now, firstWeek.start)
    return input
  }

  private func weekBudgets(_ env: AppEnvironment) -> [FirstWeekPlanner.GoalBudget] {
    journey.focusGoals.map { g in
      let tasks = journey.milestones(for: g.id).prefix(1).filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }.flatMap { m in
        m.tasks.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }.map { draft in
          env.store.task(draft.id) ?? TaskItem(id: draft.id, title: draft.title, goalId: g.id,
                                               milestoneId: m.id, estimateMinutes: draft.minutes)
        }
      }
      var budget = FirstWeekPlanner.GoalBudget(goalId: g.id, title: g.title, minutes: g.weekMinutes,
        tasks: tasks.filter { !$0.isDone }, sessions: g.weekCount, days: g.sessionDays, timing: g.timing)
      budget.prerequisites = journey.milestones(for: g.id).flatMap(\.tasks).compactMap { draft in
        guard draft.beforeOthers ?? TaskText.mustComeFirst(draft.title + " " + (draft.note ?? "")),
              let task = env.store.task(draft.id), !task.isDone else { return nil }
        return task
      }
      return budget
    }
  }

  /// Never silently drop reviewed sessions when the calendar or a protected scope changes.
  @discardableResult func keepPlan() -> Bool {
    guard let env, let plan = journey.plan, !plan.isEmpty, !journey.planKept, !fixture else { return true }
    var clean = FirstWeekPlanner.validated(plan, input: weekInput(env))
    guard clean.ops.count == plan.ops.count else { return false }
    clean.source = .user
    if env.accept(clean, partial: false, quiet: true) {
      journey.plan = clean
      journey.planKept = true
      return true
    }
    env.notice = nil
    return false
  }

  func finish() {
    guard let env else { return }
    if !fixture {
      env.store.updateSettings { $0.onboardingCompleted = true }
      if journey.remindersLinked { env.backgroundSync() }
      env.selectedSeasonID = journey.seasonID
      env.screen = .week
      closed = true
      try? FileManager.default.removeItem(at: draftURL)
    }
    if !fixture { Feedback.setupComplete() }
    env.showOnboarding = false
    let name = journey.seasonTitle
    let key = "season-start-\(journey.seasonID)"
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      CompletionMoment.show("\(name) started", key: key, big: true, playFeedback: false)
    }
  }

  // MARK: Calendar and reminders

  func connectCalendar() async {
    guard let env, let service = env.calendarService else { notice = "Calendar isn’t available on this Mac."; return }
    guard await service.requestCalendarAccess() else {
      calendarState = .denied
      notice = "Calendar access is off. Turn it on in System Settings › Privacy & Security."
      return
    }
    calendarState = .granted
    prepareCalendar()
  }

  func chooseCalendar(_ id: String) {
    guard let env, let service = env.calendarService else { return }
    do {
      let destination = try service.ensureDoBearCalendar(existingId: id)
      env.store.updateSettings { $0.doBearCalendarId = destination }
      journey.calendarNote = nil
      env.refreshEvents()
      measureFreeTime()
    } catch {
      journey.calendarNote = "Couldn’t use that calendar. Choose another writable calendar."
    }
  }

  func prepareCalendar() {
    guard let env, let service = env.calendarService else { return }
    journey.calendarLinked = true
    calendars = service.calendars()
    do {
      // A dedicated "DoBear" calendar by default, so blocks never land in a shared personal calendar.
      let id = try service.ensureDoBearCalendar(existingId: env.store.settings.doBearCalendarId)
      env.store.updateSettings { $0.doBearCalendarId = id }
      calendars = service.calendars()
      journey.calendarChoiceMade = true
      journey.calendarNote = nil
    } catch {
      journey.calendarNote = calendars.contains(where: \.isWritable)
        ? "I couldn’t create the DoBear calendar. Pick one to write your blocks to."
        : "Apple Calendar hasn’t shared any calendars yet. Open Calendar, then try again."
    }
    env.refreshEvents()
    measureFreeTime()
  }

  func connectReminders() async {
    guard let env, let service = env.remindersService else { notice = "Reminders isn’t available on this Mac."; return }
    guard await service.requestRemindersAccess() else {
      remindersState = .denied
      notice = "Reminders access is off. Turn it on in System Settings › Privacy & Security."
      return
    }
    remindersState = .granted
    readLists(service)
    prepareReminders()
  }

  private func prepareReminders() {
    guard let store else { return }
    journey.remindersLinked = true
    // The user's own default list, in any language. Without one they choose: never just the first list there is.
    guard journey.remindersChoiceMade != true, store.settings.syncReminders, let defaultList,
          store.settings.remindersListId == nil || !lists.contains(where: { $0.id == store.settings.remindersListId }) else { return }
    store.updateSettings { $0.remindersListId = defaultList }
  }

  private func readLists(_ service: (any RemindersService)?) {
    lists = service?.lists() ?? []
    let id = service?.defaultListId()
    defaultList = lists.contains { $0.id == id && $0.isWritable } ? id : nil
  }
}

/// Signature strokes as a path in the given rect (points stored on a 0–1 square).
struct SignatureShape: Shape {
  let strokes: [SignatureStroke]
  func path(in rect: CGRect) -> Path {
    var p = Path()
    for s in strokes {
      let pts = stride(from: 0, to: s.points.count - 1, by: 2).map {
        CGPoint(x: rect.minX + s.points[$0] * rect.width, y: rect.minY + s.points[$0 + 1] * rect.height)
      }
      guard let first = pts.first else { continue }
      p.move(to: first)
      if pts.count == 1 { p.addLine(to: first) }
      for i in 1..<max(1, pts.count) where i < pts.count {
        let mid = CGPoint(x: (pts[i - 1].x + pts[i].x) / 2, y: (pts[i - 1].y + pts[i].y) / 2)
        p.addQuadCurve(to: mid, control: pts[i - 1])
      }
      if let last = pts.last { p.addLine(to: last) }
    }
    return p
  }
}
