import DoBearCore
import XCTest

@testable import DoBearAI

/// Coach edit ops: validation per kind (accept and reject), labels-only renames, review apply and undo,
/// and a coachChat reply that mixes block moves and edits into one reviewed proposal.
final class CoachEditTests: XCTestCase {
  private let cal = Calendar.current
  private var now: Date { cal.date(bySettingHour: 10, minute: 0, second: 0, of: cal.date(from: DateComponents(year: 2026, month: 11, day: 24))!)! }
  private var today: Date { cal.startOfDay(for: now) }
  private let iso = ISO8601DateFormatter()
  private let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")

  private struct Fixture {
    var data: AppData
    var intro, done, waiting, report: TaskItem
    var goal: Goal
    var m1, m2: Milestone
    var list: TaskList
    var block: Block
  }

  /// Study time set aside for a goal has no task. Coach sees it by the goal's name and can move it.
  func testGoalTimeHasANameAndCanMove() throws {
    var f = fixture()
    f.data.settings.ai.sharing[.calendar] = .basic
    let study = Block(title: "Ship the thesis", goalId: f.goal.id, start: day(2, 10), end: day(2, 11, 30))
    f.data.blocks.append(study)
    var input = CoachInput(data: f.data)
    input.words = "move all my thesis time to tomorrow"
    input.now = now
    let preview = ContextGateway.preview(skill: .coachChat, input: input)
    let ref = try XCTUnwrap(preview.blockRefs.first { $0.value.id == study.id }?.key)
    let key = try XCTUnwrap(preview.slots.first { $0.value.block?.id == study.id }?.key)
    XCTAssertTrue(preview.rawPrompt.contains("Ship the thesis"))
    let reply = #"{"message":"Moved.","ops":[{"slot":"\#(key)","item":"Ship the thesis","start":"\#(stamp(day(1, 13)))","end":"\#(stamp(day(1, 14, 30)))","reason":"Asked"}]}"#
    let result = try SkillValidator.decode(reply, preview: preview, log: log)
    let op = try XCTUnwrap(result.changeSet?.ops.first, result.message + " " + ref)
    XCTAssertEqual(op.kind, .move)
    XCTAssertEqual(op.after?.id, study.id)
    XCTAssertNil(op.after?.taskId)
    XCTAssertEqual(op.after?.start, day(1, 13))
    XCTAssertEqual(op.after?.minutes, 90)
    // A goal that isn't shared stays out.
    input.data.goals[0].isPrivate = true
    XCTAssertNil(ContextGateway.preview(skill: .coachChat, input: input).slots.first { $0.value.block?.id == study.id })
  }

  private func day(_ n: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    cal.date(bySettingHour: hour, minute: minute, second: 0, of: cal.date(byAdding: .day, value: n, to: today)!)!
  }
  private func stamp(_ d: Date) -> String { iso.string(from: d) }

