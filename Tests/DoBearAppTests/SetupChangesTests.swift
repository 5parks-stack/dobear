@testable import DoBearAI
import DoBearCore
import XCTest
@testable import DoBear

/// Changes made after going Back, or after leaving and reopening setup, are kept and followed.
@MainActor final class SetupChangesTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-setup-changes-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.showOnboarding = true
  }
  override func tearDown() async throws {
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }
  private func open() -> OnboardingFlow {
    env.showOnboarding = true
    let flow = OnboardingFlow(); flow.attach(env); return flow
  }
  private func start(_ words: String, ai: Bool = false) -> OnboardingFlow {
    store.updateSettings { $0.userName = "Sam"; $0.ai.enabled = ai; $0.ai.provider = .claudeCode; $0.ai.providerChosen = true }
    let flow = open()
    flow.journey.welcomed = true; flow.advance()
    flow.journey.coachChosen = true; flow.journey.ramble = words
    if ai { flow.journey.approveSending(to: .claudeCode) }
    return flow
  }
  private func go(_ flow: OnboardingFlow, to step: OnboardingStep) {
    for _ in 0..<12 where flow.journey.step != step { if flow.journey.step.rawValue < step.rawValue { flow.advance() } else { flow.back() } }
    XCTAssertEqual(flow.journey.step, step)
  }
  private func settle(_ flow: OnboardingFlow) async {
    for _ in 0..<200 where flow.busySkill != nil { try? await Task.sleep(nanoseconds: 5_000_000) }
  }
  private func scanReply(_ titles: [String]) -> String {
    let goals = titles.map { #"{"title":"\#($0)","kind":"standard"}"# }.joined(separator: ",")
    let q = ["one", "two", "three"].map { #"{"prompt":"Coach \#($0)?","goal":null,"options":[]}"# }.joined(separator: ",")
    return #"{"goals":[\#(goals)],"questions":[\#(q)]}"#
  }
  private func decode(_ reply: String, _ preview: GatewayPreview) throws -> SkillResult {
    let log = AIRequestLogEntry(skill: "test", provider: .claudeCode, sharedSummary: [], characterCount: 0, outcome: "Sent")
    return try SkillValidator.decode(reply, preview: preview, log: log)
  }
  struct Down: Error {}

  func testDrawnSignatureIsCutToItsInkAndKeepsItsShape() throws {
    let flow = start("piano")
    flow.journey.drawSignature = true
    flow.journey.strokes = [SignatureStroke(points: [0.1, 0.25, 0.3, 0.75, 0.5, 0.25])]
    let drawn = try XCTUnwrap(DrawnSignature(try XCTUnwrap(flow.signatureImage())))
    XCTAssertEqual(drawn.size.width, 0.4 * 340, accuracy: 6)
    XCTAssertEqual(drawn.size.height, 0.5 * 64, accuracy: 10)
    XCTAssertNil(DrawnSignature(Data("not a picture".utf8)))
  }

  // Goals that don't add up, or are tight with room to spare
  private func drafted(_ goal: DraftGoal, words: String, target: String, title: String, outlook: String = "null") throws -> OnboardingFlow {
    let flow = start(words)
    flow.journey.weeks = 6
    flow.journey.goals = [goal]
    flow.journey.freeHours = 100
    let json = #"{"goals":[{"title":"\#(title)","kind":"standard","why":"W","priority":"must","weeklyHours":20,"hoursBasis":"120 h over 6 weeks","done":"All 23 done","target":\#(target),"resultDue":null,"ifThen":[],"outlook":\#(outlook),"milestones":[{"title":"Start","weight":50,"dueWeek":2,"tasks":[{"title":"Begin","note":null,"minutes":60}]},{"title":"Finish","weight":50,"dueWeek":6,"tasks":[{"title":"End","note":null,"minutes":60}]}]}]}"#
    var input = CoachInput(data: store.data); input.words = "x"
    guard case .plan(let plan)? = try decode(json, env.coach.preview(skill: .draftSeasonGoals, input: input)).seasonDraft else { throw Down() }
    flow.apply(plan)
    return flow
  }
  func testTargetTheUserGaveStaysWithFixes() throws {
    let flow = try drafted(DraftGoal(title: "Go to the gym 23 times"), words: "gym 23 times", target: #"23,"unit":"sessions""#, title: "Go to the gym 23 times")
    var goal = flow.journey.goals[0]
    XCTAssertEqual(goal.target, 23)
    let short = try XCTUnwrap(flow.journey.shortfall(goal))
    XCTAssertEqual(short.reached, 18)
    XCTAssertEqual(flow.weeklyFix(goal, short), 4)
    flow.setWeekly(4, for: goal.id)
    XCTAssertEqual(flow.journey.goals[0].weekCount, 4)
    XCTAssertNil(flow.journey.shortfall(flow.journey.goals[0]))
    flow.setWeekly(3, for: goal.id)
    flow.aimLower(goal.id)
    goal = flow.journey.goals[0]
    XCTAssertEqual(goal.target, 18)
    XCTAssertEqual(goal.title, "Go to the gym 18 times")
    XCTAssertEqual(goal.doneDefinition, "All 18 done")
    // No room in the days picked: only the lower target is offered.
    goal.target = 23; goal.sessionDays = [2, 4, 6]
    XCTAssertNil(flow.weeklyFix(goal, try XCTUnwrap(flow.journey.shortfall(goal))))
  }
  func testTargetTheCoachInventedFitsTheWeek() throws {
    let flow = try drafted(DraftGoal(title: "Go to the gym"), words: "gym", target: #"23,"unit":"sessions""#, title: "Go to the gym")
    XCTAssertEqual(flow.journey.goals[0].target, 18)
    XCTAssertNil(flow.journey.shortfall(flow.journey.goals[0]))
  }
  func testTightGoalOffersComfortableHours() throws {
    let flow = try drafted(DraftGoal(title: "Learn Spanish"), words: "Spanish", target: #"null,"unit":null"#, title: "Learn Spanish",
                           outlook: #"{"level":"tight","why":"Six weeks is short","saferHours":26,"saferPlan":null}"#)
    let goal = flow.journey.goals[0]
    let warning = try XCTUnwrap(flow.journey.warning(goal))
    XCTAssertEqual(flow.saferHours(goal, warning), 26)
    flow.journey.freeHours = 38
    XCTAssertEqual(flow.saferHours(goal, warning), 22.5, "60% of 38 hours, in half hours")
    flow.setWeekly(26, for: goal.id)
    XCTAssertNil(flow.journey.warning(flow.journey.goals[0]))
    flow.setWeekly(15, for: goal.id)
    XCTAssertNotNil(flow.journey.warning(flow.journey.goals[0]))
  }

  // 1 carried "Done" / "Let go" after Back
  private func lastSeason() -> (Goal, Goal) {
    let old = Season(title: "Season 1", start: AppCalendar.today().addingTimeInterval(-30 * 86400), end: AppCalendar.today().addingTimeInterval(30 * 86400))
    store.upsert(old, in: \.seasons)
    let a = Goal(seasonId: old.id, title: "Alpha"), b = Goal(seasonId: old.id, title: "Beta")
    store.upsert(a, in: \.goals); store.upsert(b, in: \.goals)
    store.updateSettings { $0.userName = "Sam" }
    return (a, b)
  }
  func testDoneThenKeepAfterBack() {
    let (a, _) = lastSeason()
    let flow = open()
    flow.journey.carry[0].action = .finish
    flow.advance(); flow.back()
    flow.journey.carry[0].action = .keep
    flow.advance()
    XCTAssertNil(store.data.goals.first { $0.id == flow.journey.carry[0].id }?.completedAt, "Keep going is ignored: still completed \(a.title)")
  }
  func testLetGoAfterBack() {
    let (_, _) = lastSeason()
    let flow = open()
    let id = flow.journey.carry[0].id
    let was = store.data.goals.first { $0.id == id }!.seasonId
    flow.advance(); flow.back()
    flow.journey.carry[0].action = .leave
    flow.advance()
    XCTAssertEqual(store.data.goals.first { $0.id == id }!.seasonId, was, "Let go is ignored: goal moved into new season")
  }
  func testCarriedGoalRemovedLaterReturnsToItsSeason() {
    _ = lastSeason()
    let flow = open()
    let id = flow.journey.carry[0].id, was = store.data.goals.first { $0.id == id }!.seasonId
    flow.advance()
    XCTAssertEqual(store.data.goals.first { $0.id == id }!.seasonId, flow.journey.seasonID)
    flow.removeGoal(id)
    XCTAssertEqual(store.data.goals.first { $0.id == id }!.seasonId, was, "removed from the plan, yet still in the new season")
    XCTAssertFalse(store.data.goals.first { $0.id == id }!.isDeleted)
  }
  func testSeasonNameChangedAfterBackIsSaved() {
    _ = lastSeason()
    let flow = open()
    func saved() -> String? { store.data.seasons.first { $0.id == flow.journey.seasonID }?.title }
    flow.journey.seasonTitle = "Spring"
    flow.advance(); flow.back()
    flow.journey.seasonTitle = "Summer"
    flow.advance()
    XCTAssertEqual(saved(), "Summer")
    flow.back()
    flow.journey.seasonTitle = "  "
    flow.advance()
    XCTAssertEqual(saved(), "Summer", "a cleared name keeps the last one")
    let other = open()
    other.begin(.newSeason)
    other.journey.seasonTitle = ""
    other.advance()
    XCTAssertEqual(store.data.seasons.first { $0.id == other.journey.seasonID }?.title.isEmpty, false)
  }
  func testKeepSetupResetOnEveryContinue() {
    _ = lastSeason()
    let flow = open()
    flow.journey.keepSetup = false
    flow.advance()
    store.updateSettings { $0.planner.hours.startMinute = 6 * 60; $0.focus.presets = [BlockPreset(name: "Deep work")]; $0.focus.presets[0].domains = ["youtube.com"] }
    flow.back(); flow.advance()
    XCTAssertEqual(store.settings.planner.hours.startMinute, 6 * 60)
    XCTAssertEqual(store.settings.focus.presets.first?.domains, ["youtube.com"])
  }

  func testSwitchingHabitsAndHoursBackOnBringsThemBack() {
    _ = lastSeason()
    let old = Habit(title: "Old", schedule: .daily, now: Date()), kept = Habit(title: "Read", schedule: .daily, now: Date())
    store.mutate { $0.habits = [old, kept]; $0.habits![0].archived = true }
    store.updateSettings { $0.planner.workDays = [2, 4]; $0.planner.hours.startMinute = 6 * 60; $0.focus.presets = [BlockPreset(name: "Deep work")] }
    let before = store.settings
    let flow = open()
    flow.journey.keepHabits = false; flow.journey.keepSetup = false
    flow.advance()
    XCTAssertEqual(store.data.habits?.map(\.archived), [true, true])
    XCTAssertTrue(store.settings.focus.presets.isEmpty)
    flow.back(); flow.advance()
    flow.setUpLater()
    let again = open()
    again.back()
    again.journey.keepHabits = true; again.journey.keepSetup = true
    again.advance()
    XCTAssertEqual(store.data.habits?.map(\.archived), [true, false], "only the habits setup put away come back")
    XCTAssertEqual(store.settings.planner, before.planner)
    XCTAssertEqual(store.settings.focus.presets, before.focus.presets)
  }

  // 2 removal then leave setup
  func testRemovedGoalStaysRemovedAfterSetUpLater() {
    let flow = start("Run a 10k. Build a website. Learn Spanish")
    go(flow, to: .promise); go(flow, to: .goals)
    let gone = flow.journey.goals[2]
    flow.removeGoal(gone.id)
    flow.setUpLater()
    let back = open()
    XCTAssertFalse(back.journey.goals.contains { $0.id == gone.id }, "removed goal came back")
  }
  func testSeasonLengthSurvivesSetUpLater() {
    let flow = start("Run a 10k. Build a website")
    go(flow, to: .promise); go(flow, to: .start)
    flow.journey.weeks = 6
    flow.setUpLater()
    XCTAssertEqual(open().journey.weeks, 6)
  }

  // 3 goal removed with card X / Drop button returns
  func testDroppedGoalDoesNotReturn() {
    let flow = start("Run a 10k\nBuild a website\nLearn Spanish")
    go(flow, to: .goals)
    flow.dropLowest()
    go(flow, to: .dream)
    flow.journey.ramble += "\nRead ten books"
    flow.advance()
    XCTAssertFalse(flow.journey.goals.contains { $0.title == "Learn Spanish" }, "\(flow.journey.goals.map(\.title))")
  }

  // 4 removed goal leaves milestones and tasks
  func testRemovedGoalLeavesNoTasks() {
    let flow = start("Run a 10k. Build a website. Learn Spanish")
    go(flow, to: .promise); go(flow, to: .goals)
    let gone = flow.journey.goals[2].id
    flow.journey.goals.removeAll { $0.id == gone }; flow.journey.milestones.removeAll { $0.goalID == gone }
    go(flow, to: .promise)
    XCTAssertEqual(store.tasks.filter { $0.goalId == gone }.count, 0)
    XCTAssertEqual(store.milestones.filter { $0.goalId == gone }.count, 0)
  }

  // 5 answers changed after plan
  func testChangedAnswerIsRead() {
    let flow = start("Pass the CFA exam")
    flow.advance()
    let q = flow.journey.questions[0]
    flow.journey.notes[q.prompt] = "20 March"
    go(flow, to: .goals)
    let before = flow.journey.goals[0].resultDue
    XCTAssertNotNil(before)
    go(flow, to: .questions)
    flow.journey.notes[q.prompt] = "20 May"
    go(flow, to: .goals)
    XCTAssertNotEqual(flow.journey.goals[0].resultDue, before, "new exam date ignored")
  }
  func testAnswerSurvivesRename() {
    let flow = start("Build a website")
    flow.advance()
    let q = flow.journey.questions[0]
    var g = flow.journey.goals[0]; g.title = "Portfolio website"; flow.updateDraftGoal(g)
    flow.journey.notes[flow.journey.questions[0].prompt] = "Draft sent"
    _ = q
    go(flow, to: .goals)
    XCTAssertEqual(flow.journey.goals[0].doneDefinition, "Draft sent")
  }

  // 6 season length after plan
  func testShorterSeasonRefitsMilestones() {
    let flow = start("Build a website")
    go(flow, to: .goals)
    go(flow, to: .start)
    flow.journey.weeks = 6
    go(flow, to: .goals)
    let weeks = flow.journey.milestones.compactMap(\.dueWeek)
    XCTAssertTrue(weeks.allSatisfy { $0 <= 6 }, "due weeks \(weeks) in a 6 week season")
  }
  func testLetterFollowsSeasonLength() {
    let flow = start("Build a website")
    go(flow, to: .promise)
    XCTAssertTrue(flow.journey.letterBody!.contains("12 weeks"))
    go(flow, to: .start)
    flow.journey.weeks = 6
    go(flow, to: .promise)
    XCTAssertFalse(flow.journey.letterBody!.contains("12 weeks"), "letter still says 12 weeks")
  }
  func testToneKeepsEditedLetter() {
    let flow = start("Build a website")
    go(flow, to: .promise)
    flow.journey.letterBody = "My own words."
    go(flow, to: .questions)
    flow.journey.letterTone = .prove
    if flow.journey.planned && !flow.letterEdited { flow.writeLetter(nil) }
    go(flow, to: .promise)
    XCTAssertEqual(flow.journey.letterBody, "My own words.")
  }

  // 7 Keep anyway is permanent
  func testKeepAnywayResetsWhenNeedGrows() {
    let flow = start("Build a website")
    go(flow, to: .goals)
    var g = flow.journey.goals[0]; g.weeklyHours = 70; flow.updateDraftGoal(g)
    XCTAssertGreaterThan(flow.overBy, 0)
    flow.keepAnyway()
    go(flow, to: .week)
    store.updateSettings { $0.planner.workDays = [2] }
    go(flow, to: .goals)
    XCTAssertGreaterThan(flow.overBy, 0, "warning stays hidden after free time shrank")
  }

  // 8 new code: Back while a new goal is being planned
  func testBackWhileNewGoalIsPlanned() async {
    let flow = start("Build a website")
    go(flow, to: .goals)
    go(flow, to: .dream)
    flow.journey.ramble += ". Learn Spanish"
    go(flow, to: .week)
    store.updateSettings { $0.ai.enabled = true }
    flow.journey.approveSending(to: .claudeCode)
    flow.answer = { _ in try await Task.sleep(nanoseconds: 50_000_000); throw Down() }
    flow.advance()
    XCTAssertEqual(flow.busySkill, .draftSeasonGoals)
    flow.back(); flow.advance(); await settle(flow)
    let new = flow.journey.goals.last!
    XCTAssertFalse(flow.journey.milestones(for: new.id).isEmpty, "\(new.title) never planned")
  }

  // 9 AI failure / not sending after a coach reading wipes coach goals and plan
  func testFailedRereadKeepsGoals() async {
    let flow = start("piano\ngym", ai: true)
    var n = 0
    flow.answer = { p in n += 1; if n > 1 { throw Down() }; return try self.decode(self.scanReply(["Learn to play the piano", "Go to the gym"]), p) }
    flow.advance(); await settle(flow)
    let ids = flow.journey.goals.map(\.id)
    var g = flow.journey.goals[0]; g.weeklyHours = 9; flow.updateDraftGoal(g)
    flow.back(); flow.journey.ramble += "\nexams"; flow.advance(); await settle(flow)
    XCTAssertEqual(Array(flow.journey.goals.map(\.id).prefix(2)), ids, "\(flow.journey.goals.map(\.title))")
    XCTAssertEqual(flow.journey.goals[0].weeklyHours, 9)
  }
  // 10 new code: cancelled re-read forgets the settled goals
  func testCancelledRereadStillSendsSettledGoals() async {
    let flow = start("piano\ngym", ai: true)
    var sent: [String] = []
    flow.answer = { p in sent.append(String(decoding: p.request.bytes, as: UTF8.self)); try await Task.sleep(nanoseconds: 20_000_000); return try self.decode(self.scanReply(["Learn to play the piano", "Go to the gym"]), p) }
    flow.advance(); await settle(flow)
    flow.back(); flow.journey.ramble += "\nexams"; flow.advance(); flow.back(); flow.advance(); await settle(flow)
    XCTAssertTrue(sent.last!.contains("Goals already on my list"), sent.last!)
  }
  // 11 switching AI on wipes edited milestones
  func testTurningAIOnKeepsEditedPlan() async {
    let flow = start("piano\ngym")
    go(flow, to: .goals)
    flow.journey.milestones[0].title = "My own milestone"
    go(flow, to: .dream)
    store.updateSettings { $0.ai.enabled = true }
    flow.journey.approveSending(to: .claudeCode)
    flow.answer = { p in if p.skill != .seasonInterview { throw Down() }; return try self.decode(self.scanReply(["Learn to play the piano", "Go to the gym"]), p) }
    flow.advance(); await settle(flow)
    XCTAssertTrue(flow.journey.milestones.contains { $0.title == "My own milestone" }, "\(flow.journey.goals.map(\.title))")
  }
  func testRemovedCarriedGoalStaysRemoved() {
    _ = lastSeason()
    let flow = open()
    flow.advance()
    let gone = flow.journey.goals[0].id
    flow.removeGoal(gone)
    flow.back(); flow.advance()
    XCTAssertFalse(flow.journey.goals.contains { $0.id == gone })
  }
  // 12 removed goal's questions stay and are sent
  func testRemovedGoalQuestionsGo() {
    let flow = start("Build a website\nRun a 10k")
    flow.advance()
    flow.removeGoal(flow.journey.goals[1].id)
    XCTAssertFalse(flow.journey.questions.contains { $0.goal == "Run a 10k" })
  }

  func testRetypingANameFromEmptyKeepsItsAnswer() {
    let flow = start("Write a novel. Learn Spanish")
    go(flow, to: .questions)
    let q = flow.journey.questions[0]
    flow.journey.notes[q.prompt] = "Beginner"
    for title in ["", "P", "Play the piano"] {
      var g = flow.journey.goals[0]; g.title = title; flow.updateDraftGoal(g)
    }
    let now = flow.journey.questions.first { $0.goal == "Play the piano" }
    XCTAssertEqual(now.flatMap { flow.journey.answer(for: $0) }, "Beginner")
  }

  func testTheCoachesLetterFollowsTheSeasonLength() {
    let flow = start("Learn the piano")
    go(flow, to: .goals)
    flow.writeLetter(SeasonLetter(identity: "I finish things.", body: "These 12 weeks are mine.", tone: .prove, whenHard: "Small steps."))
    go(flow, to: .start)
    flow.journey.weeks = 6
    go(flow, to: .promise)
    XCTAssertEqual(flow.journey.letterBody, "These 6 weeks are mine.")
    XCTAssertTrue(flow.journey.letterByCoach)
  }

  func testStepsNeverFallAfterTheExam() {
    let flow = start("Pass my economics exam")
    go(flow, to: .questions)
    flow.journey.weeks = 6
    let cal = AppCalendar.current
    var g = flow.journey.goals[0]
    g.kind = .outcome
    let exam = cal.startOfDay(for: cal.date(byAdding: .day, value: 15, to: flow.journey.start)!)
    g.resultDue = exam
    flow.journey.goals[0] = g
    XCTAssertEqual(flow.journey.lastWeek(for: g), 3)
    let last = DraftMilestone(goalID: g.id, title: "Sit the exam", tasks: [], weight: 25, dueWeek: 3)
    XCTAssertEqual(flow.due(last, order: 3, of: 4), exam)
    let early = DraftMilestone(goalID: g.id, title: "Map the exam", tasks: [], weight: 25, dueWeek: 1)
    XCTAssertLessThan(flow.due(early, order: 0, of: 4), exam)
    g.resultDue = nil
    XCTAssertEqual(flow.journey.lastWeek(for: g), 6)
  }

  func testSessionsComeFromTheGoalsOwnWords() {
    XCTAssertEqual(DraftGoal(title: "Go to gym 4x a week").weekCount, 4)
    XCTAssertEqual(DraftGoal(title: "Read 5 times per week").weekCount, 5)
    XCTAssertEqual(DraftGoal(title: "Go to the gym").weekCount, 3)
    XCTAssertEqual(DraftGoal(title: "Finish the 12 week course").weekCount, 0)
    XCTAssertEqual(TaskText.split("Get good marks in my college exams", maxWords: TaskText.maxGoalWords).title, "Get good marks in my college exams")
  }

  func testRedraftingOneGoalLeavesTheOthersOnScreen() async {
    let flow = start("Learn the piano. Learn Spanish")
    go(flow, to: .goals)
    store.updateSettings { $0.ai.enabled = true }
    flow.journey.approveSending(to: .claudeCode)
    let a = flow.journey.goals[0].id, b = flow.journey.goals[1].id
    let before = flow.journey.milestones
    flow.answer = { _ in throw Down() }
    flow.redraftMilestones(for: b)
    XCTAssertEqual(flow.loadingGoals, [b])
    XCTAssertFalse(flow.wholePageLoading)
    XCTAssertFalse(flow.canContinue)
    await settle(flow)
    // A failure keeps the milestones and says so on that goal's card.
    XCTAssertEqual(flow.journey.milestones, before)
    XCTAssertEqual(flow.goalNotice?.id, b)
    XCTAssertNil(flow.notice)
    XCTAssertTrue(flow.loadingGoals.isEmpty)

    flow.answer = { _ in try await Task.sleep(nanoseconds: 50_000_000); throw Down() }
    flow.redraftMilestones(for: b)
    XCTAssertNil(flow.goalNotice)
    flow.cancelCoach()
    XCTAssertTrue(flow.loadingGoals.isEmpty)
    XCTAssertEqual(flow.journey.milestones(for: a), before.filter { $0.goalID == a })

    flow.redraftMilestones(for: b)
    flow.removeGoal(b)
    XCTAssertNil(flow.busySkill)

    // Redrafting everything still uses the whole page.
    flow.draftPlan(force: true)
    XCTAssertTrue(flow.wholePageLoading)
    await settle(flow)
  }
}

extension SetupChangesTests {
  func testDraftFirstActionSurvivesSetupAndBlocksSession() throws {
    let flow = open()
    var goal = DraftGoal(title: "Learn sailing")
    goal.weekSessions = 2
    goal.sessionLength = 60
    flow.journey.goals = [goal]
    let first = DraftTask(title: "Arrange clearance", minutes: 15, note: "Do this before the first session.")
    let later = DraftTask(title: "First lesson", minutes: 60)
    flow.journey.milestones = [DraftMilestone(goalID: goal.id, title: "Begin", tasks: [later, first])]
    flow.planFirstWeek()
    XCTAssertEqual(store.task(later.id)?.dependsOn, [first.id])
    XCTAssertEqual(flow.journey.plan?.ops.compactMap(\.after?.taskId), [first.id])
    XCTAssertEqual(flow.journey.plan?.ops.first?.after?.minutes, 15)
    XCTAssertTrue(flow.journey.plan?.summary.contains(first.title) == true)
    store.updateSettings { $0.planner.workDays = [] }
    flow.planFirstWeek()
    XCTAssertTrue(flow.journey.plan?.ops.isEmpty == true)
    XCTAssertTrue(flow.journey.plan?.notPlaced?.contains(first.id) == true)
  }

  func testSeasonMoveOneUndoAndNoSpace() throws {
    let cal = AppCalendar.current
    let today = AppCalendar.today(now: AppClock.now)
    func day(_ offset: Int, _ hour: Int = 0) -> Date {
      cal.date(byAdding: .day, value: offset, to: today)!.addingTimeInterval(Double(hour * 3600))
    }
    let season = Season(title: "Now", start: day(1), end: day(8))
    let other = Season(title: "Next", start: day(10), end: day(19))
    let goal = Goal(seasonId: season.id, title: "Study")
    let second = Goal(seasonId: other.id, title: "Travel")
    let exam = Milestone(goalId: goal.id, title: "Exam", dueDate: day(5), isPinned: true)
    let draft = Milestone(goalId: goal.id, title: "Draft", dueDate: day(4))
    let task = TaskItem(title: "Read", goalId: goal.id, dueDate: day(3))
    let blocks = [
      Block(title: "Study", goalId: goal.id, start: day(1, 9), end: day(1, 10)),
      Block(title: "Pinned", goalId: goal.id, start: day(3, 9), end: day(3, 10), isPinned: true),
      Block(title: "Done", goalId: goal.id, start: day(4, 9), end: day(4, 10), completedAt: today),
      Block(title: "Travel", goalId: second.id, start: day(3, 10), end: day(3, 11)),
      Block(title: task.title, taskId: task.id, goalId: goal.id, start: day(4, 11), end: day(4, 12))
    ]
    store.mutate(undoable: false) { d in
      d.seasons = [season, other]; d.goals = [goal, second]
      d.milestones = [exam, draft]; d.tasks = [task]; d.blocks = blocks
      d.settings.planner.workDays = Set(1...7)
      d.settings.planner.hours = WorkHours(startMinute: 540, endMinute: 1020)
      d.settings.planner.meals = []
      d.settings.planner.restDays = [day(2)]
      d.settings.planner.bufferMinutes = 0
    }
    env.events = [ExternalEvent(id: "e", calendarId: "c", calendarTitle: "Work", title: "Busy",
                                start: day(3, 11), end: day(3, 12), isAllDay: false, isPrivate: false)]
    var change = ChangeSet(source: .user, title: "Season", ops: [])
    change.edits = [season.edit(start: day(2), end: day(9), name: "Moved", moveWork: true)]
    XCTAssertTrue(env.accept(change, quiet: true))
    XCTAssertEqual(store.data.seasons[0].title, "Moved")
    XCTAssertEqual(store.data.blocks[0].start, day(3, 12))
    XCTAssertEqual(store.data.blocks[1...3], blocks[1...3])
    XCTAssertEqual(store.data.blocks[4].start, day(5, 11))
    XCTAssertEqual(store.data.milestones.map(\.dueDate), [day(5), day(5)])
    XCTAssertEqual(store.task(task.id)?.dueDate, day(4))
    XCTAssertNil(store.undo())
    XCTAssertEqual(store.data.seasons, [season, other])
    XCTAssertEqual(store.data.blocks, blocks)
    XCTAssertEqual(store.task(task.id)?.dueDate, day(3))
    XCTAssertEqual(store.data.milestones, [exam, draft])
    store.updateSettings { $0.planner.workDays = [] }
    XCTAssertTrue(env.accept(change, quiet: true))
    XCTAssertEqual(store.data.blocks, blocks)
    XCTAssertTrue(env.notice?.contains("Study") == true)
    XCTAssertFalse(Season.available(start: day(2), end: day(11), except: season.id, in: [season, other]))
    XCTAssertFalse(Season.available(start: day(2), end: day(2), except: season.id, in: [season]))
  }
}

extension SetupChangesTests {
  func testSeasonNumberTooLargeToIncrementFallsBackToSeasonCount() {
    XCTAssertEqual(OnboardingFlow.nextTitle(after: "Project \(Int.max)", count: 1), "Season 2")
  }
}