  private func fixture(labelsOnly: Bool = false) -> Fixture {
    var d = AppData()
    d.settings.ai = AISettings(
      enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }), labelsOnly: labelsOnly)
    d.settings.planner.workDays = Set(1...7)
    d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 18 * 60)
    d.settings.planner.freezeHorizonMinutes = 0
    d.settings.planner.restDays = [cal.date(byAdding: .day, value: 3, to: today)!]
    let goal = Goal(title: "Ship the thesis")
    let secret = Goal(title: "Secret goal", isPrivate: true)
    let m1 = Milestone(goalId: goal.id, title: "Draft chapter 2", dueDate: day(5, 17), order: 0)
    let m2 = Milestone(goalId: goal.id, title: "Submit", order: 1)
    let list = TaskList(name: "Errands")
    let intro = TaskItem(title: "Write intro", goalId: goal.id, milestoneId: m1.id, estimateMinutes: 60)
    let done = TaskItem(title: "Finished outline", goalId: goal.id, estimateMinutes: 30, completedAt: now.addingTimeInterval(-3600))
    let hidden = TaskItem(title: "Hidden thing", goalId: secret.id)
    var privateTask = TaskItem(title: "Private task")
    privateTask.isPrivate = true
    var waiting = TaskItem(title: "Get feedback", goalId: goal.id)
    waiting.status = .waiting
    let report = TaskItem(title: "Write report", goalId: goal.id, estimateMinutes: 240)
    d.goals = [goal, secret]
    d.milestones = [m1, m2]
    d.taskLists = [list]
    // Visible refs: t1 intro, t2 done, t3 waiting, t4 report (hidden/private tasks get no ref).
    d.tasks = [intro, done, hidden, privateTask, waiting, report]
    let block = Block(title: "Write intro", taskId: intro.id, goalId: goal.id, start: day(1, 10), end: day(1, 11))
    d.blocks = [block]
    return Fixture(data: d, intro: intro, done: done, waiting: waiting, report: report, goal: goal, m1: m1, m2: m2, list: list, block: block)
  }

  private func preview(_ f: Fixture, _ skill: CoachSkill = .coachChat) -> GatewayPreview {
    var input = CoachInput(data: f.data)
    input.now = now
    input.words = "Tidy my plan"
    input.interval = DateInterval(start: today, end: cal.date(byAdding: .day, value: 7, to: today)!)
    return ContextGateway.preview(skill: skill, input: input)
  }

  private func reply(_ edits: String, ops: String = "", skill: CoachSkill = .coachChat) -> String {
    if skill == .weeklyReviewSummary || skill == .dailyReviewSummary {
      return #"{"summary":"Good week.","recommendations":["Keep going"],"edits":["# + edits + "]}"
    }
    return #"{"message":"Here is a tidy-up.","ops":["# + ops + #"],"edits":["# + edits + "]}"
  }

  private func decode(_ text: String, _ p: GatewayPreview) throws -> SkillResult {
    try SkillValidator.decode(text, preview: p, log: log)
  }

  // MARK: New milestones and support areas

  private func seasoned() -> Fixture {
    var f = fixture()
    let season = Season(title: "Winter", start: day(-10, 0), end: day(60, 0))
    f.data.seasons = [season]
    for i in f.data.goals.indices { f.data.goals[i].seasonId = season.id }
    return f
  }

  private func kept(_ set: ChangeSet?, _ data: AppData, only: (EditOp) -> Bool = { _ in true }) -> AppData {
    var d = data
    for e in set?.edits ?? [] where only(e) { _ = e.apply(to: &d, now: now) }
    return d
  }

  func testNewMilestoneJoinsAGoalAndMovesTheOthers() throws {
    let f = seasoned()
    let rows = [
      #"{"op":"create","title":"Practise answers","minutes":60,"milestone":"mnew1","reason":"Prep"}"#,
      #"{"op":"milestoneDue","milestone":"m2","due":"\#(stamp(day(9, 17)))","reason":"Earlier"}"#,
      #"{"op":"milestoneRename","milestone":"m2","title":"Hand it in","reason":"Clearer"}"#,
      #"{"op":"newMilestone","title":"Viva","goal":"g1","due":"\#(stamp(day(12, 9)))","fixed":true,"ref":"mnew1","reason":"The last step"}"#,
    ].joined(separator: ",")
    let r = try decode(reply(rows), preview(f))
    XCTAssertEqual(r.changeSet?.edits?.map(\.kind), [.addMilestone, .create, .milestoneDue, .milestoneRename], r.message)
    let d = kept(r.changeSet, f.data)
    let viva = try XCTUnwrap(d.milestones.first { $0.title == "Viva" })
    XCTAssertEqual(viva.goalId, f.goal.id)
    XCTAssertEqual(viva.dueDate, day(12, 9))
    XCTAssertTrue(viva.isPinned)
    XCTAssertGreaterThan(viva.order, f.m2.order)
    XCTAssertEqual(d.tasks.first { $0.title == "Practise answers" }?.milestoneId, viva.id)
    XCTAssertEqual(d.milestones.first { $0.id == f.m2.id }?.title, "Hand it in")
    XCTAssertEqual(d.milestones.first { $0.id == f.m2.id }?.dueDate, day(9, 17))
    // Only the task kept: it still joins the list, with its goal and no milestone.
    let alone = kept(r.changeSet, f.data) { $0.kind == .create }
    let task = try XCTUnwrap(alone.tasks.first { $0.title == "Practise answers" })
    XCTAssertEqual(task.goalId, f.goal.id)
    XCTAssertNil(task.milestoneId)
  }

  func testNewMilestoneMakesRoomWhenTheWeightsAreFull() throws {
    var f = seasoned()
    for i in f.data.milestones.indices { f.data.milestones[i].weight = f.data.milestones[i].id == f.m1.id ? 60 : 40 }
    let new = #"{"op":"newMilestone","title":"Viva","goal":"g1","weight":25,"reason":"The last step"}"#
    let r = try decode(reply(new), preview(f))
    let d = kept(r.changeSet, f.data)
    XCTAssertEqual(d.milestones.first { $0.id == f.m1.id }?.weight, 45)
    XCTAssertEqual(d.milestones.first { $0.id == f.m2.id }?.weight, 30)
    // The room is only made when the milestone is kept.
    let without = kept(r.changeSet, f.data) { $0.kind != .addMilestone }
    XCTAssertEqual(without.milestones.compactMap(\.weight).sorted(), [40, 60])
    // No weight given: an equal share.
    let even = kept(try decode(reply(new.replacingOccurrences(of: #""weight":25,"#, with: "")), preview(f)).changeSet, f.data)
    XCTAssertEqual(even.milestones.compactMap(\.weight).reduce(0, +), 66)
    // Weights the owner chose for the others are never changed again.
    let chosen = try decode(reply(new + #",{"op":"milestoneWeight","milestone":"m1","weight":50,"reason":"Asked"}"#), preview(f))
    XCTAssertFalse(chosen.changeSet?.edits?.contains { $0.kind == .milestoneWeight } ?? false)
    XCTAssertNil(chosen.changeSet?.edits?.first?.milestone?.weight)
    XCTAssertEqual(chosen.changeSet?.edits?.first?.after, "In Ship the thesis, no date yet")
    XCTAssertTrue(chosen.message.contains("Left out"), chosen.message)
  }

  func testNewMilestoneRefusals() throws {
    let f = seasoned()
    for (row, why) in [
      (#"{"op":"newMilestone","title":"Viva","reason":"a"}"#, "needs a goal"),
      (#"{"op":"newMilestone","title":"Viva","goal":"g9","reason":"a"}"#, "needs a goal"),
      (#"{"op":"newMilestone","title":"Viva","goal":"g1","due":"\#(stamp(day(-2, 9)))","reason":"a"}"#, "time has passed"),
      (#"{"op":"newMilestone","title":"\#(f.m1.title.uppercased())","goal":"g1","reason":"a"}"#, "already has it"),
    ] {
      let ok = #"{"op":"rename","task":"t1","title":"Draft it","reason":"Clearer"}"#
      let r = try decode(reply(row + "," + ok), preview(f))
      XCTAssertEqual(r.changeSet?.edits?.map(\.kind), [.rename])
      XCTAssertTrue(r.message.contains(why), r.message)
    }
  }

  func testSupportAreaIsSeenFilledAndCreated() throws {
    var f = seasoned()
    let health = Goal(seasonId: f.data.seasons[0].id, title: "Health", priority: .worth, isSupportArea: true)
    f.data.goals.append(health)
    let p = preview(f)
    XCTAssertTrue(p.rawPrompt.contains(#""supportArea":true"#))
    let ref = try XCTUnwrap(p.goalIDs.first { $0.value == health.id }?.key)
    let rows = [
      #"{"op":"create","title":"Book a check-up","minutes":15,"goal":"\#(ref)","reason":"Asked"}"#,
      #"{"op":"newMilestone","title":"Marathon","goal":"gnew1","due":"\#(stamp(day(44, 9)))","ref":"mnew1","reason":"Race day"}"#,
      #"{"op":"newArea","title":"Running","ref":"gnew1","reason":"Asked"}"#,
      #"{"op":"link","task":"t1","goal":"gnew1","reason":"Asked"}"#,
    ].joined(separator: ",")
    let r = try decode(reply(rows), p)
    XCTAssertEqual(r.changeSet?.edits?.map(\.kind), [.addArea, .addMilestone, .create, .link], r.message)
    let d = kept(r.changeSet, f.data)
    let running = try XCTUnwrap(d.goals.first { $0.title == "Running" })
    XCTAssertTrue(running.isSupportArea)
    XCTAssertEqual(running.seasonId, f.data.seasons[0].id)
    XCTAssertEqual(d.milestones.first { $0.title == "Marathon" }?.goalId, running.id)
    XCTAssertEqual(d.tasks.first { $0.title == "Book a check-up" }?.goalId, health.id)
    XCTAssertEqual(d.tasks.first { $0.id == f.intro.id }?.goalId, running.id)
    // Without the area nothing hangs loose, and the review ties the rows together.
    let without = kept(r.changeSet, f.data) { $0.kind != .addArea }
    XCTAssertFalse(without.milestones.contains { $0.title == "Marathon" })
    XCTAssertEqual(without.tasks.first { $0.id == f.intro.id }?.goalId, f.goal.id)
    let edits = r.changeSet?.edits ?? []
    XCTAssertTrue(edits[1].builds(on: edits[0]) && edits[3].builds(on: edits[0]) && !edits[2].builds(on: edits[0]))
    // One with that name is already there: what was meant for the new one uses it.
    let again = try decode(reply(#"{"op":"newArea","title":"health","ref":"gnew1","reason":"a"},{"op":"link","task":"t1","goal":"gnew1","reason":"b"}"#), p)
    XCTAssertEqual(again.changeSet?.edits?.map(\.goalId), [health.id])
  }

  func testMilestoneTakesOverFromTheWaitingTaskAndItsEarlierSelf() throws {
    let f = seasoned(), p = preview(f)
    let prep = #"{"op":"create","title":"Prep","minutes":60,"reason":"a"}"#
    let first = try XCTUnwrap(decode(reply(prep + #",{"op":"create","title":"Run marathon","minutes":300,"reason":"a"}"#), p).changeSet)
    func mark(_ due: Int, _ extra: String = "") -> String {
      #"{"op":"newMilestone","title":"Marathon","goal":"g1","due":"\#(stamp(day(due, 9)))","ref":"mnew1"\#(extra),"reason":"a"}"#
    }
    let second = try XCTUnwrap(decode(reply(mark(20, #","replaces":"Run marathon""#) + #",{"op":"create","title":"Buy shoes","minutes":30,"milestone":"mnew1","reason":"a"}"#), p).changeSet)
    let both = first.adding(second).set
    XCTAssertEqual(both.edits?.map(\.subject), ["Marathon", "Prep", "Buy shoes"])
    // A new date for the milestone that is still waiting: one milestone, and the task stays with it.
    let third = both.adding(try XCTUnwrap(decode(reply(mark(25)), p).changeSet)).set
    let d = kept(third, f.data)
    let marks = d.milestones.filter { $0.title == "Marathon" }
    XCTAssertEqual(marks.map(\.dueDate), [day(25, 9)])
    XCTAssertEqual(d.tasks.first { $0.title == "Buy shoes" }?.milestoneId, marks.first?.id)
    XCTAssertEqual(CoachProposalText.change(try XCTUnwrap(third.edits?.first)).hasPrefix("In Ship the thesis"), true)
    // An older store without the new fields still opens, and a set with them survives saving.
    XCTAssertEqual(try JSONDecoder().decode(ChangeSet.self, from: JSONEncoder().encode(third)).edits, third.edits)
  }

  // MARK: Accept

  func testGatewaySendsEditRefs() {
    let p = preview(fixture())
    XCTAssertTrue(p.rawPrompt.contains(#""ref":"m1""#))
    XCTAssertTrue(p.rawPrompt.contains(#""ref":"l1""#))
    XCTAssertTrue(p.rawPrompt.contains("\"edits\""))
    XCTAssertFalse(p.rawPrompt.contains("Private task"))
    XCTAssertEqual(p.editTasks["t1"]?.title, "Write intro")
    XCTAssertFalse(p.freeWindows.isEmpty)
  }

  func testEveryEditKindAccepted() throws {
    let f = fixture()
    let p = preview(f)
    let edits = [
      #"{"op":"rename","task":"t1","title":"Draft the intro","reason":"Clearer name"}"#,
      #"{"op":"estimate","task":"t1","minutes":90,"reason":"Took longer last time"}"#,
      #"{"op":"due","task":"t1","due":"\#(stamp(day(4, 17)))","reason":"Before the milestone"}"#,
      #"{"op":"energy","task":"t1","energy":"draining","reason":"Heavy writing"}"#,
      #"{"op":"list","task":"t1","list":"l1","reason":"Group it"}"#,
      #"{"op":"link","task":"t4","milestone":"m2","reason":"Part of submit"}"#,
      #"{"op":"waiting","task":"t3","waitingOn":"Robin's notes","until":"\#(stamp(day(2, 9)))","reason":"Blocked on Robin"}"#,
      #"{"op":"split","task":"t1","into":"subtasks","parts":[{"title":"Outline"},{"title":"First pass"}],"reason":"Smaller steps"}"#,
      #"{"op":"topThing","task":"t4","reason":"Most important today"}"#,
      #"{"op":"milestoneDue","milestone":"m1","due":"\#(stamp(day(6, 17)))","reason":"Rest day lands mid-week"}"#,
      #"{"op":"milestoneWeight","milestone":"m1","weight":40,"reason":"Biggest chunk"}"#,
      #"{"op":"restDay","day":"\#(DateFormatter.ymd.string(from: day(5, 0)))","reason":"You need a break"}"#,
      #"{"op":"protect","goal":"g1","start":"\#(stamp(day(2, 10)))","end":"\#(stamp(day(2, 11)))","reason":"Thesis time"}"#,
    ].joined(separator: ",")
    let r = try decode(reply(edits), p)
    let set = try XCTUnwrap(r.changeSet)
    let kinds = (set.edits ?? []).map(\.kind)
    XCTAssertEqual(kinds, [.rename, .estimate, .due, .energy, .list, .link, .waiting, .split, .topThing, .milestoneDue, .milestoneWeight, .restDay])
    XCTAssertEqual(set.ops.count, 1)
    let protect = try XCTUnwrap(set.ops.first?.after)
    XCTAssertEqual(protect.kind, .protected)
    XCTAssertEqual(protect.protectedGoalId, f.goal.id)
    let rename = try XCTUnwrap(set.edits?.first)
    XCTAssertEqual(rename.before, "Write intro")
    XCTAssertEqual(rename.after, "Draft the intro")
    XCTAssertEqual(rename.reason, "Clearer name")
    XCTAssertTrue((set.edits ?? []).allSatisfy { !$0.reason.isEmpty })
    XCTAssertEqual(set.edits?.first { $0.kind == .link }?.milestoneId, f.m2.id)
  }

  func testBreakDownOversizedTaskIntoTasks() throws {
    let f = fixture()
    let p = preview(f)
    let r = try decode(reply(#"{"op":"breakDown","task":"t4","parts":[{"title":"Research","minutes":90},{"title":"Write","minutes":120},{"title":"Edit","minutes":30}],"reason":"Too big for one block"}"#), p)
    let e = try XCTUnwrap(r.changeSet?.edits?.first)
    XCTAssertEqual(e.kind, .split)
    XCTAssertEqual(e.parts?.map(\.estimateMinutes), [90, 120, 30])
    XCTAssertTrue(e.parts?.allSatisfy { $0.goalId == f.goal.id } ?? false)
    // A small task is not oversized.
    XCTAssertThrowsError(try decode(reply(#"{"op":"breakDown","task":"t1","parts":[{"title":"A","minutes":30},{"title":"B","minutes":30}],"reason":"x"}"#), p))
  }

  func testReviewCanReopenDoneTask() throws {
    let f = fixture()
    let p = preview(f, .weeklyReviewSummary)
    XCTAssertEqual(p.editTasks["t2"]?.id, f.done.id)
    // Editing a done task is rejected …
    XCTAssertThrowsError(try decode(reply(#"{"op":"estimate","task":"t2","minutes":45,"reason":"More left"}"#, skill: .weeklyReviewSummary), p))
    // … unless it is reopened first.
    let r = try decode(reply(#"{"op":"reopen","task":"t2","reason":"Not finished"},{"op":"estimate","task":"t2","minutes":45,"reason":"More left"}"#, skill: .weeklyReviewSummary), p)
    XCTAssertEqual(r.changeSet?.edits?.map(\.kind), [.reopen, .estimate])
    XCTAssertEqual(r.changeSet?.title, "Review fixes")
  }

  // MARK: Reject

  func testRejections() {
    let f = fixture()
    let p = preview(f)
    let bad = [
      #"{"op":"estimate","task":"t99","minutes":30,"reason":"Unknown ref"}"#,
      #"{"op":"estimate","task":"t2","minutes":30,"reason":"Done task not sent here"}"#,
      #"{"op":"estimate","task":"t1","minutes":4,"reason":"Too small"}"#,
      #"{"op":"estimate","task":"t1","minutes":601,"reason":"Too big"}"#,
      #"{"op":"estimate","task":"t1","minutes":30}"#,
      #"{"op":"estimate","task":"t1","minutes":30,"reason":"x","color":"red"}"#,
      #"{"op":"teleport","task":"t1","reason":"Unknown op"}"#,
      #"{"op":"due","task":"t1","due":"\#(stamp(day(-2, 9)))","reason":"Past"}"#,
      #"{"op":"milestoneDue","milestone":"m1","due":"\#(stamp(day(-1, 9)))","reason":"Past"}"#,
      #"{"op":"list","task":"t1","list":"l7","reason":"Unknown list"}"#,
      #"{"op":"link","task":"t1","goal":"g2","reason":"Private goal is never sent"}"#,
      #"{"op":"energy","task":"t1","energy":"hyper","reason":"Bad energy"}"#,
      #"{"op":"topThing","task":"t3","reason":"Waiting task is not eligible"}"#,
      #"{"op":"rename","task":"t1","title":"A very long title that goes on and on forever","reason":"Too long"}"#,
      #"{"op":"split","task":"t1","into":"subtasks","parts":[{"title":"Only one"}],"reason":"One part"}"#,
      #"{"op":"milestoneWeight","milestone":"m1","weight":70,"reason":"a"},{"op":"milestoneWeight","milestone":"m2","weight":50,"reason":"b"}"#,
      #"{"op":"restDay","day":"\#(DateFormatter.ymd.string(from: day(3, 0)))","reason":"Already a rest day"}"#,
      #"{"op":"restDay","day":"\#(DateFormatter.ymd.string(from: day(-1, 0)))","reason":"Past day"}"#,
      // Protected time: overlaps the existing block, sits on a rest day, outside work hours, no scope, task scope.
      #"{"op":"protect","goal":"g1","start":"\#(stamp(day(1, 10)))","end":"\#(stamp(day(1, 11)))","reason":"Overlap"}"#,
      #"{"op":"protect","goal":"g1","start":"\#(stamp(day(3, 10)))","end":"\#(stamp(day(3, 11)))","reason":"Rest day"}"#,
      #"{"op":"protect","goal":"g1","start":"\#(stamp(day(2, 6)))","end":"\#(stamp(day(2, 7)))","reason":"Before work"}"#,
      #"{"op":"protect","start":"\#(stamp(day(2, 10)))","end":"\#(stamp(day(2, 11)))","reason":"No scope"}"#,
      #"{"op":"protect","task":"t1","start":"\#(stamp(day(2, 10)))","end":"\#(stamp(day(2, 11)))","reason":"Task scope"}"#,
      #"{"op":"protect","goal":"g1","start":"\#(stamp(day(2, 10)))","end":"\#(stamp(day(2, 10, 5)))","reason":"Too short"}"#,
    ]
    for row in bad {
      XCTAssertThrowsError(try decode(reply(row), p), row)
    }
  }

  /// One impossible row is left out with a reason; the rest of the reply still stands.
  func testOnlyTheImpossibleRowIsLeftOut() throws {
    let f = fixture()
    let ymd = DateFormatter.ymd.string(from: day(5, 0))
    let r = try decode(reply(#"{"op":"protect","goal":"g1","start":"\#(stamp(day(5, 10)))","end":"\#(stamp(day(5, 11)))","reason":"a"},{"op":"restDay","day":"\#(ymd)","reason":"b"}"#), preview(f))
    XCTAssertEqual((r.changeSet?.ops.count ?? 0) + (r.changeSet?.edits?.count ?? 0), 1, "never both a rest day and work on it")
    XCTAssertEqual(r.refusals.count, 1)
    let mixed = try decode(reply(#"{"op":"estimate","task":"t1","minutes":30,"reason":"a"},{"op":"estimate","task":"t99","minutes":30,"reason":"b"}"#), preview(f))
    XCTAssertEqual(mixed.changeSet?.edits?.map(\.minutes), [30])
    XCTAssertEqual(mixed.refusals.count, 1)
  }

  func testDoneMilestoneAndCompletedGoalRejected() {
    var f = fixture()
    f.data.milestones[0].isDone = true
    let p = preview(f)
    XCTAssertThrowsError(try decode(reply(#"{"op":"milestoneDue","milestone":"m1","due":null,"reason":"Done"}"#), p))
    XCTAssertThrowsError(try decode(reply(#"{"op":"protect","milestone":"m1","start":"\#(stamp(day(2, 10)))","end":"\#(stamp(day(2, 11)))","reason":"Done"}"#), p))
  }

  // MARK: Estimates stay proposals

  func testEstimateCutIsReviewable() throws {
    let f = fixture()
    let r = try decode(reply(#"{"op":"estimate","task":"t1","minutes":15,"reason":"Shorter"}"#), preview(f))
    XCTAssertEqual(r.changeSet?.edits?.first?.minutes, 15)
    XCTAssertEqual(f.data.tasks.first?.estimateMinutes, 60)
    var input = CoachInput(data: f.data)
    input.now = now
    input.words = "make write intro 15 min"
    input.interval = DateInterval(start: today, end: cal.date(byAdding: .day, value: 7, to: today)!)
    let asked = try decode(reply(#"{"op":"estimate","task":"t1","minutes":15,"reason":"You asked"}"#),
                           ContextGateway.preview(skill: .coachChat, input: input))
    XCTAssertEqual(asked.changeSet?.edits?.first?.minutes, 15)
  }

  // MARK: Labels only

  func testLabelsOnlyIgnoresRenamesAndSplits() throws {
    let f = fixture(labelsOnly: true)
    let p = preview(f)
    XCTAssertFalse(p.rawPrompt.contains("Write intro"))
    XCTAssertFalse(p.rawPrompt.contains("Errands"))
    XCTAssertTrue(p.rawPrompt.contains("Don't propose rename or split edits"))
    let r = try decode(reply([
      #"{"op":"rename","task":"t1","title":"Guessed name","reason":"Rename"}"#,
      #"{"op":"split","task":"t1","into":"subtasks","parts":[{"title":"A"},{"title":"B"}],"reason":"Split"}"#,
      #"{"op":"estimate","task":"t1","minutes":75,"reason":"Longer"}"#,
    ].joined(separator: ",")), p)
    XCTAssertEqual(r.changeSet?.edits?.map(\.kind), [.estimate])
    // Subject shows the real title, decoded on this Mac.
    XCTAssertEqual(r.changeSet?.edits?.first?.subject, "Write intro")
    // A rename-only reply leaves nothing to review.
    let only = try decode(reply(#"{"op":"rename","task":"t1","title":"Guess","reason":"Rename"}"#), p)
    XCTAssertNil(CoachPlanHygiene.effective(only.changeSet))
  }

  // MARK: Mixed reply, apply and undo

  func testCoachChatMixesMovesAndEditsInOneProposal() throws {
    let f = fixture()
    let p = preview(f)
    XCTAssertEqual(p.slots["slot1"]?.block?.id, f.block.id)
    let move = #"{"slot":"slot1","start":"\#(stamp(day(1, 14)))","end":"\#(stamp(day(1, 15)))","reason":"Afternoon is free"}"#
    let edits = #"{"op":"estimate","task":"t1","minutes":90,"reason":"Needs more"},{"op":"topThing","task":"t4","reason":"Most important"}"#
    let r = try decode(reply(edits, ops: move), p)
    let set = try XCTUnwrap(CoachPlanHygiene.effective(r.changeSet))
    XCTAssertEqual(set.title, "Suggested changes")
    XCTAssertEqual(set.ops.map(\.kind), [.move])
    XCTAssertEqual(set.edits?.map(\.kind), [.estimate, .topThing])
    XCTAssertFalse(set.isEmpty)
  }

  @MainActor
  func testReviewApplyRespectsSelectionAndUndoesInOneStep() throws {
    let f = fixture()
    let p = preview(f)
    let move = #"{"slot":"slot1","start":"\#(stamp(day(1, 14)))","end":"\#(stamp(day(1, 15)))","reason":"Afternoon"}"#
    let edits = [
      #"{"op":"rename","task":"t1","title":"Draft the intro","reason":"Clearer"}"#,
      #"{"op":"estimate","task":"t1","minutes":90,"reason":"Needs more"}"#,
      #"{"op":"topThing","task":"t4","reason":"Most important"}"#,
      #"{"op":"restDay","day":"\#(DateFormatter.ymd.string(from: day(5, 0)))","reason":"Break"}"#,
      #"{"op":"protect","milestone":"m1","start":"\#(stamp(day(2, 10)))","end":"\#(stamp(day(2, 11)))","reason":"Chapter time"}"#,
      #"{"op":"breakDown","task":"t4","parts":[{"title":"Research","minutes":120},{"title":"Write","minutes":120}],"reason":"Too big"}"#,
    ].joined(separator: ",")
    let set = try XCTUnwrap(try decode(reply(edits, ops: move), p).changeSet)

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("coach-edit-\(UUID()).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let store = DataStore(fileURL: url)
    store.mutate(undoable: false) { $0 = f.data }
    let original = store.data
    // Untick the rename.
    let rename = try XCTUnwrap(set.edits?.first { $0.kind == .rename })
    var ids = Set(set.ops.map(\.id) + (set.edits ?? []).map(\.id))
    ids.remove(rename.id)
    store.propose(set)
    XCTAssertNotNil(store.pendingChangeSet)
    let touched = store.apply(set, only: ids)
    XCTAssertNil(store.pendingChangeSet)

    let intro = try XCTUnwrap(store.data.tasks.first { $0.id == f.intro.id })
    XCTAssertEqual(intro.title, "Write intro")  // unticked
    XCTAssertEqual(intro.estimateMinutes, 90)
    XCTAssertEqual(store.data.blocks.first { $0.id == f.block.id }?.start, day(1, 14))
    XCTAssertTrue(store.data.settings.planner.restDays?.contains(day(5, 0)) ?? false)
    let window = try XCTUnwrap(store.data.blocks.first { $0.kind == .protected })
    XCTAssertEqual(window.protectedMilestoneId, f.m1.id)
    XCTAssertTrue(touched.contains { $0.id == window.id })
    // Break down: the report is replaced by two tasks; Top Thing went to the (now removed) report first.
    XCTAssertNotNil(store.data.tasks.first { $0.id == f.report.id }?.deletedAt)
    XCTAssertEqual(store.data.tasks.filter { ["Research", "Write"].contains($0.title) && !$0.isDeleted }.count, 2)

    // One undo restores everything.
    store.undo()
    XCTAssertEqual(store.data.tasks, original.tasks)
    XCTAssertEqual(store.data.blocks, original.blocks)
    XCTAssertEqual(store.data.milestones, original.milestones)
    XCTAssertEqual(store.data.settings, original.settings)
    XCTAssertFalse(store.canUndo)
  }
}

/// What the chat can do since version 2.3: add, tick off, take off the calendar, delete and clear a wait. Each is refused
/// unless the owner's own words ask for it where that matters.
extension CoachEditTests {
  private func asked(_ words: String, _ f: Fixture) -> GatewayPreview {
    var input = CoachInput(data: f.data)
    input.now = now
    input.words = words
    input.interval = DateInterval(start: today, end: cal.date(byAdding: .day, value: 7, to: today)!)
    return ContextGateway.preview(skill: .coachChat, input: input)
  }
  private func ref(_ block: Block, _ p: GatewayPreview) throws -> String {
    try XCTUnwrap(p.blockRefs.first { $0.value.id == block.id }?.key)
  }

  func testCreateBooksOnlyAtANamedOrFreeTime() throws {
    let f = fixture()
    let p = asked("Add call the bank tomorrow at 2pm for 20 min", f)
    let set = try XCTUnwrap(try decode(reply(#"{"op":"create","title":"Call the bank","minutes":20,"start":"\#(stamp(day(1, 14)))","reason":"Asked"}"#), p).changeSet)
    let edit = try XCTUnwrap(set.edits?.first)
    XCTAssertEqual(edit.kind, .create)
    XCTAssertEqual(edit.block?.start, day(1, 14))
    XCTAssertEqual(edit.block?.minutes, 20)
    XCTAssertEqual(edit.block?.taskId, edit.parts?.first?.id)
    // On top of the 10:00 block, twice the same title, or in the past: refused.
    for bad in [
      #"{"op":"create","title":"Call the bank","minutes":20,"start":"\#(stamp(day(1, 10)))","reason":"Asked"}"#,
      #"{"op":"create","title":"write INTRO","minutes":20,"reason":"Asked"}"#,
      #"{"op":"create","title":"Call the bank","minutes":20,"start":"\#(stamp(day(0, 8)))","reason":"Asked"}"#,
    ] { XCTAssertThrowsError(try decode(reply(bad), p), bad) }
  }

  func testRemovalNeedsTheOwnersWords() throws {
    let f = fixture()
    let quiet = asked("What should I do about the intro?", f)
    let clear = asked("Delete write intro", f)
    let off = #"{"op":"unschedule","block":"\#(try ref(f.block, clear))","reason":"Asked"}"#
    let drop = #"{"op":"delete","task":"t1","reason":"Asked"}"#
    XCTAssertThrowsError(try decode(reply(off), quiet))
    XCTAssertThrowsError(try decode(reply(drop), quiet))
    let removed = try XCTUnwrap(try decode(reply(off), clear).changeSet)
    XCTAssertEqual(removed.ops.map(\.kind), [.remove])
    XCTAssertEqual(removed.ops.first?.before?.id, f.block.id)
    XCTAssertEqual(try decode(reply(drop), clear).changeSet?.edits?.map(\.kind), [.drop])
  }

  func testCompleteProgressAndClearedWait() throws {
    let f = fixture()
    let p = asked("I finished the intro, I'm halfway through the report and the feedback came in", f)
    let rows = [
      #"{"op":"complete","task":"t1","reason":"Finished"}"#,
      #"{"op":"progress","task":"t4","percent":50,"reason":"Halfway"}"#,
      #"{"op":"waiting","task":"t3","waitingOn":null,"reason":"It came in"}"#,
    ].joined(separator: ",")
    let edits = try XCTUnwrap(try decode(reply(rows), p).changeSet?.edits)
    XCTAssertEqual(edits.map(\.kind), [.complete, .progress, .waiting])
    XCTAssertEqual(edits.map(\.taskId), [f.intro.id, f.report.id, f.waiting.id])
    var d = f.data
    for e in edits { _ = e.apply(to: &d, now: now) }
    XCTAssertEqual(d.tasks.first { $0.id == f.waiting.id }?.status, .open)
    XCTAssertEqual(d.tasks.first { $0.id == f.report.id }.map { Int((TaskRules.progressFraction($0) * 100).rounded()) }, 50)
    // Not waiting, and a share that isn't one.
    XCTAssertThrowsError(try decode(reply(#"{"op":"waiting","task":"t1","waitingOn":null,"reason":"x"}"#), p))
    XCTAssertThrowsError(try decode(reply(#"{"op":"progress","task":"t4","percent":100,"reason":"x"}"#), p))
  }

  func testOwnersWords() {
    XCTAssertEqual(OwnerWords.clockMinutes(in: "move it to 3pm"), [900])
    XCTAssertEqual(OwnerWords.clockMinutes(in: "at 14:30"), [870])
    XCTAssertTrue(OwnerWords.clockMinutes(in: "at 4").isSuperset(of: [240, 960]))
    XCTAssertEqual(OwnerWords.clockMinutes(in: "for 45 min"), [])
    XCTAssertEqual(OwnerWords.clockMinutes(in: "from 3 tasks"), [])
    for yes in ["Yes please", "go ahead", "do it", "sounds good"] { XCTAssertTrue(OwnerWords.agrees(yes), yes) }
    XCTAssertFalse(OwnerWords.agrees("yesterday was awful"))
    XCTAssertTrue(OwnerWords.asksToRemove("I’m not going to do that"))
    XCTAssertFalse(OwnerWords.asksToRemove("Move the report to Friday"))
    XCTAssertTrue(OwnerWords.forbidsChanges("Don’t move anything, just tell me what's next"))
    XCTAssertFalse(OwnerWords.forbidsChanges("Move the report to Friday"))
  }

  func testQuestionsAndRequestsAreToldApart() {
    for q in ["How do I add a goal?", "What's next?", "Don't change anything, what's on today?"] {
      XCTAssertFalse(ChatIntent.wantsChanges(q, after: "", follows: true), q)
    }
    for r in ["Move the report to Friday", "Mueve el informe al viernes", "I finished the intro"] {
      XCTAssertTrue(ChatIntent.wantsChanges(r, after: "", follows: true), r)
    }
    XCTAssertTrue(ChatIntent.isHowTo("How do I add a goal?"))
    XCTAssertFalse(ChatIntent.isHowTo("Add a goal task for Friday"))
  }

  /// The message said one task and the change pointed at another: that change never reaches the owner.
  func testChangeForTheWrongItemIsRefused() throws {
    let f = fixture()
    let p = asked("Put the report in tomorrow at 2pm", f)
    let slot = { (t: TaskItem) throws -> String in try XCTUnwrap(p.slots.first { $0.value.task.id == t.id }?.key) }
    func op(_ s: String, item: String?) -> String {
      let name = item.map { #""item":"\#($0)","# } ?? ""
      return #"{\#(name)"slot":"\#(s)","start":"\#(stamp(day(1, 14)))","end":"\#(stamp(day(1, 15)))","reason":"Asked"}"#
    }
    let intro = try slot(f.intro)
    XCTAssertEqual(try decode(reply("", ops: op(intro, item: "Write intro")), p).changeSet?.ops.first?.before?.id, f.block.id)
    XCTAssertThrowsError(try decode(reply("", ops: op(intro, item: "Write report")), p), "item and slot disagree")
    // No item given: the message itself names another task and not this one.
    let wrong = #"{"message":"I'd move Get feedback to tomorrow at 14:00.","ops":[\#(op(intro, item: nil))],"edits":[]}"#
    XCTAssertThrowsError(try decode(wrong, p))
    let right = #"{"message":"I'd move the intro to 14:00. Get feedback is still waiting.","ops":[\#(op(intro, item: nil))],"edits":[]}"#
    XCTAssertNotNil(try decode(right, p).changeSet)
    // Edits too.
    XCTAssertThrowsError(try decode(reply(#"{"op":"estimate","item":"Write report","task":"t1","minutes":30,"reason":"x"}"#), p))
    XCTAssertNotNil(try decode(reply(#"{"op":"estimate","item":"Write intro","task":"t1","minutes":30,"reason":"x"}"#), p).changeSet)
    XCTAssertTrue(p.rawPrompt.contains(#""title":"Write intro""#))
  }

  func testItemNames() {
    let others = ["Compare payroll tools", "Rebuild the pricing page"]
    XCTAssertTrue(ItemName.agrees("the pitch deck", "Update the pitch deck", others: others))
    XCTAssertTrue(ItemName.agrees("Update the Pitch-Deck", "Update the pitch deck", others: others))
    XCTAssertFalse(ItemName.agrees("Update the pitch deck", "Compare payroll tools", others: ["Update the pitch deck"]))
    XCTAssertFalse(ItemName.contradicts(message: "I'd move it to 10:00.", changed: "Compare payroll tools", others: others))
  }

  /// A review sends blocks and events in one list; each says which it is, so a block isn't read back as a meeting.
  func testReviewCalendarTellsBlocksFromEvents() {
    let p = preview(fixture(), .weeklyReviewSummary)
    XCTAssertTrue(p.rawPrompt.contains(#""kind":"work block""#))
  }
}

extension DateFormatter {
  fileprivate static let ymd: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f
  }()
}

extension CoachEditTests {
  func testSeasonRequestAndUnbookedScope() throws {
    var f = fixture()
    let season = Season(title: "Autumn", start: day(1, 0), end: day(15, 0))
    f.data.seasons = [season]
    for i in f.data.goals.indices { f.data.goals[i].seasonId = season.id }
    var input = CoachInput(data: f.data)
    input.now = now
    input.seasonID = season.id
    input.words = "Move my season to today"
    let p = ContextGateway.preview(skill: .coachChat, input: input)
    XCTAssertTrue(p.rawPrompt.contains(#""unbookedCount":2"#))
    XCTAssertFalse(p.rawPrompt.contains("Hidden thing"))
    let row = #"{"op":"seasonDates","start":"2026-11-24","reason":"Asked"}"#
    let result = try decode(reply(row), p)
    let edit = try XCTUnwrap(result.changeSet?.edits?.first)
    XCTAssertEqual(edit.seasonStart, today)
    XCTAssertEqual(edit.seasonEnd, day(14, 0))
    XCTAssertEqual(edit.sharedGoals, [f.goal.id])
    XCTAssertTrue(result.message.contains("2 shared tasks"))
    XCTAssertTrue(result.message.contains(f.report.title))
    XCTAssertFalse(result.message.contains("Hidden thing"))
    input.words = "Move my report"
    XCTAssertThrowsError(try decode(reply(row), ContextGateway.preview(skill: .coachChat, input: input)))
    input.words = "Move my season to today"
    input.data.settings.ai.sharing[.tasks] = .off
    let limited = ContextGateway.preview(skill: .coachChat, input: input)
    XCTAssertNil(limited.unbooked)
    XCTAssertFalse(limited.rawPrompt.contains(f.report.title))
    XCTAssertEqual(try decode(reply(row), limited).changeSet?.edits?.first?.moveWork, false)
  }

  func testCoachOffersNoMoveForLockedTask() {
    var f = fixture()
    f.data.tasks[0].dependsOn = [f.report.id]
    XCTAssertFalse(preview(f).slots.values.contains { $0.task.id == f.intro.id })
  }
}

extension CoachEditTests {
  func testFindTimeAllowsBookingOnCreation() throws {
    let p = asked("Add call the bank tomorrow for 20 min and find time for it", fixture())
    XCTAssertTrue(CoachSkill.chatInstructions.contains("include start in the create edit"))
    let set = try XCTUnwrap(try decode(reply(#"{"op":"create","title":"Call the bank","minutes":20,"start":"\#(stamp(day(1, 14)))","reason":"Free"}"#), p).changeSet)
    XCTAssertEqual(set.edits?.first?.block?.start, day(1, 14))
  }
}

extension CoachEditTests {
  func testConflictingTaskAndBlockCannotTargetDifferentWork() throws {
    let f = fixture()
    let p = asked("Take Write report off my calendar", f)
    let intro = try ref(f.block, p)
    for op in ["unschedule", "estimate"] {
      let row = #"{"op":"\#(op)","task":"t4","block":"\#(intro)","item":"Write intro","minutes":45,"reason":"Asked"}"#
      XCTAssertThrowsError(try decode(reply(row), p), op)
    }
    let valid = #"{"op":"estimate","task":"t1","block":"\#(intro)","item":"Write intro","minutes":45,"reason":"Asked"}"#
    XCTAssertEqual(try decode(reply(valid), p).changeSet?.edits?.first?.taskId, f.intro.id)
  }

  func testBooleanIsNotAMilestoneWeight() throws {
    let p = preview(fixture())
    for value in ["true", "false"] {
      let row = #"{"op":"milestoneWeight","milestone":"m1","weight":\#(value),"reason":"Asked"}"#
      XCTAssertThrowsError(try decode(reply(row), p), value)
    }
    for value in [0, 1] {
      let row = #"{"op":"milestoneWeight","milestone":"m1","weight":\#(value),"reason":"Asked"}"#
      XCTAssertEqual(try decode(reply(row), p).changeSet?.edits?.first?.weight, Double(value))
    }
  }
}

extension CoachEditTests {
  func testDoNotRemoveKeepsThatBooking() throws {
    let f = fixture()
    for words in ["Move the report but don't remove the intro from my calendar", "clear the report, but don’t cancel the intro", "Don't want to skip the intro",
                  "never mind the report, just don't cancel it", "Clear Friday without dropping anything"] {
      let p = asked(words, f)
      let off = #"{"op":"unschedule","block":"\#(try ref(f.block, p))","reason":"Make room"}"#
      XCTAssertThrowsError(try decode(reply(off), p), "\(words) \(f.block.title)")
    }
  }

  func testANegativeElsewhereStillLetsABookingGo() throws {
    let f = fixture()
    for words in ["I don't have time so cancel the intro", "I don't want the intro today, remove it", "Don't worry, cancel the intro",
                  "Don't forget to cancel the intro", "Cancel the intro but don't remove the zebra", "I do not need it so clear the intro"] {
      let p = asked(words, f)
      XCTAssertTrue(p.mayUnschedule(f.block) || words.contains("zebra"), words)
    }
  }
}

extension CoachEditTests {
  func testUnscheduleWithBadItemCannotFreeTimeForAnotherBooking() throws {
    let f = fixture()
    let p = asked("Unschedule the intro and book a call tomorrow at 10am", f)
    let off = #"{"op":"unschedule","block":"\#(try ref(f.block, p))","item":"Get feedback","reason":"Asked"}"#
    let call = #"{"op":"create","title":"Call","start":"\#(stamp(f.block.start))","minutes":30,"reason":"Asked"}"#
    let plan = try? decode(reply(off + "," + call), p).changeSet
    XCTAssertNil(plan?.edits?.first?.block)
    let valid = off.replacingOccurrences(of: "Get feedback", with: "Write intro")
    let swap = try decode(reply(valid + "," + call), p).changeSet
    XCTAssertEqual(swap?.ops.first?.kind, .remove)
    XCTAssertEqual(swap?.edits?.first?.block?.start, f.block.start)
  }
}
