import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBearAI

/// `planWork`: a bigger piece of work becomes 3 to 5 tasks in order, with times DoBear finds, as one proposal.
@MainActor final class WorkBreakdownTests: XCTestCase {
  private let cal = AppCalendar.current
  /// A Tuesday at 10:00, far enough ahead that Keep never meets the real clock; work hours are 09:00 to 18:00, Monday to Friday.
  private var now: Date { cal.date(from: DateComponents(year: 2040, month: 11, day: 27, hour: 10))! }
  private let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
  private var data = AppData()
  private var economics = Goal(title: "9 in economics"), running = Goal(title: "Run a 10k"), shop = Goal(title: "Open the shop")
  private var folder: URL!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-work-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.planner.workDays = [2, 3, 4, 5, 6]
    d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 18 * 60)
    d.settings.planner.avoidsMeals = false
    d.settings.planner.freezeHorizonMinutes = 0
    d.goals = [economics, running, shop]
    data = d
  }
  override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

  // MARK: Helpers

  private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    cal.date(bySettingHour: hour, minute: minute, second: 0, of: cal.date(byAdding: .day, value: day, to: cal.startOfDay(for: now))!)!
  }
  private func ymd(_ day: Int) -> String {
    let c = cal.dateComponents([.year, .month, .day], from: at(day, 12))
    return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
  }
  private func stamp(_ d: Date) -> String { ISO8601DateFormatter().string(from: d) }
  private nonisolated static let fiscal = [("Taxes and spending", 60), ("Deficits and debt", 60), ("Fiscal multipliers", 45), ("Past paper questions", 60)]

  private func preview(_ words: String = "break down understand fiscal policy and put it on my calendar",
                       events: [ExternalEvent] = [], waiting: [ChangeSet] = []) -> GatewayPreview {
    var input = CoachInput(data: data)
    input.words = words
    input.now = now
    input.events = events
    input.waiting = waiting
    return ContextGateway.preview(skill: .coachChat, input: input)
  }
  /// Everything saved, as text, so any difference shows.
  private func json(_ store: DataStore) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(store.data), as: UTF8.self)
  }
  private func parts(_ list: [(String, Int)]) -> String {
    "[" + list.map { #"{"title":"\#($0.0)","minutes":\#($0.1),"note":"Notes on \#($0.0.lowercased())"}"# }.joined(separator: ",") + "]"
  }
  private func reply(_ list: [(String, Int)] = fiscal, title: String = "Understand fiscal policy", _ extra: String = #""goal":"g1","tag":"Fiscal Policy""#,
                     message: String = "I'd learn it in four parts, with past papers last.") -> String {
    #"{"message":"\#(message)","ops":[],"edits":[{"op":"planWork","title":"\#(title)",\#(extra),"parts":\#(parts(list)),"reason":"Smaller steps"}]}"#
  }
  private func decode(_ text: String, _ p: GatewayPreview) throws -> SkillResult { try SkillValidator.decode(text, preview: p, log: log) }
  private func edits(_ r: SkillResult) -> [EditOp] { r.changeSet?.edits ?? [] }
  private func busy(_ from: Date, _ to: Date) -> ExternalEvent {
    ExternalEvent(id: UUID().uuidString, calendarId: "c", calendarTitle: "Home", title: "Busy", start: from, end: to, isAllDay: false, isPrivate: false)
  }
  /// In order, never overlapping each other or `taken`, never in the past.
  private func check(_ edits: [EditOp], clearOf taken: [DateInterval] = [], file: StaticString = #filePath, line: UInt = #line) {
    let blocks = edits.compactMap(\.block)
    XCTAssertEqual(edits.prefix(blocks.count).compactMap(\.block), blocks, "nothing is booked after a part without a time", file: file, line: line)
    for (a, b) in zip(blocks, blocks.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start, "in order", file: file, line: line) }
    for (e, b) in zip(edits, blocks) {
      XCTAssertGreaterThanOrEqual(b.start, now, file: file, line: line)
      XCTAssertEqual(b.minutes, e.parts?.first?.estimateMinutes, "whole length", file: file, line: line)
      XCTAssertEqual(b.taskId, e.parts?.first?.id, file: file, line: line)
      XCTAssertFalse(taken.contains { $0.start < b.end && $0.end > b.start }, "overlaps at \(b.start)", file: file, line: line)
    }
  }
  private func perDay(_ edits: [EditOp]) -> Int {
    Dictionary(grouping: edits.compactMap(\.block)) { cal.startOfDay(for: $0.start) }.values.map(\.count).max() ?? 0
  }

  // MARK: The proposal

  func testStudyBecomesTasksInOrderWithTimes() throws {
    let r = try decode(reply(), preview())
    let e = edits(r)
    XCTAssertEqual(r.changeSet?.title, "Understand fiscal policy")
    XCTAssertEqual(e.map(\.kind), [.create, .create, .create, .create])
    XCTAssertEqual(e.map(\.subject), Self.fiscal.map(\.0), "practice stays last")
    let tasks = e.compactMap(\.parts?.first)
    XCTAssertTrue(tasks.allSatisfy { $0.goalId == economics.id && $0.tags == ["fiscal-policy"] && !$0.notes.isEmpty })
    XCTAssertEqual(e.compactMap(\.block).count, 4)
    check(e)
    XCTAssertEqual(perDay(e), 1, "spread over days when there is no hurry")
    XCTAssertEqual(CoachProposalText.partsLine(e), "4 parts, 3 h 45 min, #fiscal-policy")
    XCTAssertEqual(CoachProposalText.defaultSelection(try XCTUnwrap(r.changeSet)).count, 4)
    XCTAssertTrue(r.refusals.isEmpty)
    XCTAssertFalse(r.message.contains("No free time"))
  }

  func testFitnessAndBusiness() throws {
    let run = try decode(reply([("Easy 3k run", 30), ("Hill repeats", 40), ("Steady 6k run", 45), ("Timed 5k", 40)],
      title: "Get ready for the 10k", #""goal":"g2","tag":"10K","due":"\#(ymd(9))""#), preview("help me get ready for the 10k and put it on my calendar"))
    XCTAssertTrue(edits(run).compactMap(\.parts?.first).allSatisfy { $0.goalId == running.id && $0.tags == ["10k"] && $0.dueDate == at(9, 0) })
    XCTAssertEqual(edits(run).compactMap(\.block).count, 4)
    check(edits(run))
    let sell = try decode(reply([("List five suppliers", 45), ("Compare prices", 60), ("Order samples", 30)],
      title: "Find a supplier", #""goal":"g3","tag":null"#), preview("break finding a supplier into steps"))
    XCTAssertEqual(edits(sell).count, 3)
    XCTAssertTrue(edits(sell).compactMap(\.parts?.first).allSatisfy { $0.goalId == shop.id && $0.tags.isEmpty })
    check(edits(sell))
  }

  func testBadRepliesAreRefused() throws {
    let p = preview()
    func refused(_ text: String, _ why: String, line: UInt = #line) {
      XCTAssertThrowsError(try decode(text, p), why, line: line) { error in
        guard case CoachError.refused(let reasons) = error else { return XCTFail("\(error)", line: line) }
        XCTAssertTrue(reasons.joined().contains(why), reasons.joined(), line: line)
      }
    }
    refused(reply(Array(Self.fiscal.prefix(2))), "3 to 5 parts")
    refused(reply(Self.fiscal + [("Read notes", 30), ("Read more", 30)]), "3 to 5 parts")
    refused(reply([("Taxes", 10), ("Debt", 30), ("Practice", 30)]), "15 to 240")
    refused(reply([("Taxes", 60), ("Debt", 300), ("Practice", 30)]), "15 to 240")
    refused(reply([("Taxes", 60), ("taxes", 60), ("Practice", 30)]), "no repeats")
    refused(reply([("Part 1", 60), ("Debt", 60), ("Practice", 30)]), "own content")
    refused(reply([("Understand fiscal policy", 60), ("Debt", 60), ("Practice", 30)]), "own content")
    refused(reply([("", 60), ("Debt", 60), ("Practice", 30)]), "title")
    refused(reply([("One two three four five six seven eight nine", 60), ("Debt", 60), ("Practice", 30)]), "at most 8 words")
    refused(reply(#""goal":"g9""#), "missing, unknown")
    refused(reply(#""task":"t9""#), "missing, unknown")
    refused(reply(#""goal":"g1","due":"2020-01-01""#), "past")
    refused(reply(#""goal":"g1","end":"2020-01-01""#), "past")
    refused(reply(#""goal":"g1","blockID":"b1""#), "missing, unknown")
  }
  private func reply(_ extra: String) -> String { reply(Self.fiscal, extra) }

  func testAPlainTaskStaysOneTask() throws {
    let p = preview("Add a task: understand fiscal policy")
    XCTAssertThrowsError(try decode(reply(), p))
    let r = try decode(#"{"message":"I'd add it. I can break it down too.","ops":[],"edits":[{"op":"create","title":"Understand fiscal policy","goal":"g1","minutes":60,"reason":"New task"}]}"#, p)
    XCTAssertEqual(edits(r).count, 1)
    XCTAssertNil(edits(r)[0].group)
    XCTAssertTrue(OwnerWords.asksForOneTask("please add a new task to understand fiscal policy"))
    for words in ["Add a task to learn fiscal policy and break it down", "break down my task", "help me learn fiscal policy", "create smaller tasks for the essay"] {
      XCTAssertFalse(OwnerWords.asksForOneTask(words), words)
    }
  }

  func testPrivateGoalAndTagsStayPrivate() throws {
    data.goals[0].isPrivate = true
    data.settings.ai.privateTags = ["Fiscal-policy"]
    var hidden = TaskItem(title: "Understand fiscal policy", goalId: economics.id, estimateMinutes: 180)
    hidden.tags = ["fiscal"]
    data.tasks = [hidden]
    let p = preview()
    XCTAssertFalse(p.rawPrompt.contains("9 in economics"))
    XCTAssertNil(p.editTasks["t1"])
    // g1 is now the running goal; the private one has no ref to use.
    XCTAssertNil(p.goalIDs.first { $0.value == economics.id })
    let r = try decode(reply(), p)
    XCTAssertTrue(edits(r).compactMap(\.parts?.first).allSatisfy { $0.tags.isEmpty && $0.goalId == running.id }, "a private tag isn't added")
    XCTAssertFalse(p.rawPrompt.contains("waiting changes"))
  }

  func testLabelsOnlyIgnoresIt() throws {
    data.settings.ai.labelsOnly = true
    XCTAssertNil(try decode(reply(), preview()).changeSet)
  }

  // MARK: Times

  func testBusyCalendarAndTightDueDate() throws {
    // Only 16:00 to 18:00 is free until Thursday, and it is due at the end of Thursday.
    let events = (0...2).map { busy(at($0, 9), at($0, 16)) }
    let r = try decode(reply(Self.fiscal, #""goal":"g1","due":"\#(ymd(2))""#), preview(events: events))
    check(edits(r), clearOf: events.map { DateInterval(start: $0.start, end: $0.end) })
    XCTAssertEqual(edits(r).compactMap(\.block).count, 4, r.message)
    XCTAssertTrue(edits(r).compactMap(\.block).allSatisfy { $0.end <= at(3, 0) })
    XCTAssertEqual(perDay(edits(r)), 2)
  }

  func testMoreThanTwoADayOnlyForADeadline() throws {
    let today = try decode(reply(Self.fiscal, #""goal":"g1","due":"\#(ymd(0))""#), preview())
    XCTAssertEqual(edits(today).compactMap(\.block).count, 4, today.message)
    XCTAssertEqual(perDay(edits(today)), 4)
    check(edits(today))
    // Without a due date two a day is the most, and what is left goes on the list.
    let events = (1...14).map { busy(at($0, 0), at($0, 23, 59)) }
    let open = try decode(reply(), preview(events: events))
    XCTAssertEqual(edits(open).compactMap(\.block).count, 2)
    XCTAssertTrue(open.message.contains("No free time in the next two weeks for Fiscal multipliers and Past paper questions."), open.message)
  }

  func testNoFreeTimeKeepsTheTasks() throws {
    let r = try decode(reply(Self.fiscal, #""goal":"g1","due":"\#(ymd(1))""#), preview(events: [busy(at(0, 0), at(3, 0))]))
    XCTAssertEqual(edits(r).count, 4)
    XCTAssertTrue(edits(r).allSatisfy { $0.block == nil && $0.after.contains("no time yet") })
    XCTAssertTrue(r.message.contains("No free time before"), r.message)
    XCTAssertNotNil(r.changeSet)
  }

  func testKeepsClearOfWaitingChangesAndReplacesItsOwn() throws {
    let first = try XCTUnwrap(try decode(reply(), preview()).changeSet)
    // Something else is waiting for the times this plan would take.
    let wanted = (first.edits ?? []).compactMap(\.block)
    let other = ChangeSet(source: .ai, title: "Other", ops: wanted.map {
      ChangeOp(kind: .add, before: nil, after: Block(title: "Other", start: $0.start, end: $0.end), reason: "x") })
    let r = try decode(reply(), preview(waiting: [other]))
    XCTAssertEqual(edits(r).compactMap(\.block).count, 4)
    check(edits(r), clearOf: wanted.map { DateInterval(start: $0.start, end: $0.end) })
    // Asking again for the same work replaces the waiting proposal, times included.
    let again = try XCTUnwrap(try decode(reply(Array(Self.fiscal.prefix(3))), preview(waiting: [first])).changeSet)
    XCTAssertEqual(again.edits?.first?.block?.start, first.edits?.first?.block?.start)
    XCTAssertEqual(first.adding(again).set.edits?.count, 3)
    // Other new work joins it.
    let more = try XCTUnwrap(try decode(reply([("List suppliers", 45), ("Compare prices", 60), ("Order samples", 30)], title: "Find a supplier", #""goal":"g3""#),
      preview(waiting: [first])).changeSet)
    let both = first.adding(more).set
    XCTAssertEqual(both.edits?.count, 7)
    let all = (both.edits ?? []).compactMap(\.block).sorted { $0.start < $1.start }
    for (a, b) in zip(all, all.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
  }

  func testFollowsANamedDayOrTime() throws {
    // Saturday is not a work day; the owner asked for it.
    let morning = try decode(reply([("Taxes", 60), ("Debt", 60), ("Practice", 45)], #""goal":"g1","start":"\#(stamp(at(4, 8)))","end":"\#(stamp(at(4, 12)))""#),
      preview("break down fiscal policy for Saturday morning"))
    let blocks = edits(morning).compactMap(\.block)
    XCTAssertEqual(blocks.count, 3, morning.message)
    XCTAssertTrue(blocks.allSatisfy { $0.start >= at(4, 8) && $0.end <= at(4, 12) })
    check(edits(morning))
    let clock = try decode(reply(Self.fiscal, #""goal":"g1","start":"\#(stamp(at(1, 19)))""#), preview("break down fiscal policy, starting tomorrow at 7pm"))
    XCTAssertEqual(edits(clock).first?.block?.start, at(1, 19))
    XCTAssertTrue(edits(clock).dropFirst().compactMap(\.block).allSatisfy { cal.component(.hour, from: $0.start) < 18 }, "the rest keep to work hours")
    check(edits(clock))
    let taken = try decode(reply(Self.fiscal, #""goal":"g1","start":"\#(stamp(at(1, 14)))""#),
      preview("break down fiscal policy, starting tomorrow at 2pm", events: [busy(at(1, 14), at(1, 15))]))
    XCTAssertTrue(taken.message.contains("is taken"), taken.message)
    check(edits(taken), clearOf: [DateInterval(start: at(1, 14), end: at(1, 15))])
    XCTAssertEqual(OwnerWords.partOfDay(in: "Good morning, break down the essay"), nil)
  }

  func testHoursThatHoldEveryDaySpreadOverTheDays() throws {
    // "Only after 6" was read as one evening, so every part landed on it.
    let words = "econ test is monday 9am. get me ready for fiscal policy before that, i can only study after 6pm and end with a practice test"
    for extra in [#""start":"\#(stamp(at(0, 18)))","end":"\#(stamp(at(0, 23)))","due":"\#(ymd(6))""#, #""end":"\#(stamp(at(6, 9)))""#, #""due":"\#(ymd(5))""#] {
      let r = try decode(reply(Self.fiscal, #""goal":"g1","# + extra), preview(words))
      let blocks = edits(r).compactMap(\.block)
      XCTAssertEqual(blocks.count, 4, r.message)
      XCTAssertTrue(blocks.allSatisfy { cal.component(.hour, from: $0.start) >= 18 && $0.end <= at(6, 9) }, "\(extra) \(blocks.map(\.start))")
      XCTAssertGreaterThanOrEqual(Set(blocks.map { cal.startOfDay(for: $0.start) }).count, 3, extra)
      check(edits(r))
    }
    // One evening they did name stays one evening.
    let one = try decode(reply(Self.fiscal, #""goal":"g1","start":"\#(stamp(at(1, 18)))","end":"\#(stamp(at(1, 23)))""#),
      preview("break down fiscal policy, tomorrow i'm only free after 6pm"))
    XCTAssertTrue(edits(one).compactMap(\.block).allSatisfy { $0.start >= at(1, 18) && $0.end <= at(1, 23) })
    XCTAssertEqual(edits(one).compactMap(\.block).count, 4)
  }

  func testDailyHoursInWords() {
    let hours = OwnerWords.dailyHours(in:)
    XCTAssertEqual(hours("i can only study after 6pm"), 1080..<1380)
    XCTAssertEqual(hours("I'm only free after 6"), 1080..<1380)
    XCTAssertEqual(hours("I'm free before 9"), 420..<540)
    XCTAssertEqual(hours("I can't work before 10am"), 600..<1380)
    XCTAssertEqual(hours("I can't study after 9"), 540..<1260)
    for other in ["tomorrow I'm only free after 6pm", "move gym after 6pm", "test is monday 9am, ready before that", "I'm free from 2 to 5", "break it down"] {
      XCTAssertNil(hours(other), other)
    }
  }

  func testMessageNeverQuotesOtherTimes() throws {
    let r = try decode(reply(message: "Taxes at 03:15, then the rest."), preview())
    XCTAssertFalse(r.message.contains("03:15"))
    XCTAssertTrue(r.message.contains("Taxes and spending"))
  }

  // MARK: An existing task

  private func existing() -> TaskItem {
    let mark = Milestone(goalId: economics.id, title: "Macro", order: 0)
    data.milestones = [mark]
    let list = TaskList(name: "School")
    data.taskLists = [list]
    let reading = TaskItem(title: "Borrow the textbook", estimateMinutes: 15, completedAt: now.addingTimeInterval(-3600))
    var t = TaskItem(title: "Understand fiscal policy", goalId: economics.id, milestoneId: mark.id, notes: "Chapter 12", estimateMinutes: 240,
      dueDate: at(9, 0), tags: ["macro"])
    t.listId = list.id
    t.dependsOn = [reading.id]
    var essay = TaskItem(title: "Write the policy essay", goalId: economics.id)
    essay.dependsOn = [t.id]
    data.tasks = [reading, t, essay]
    data.blocks = [Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(1, 9), end: at(1, 13))]
    return t
  }

  func testPartsReplaceATaskAndCarryItsDetails() throws {
    let old = existing()
    let store = DataStore(fileURL: folder.appendingPathComponent("a.json"), buildTag: nil)
    store.mutate(undoable: false) { $0 = self.data }
    let before = try json(store)
    let set = try XCTUnwrap(try decode(reply(#""task":"t2","tag":"fiscal""#), preview("break down understand fiscal policy")).changeSet)
    XCTAssertTrue(CoachProposalText.partsLine(set.edits ?? []).contains("Replaces the task"))
    store.propose(set)
    XCTAssertEqual(try json(store), before, "nothing changes before Keep")
    store.apply(set)
    let open = store.tasks.filter { !$0.isDone }
    let parts = Self.fiscal.compactMap { p in open.first { $0.title == p.0 } }
    XCTAssertEqual(parts.count, 4)
    XCTAssertNil(open.first { $0.id == old.id })
    for t in parts {
      XCTAssertEqual([t.goalId, t.milestoneId, t.listId], [old.goalId, old.milestoneId, old.listId])
      XCTAssertEqual(t.dueDate, old.dueDate)
      XCTAssertEqual(t.tags, ["macro", "fiscal"])
    }
    XCTAssertTrue(parts[0].notes.hasSuffix("Chapter 12"))
    XCTAssertEqual(parts[0].dependsOn, old.dependsOn)
    XCTAssertEqual(parts.dropFirst().map(\.dependsOn), parts.dropLast().map { [$0.id] })
    XCTAssertEqual(open.first { $0.title == "Write the policy essay" }?.dependsOn, [parts[3].id], "what waited for the task waits for the last part")
    // Its old time is gone, so its hours count once.
    let live = store.blocks.filter { !$0.isDeleted }
    XCTAssertFalse(live.contains { $0.taskId == old.id })
    XCTAssertEqual(live.count, 4)
    XCTAssertNil(store.undo())
    XCTAssertEqual(try json(store), before, "one undo returns exactly what was there")
  }

  func testTaskThatCannotBeSplitOrBooked() throws {
    _ = existing()
    data.tasks[1].keepWhole = true
    XCTAssertThrowsError(try decode(reply(#""task":"t2""#), preview()))
    data.tasks[1].keepWhole = nil
    data.tasks[0].completedAt = nil
    let locked = try decode(reply(#""task":"t2""#), preview())
    XCTAssertTrue(edits(locked).allSatisfy { $0.block == nil })
    XCTAssertTrue(locked.message.contains("Borrow the textbook comes first"), locked.message)
  }

  // MARK: Review

  func testUntickingPartsKeepsTheOrderLinked() throws {
    let old = existing()
    let set = try XCTUnwrap(try decode(reply(#""task":"t2""#), preview()).changeSet)
    let e = try XCTUnwrap(set.edits)
    func kept(_ picks: [Int]) -> DataStore {
      let store = DataStore(fileURL: folder.appendingPathComponent(UUID().uuidString), buildTag: nil)
      store.mutate(undoable: false) { $0 = self.data }
      store.apply(set, only: Set(picks.map { e[$0].id }))
      return store
    }
    func task(_ store: DataStore, _ i: Int) -> TaskItem? { store.tasks.first { $0.title == Self.fiscal[i].0 } }
    let middle = kept([0, 2, 3])
    XCTAssertNil(task(middle, 1))
    XCTAssertEqual(task(middle, 2)?.dependsOn, [try XCTUnwrap(task(middle, 0)).id])
    let ids = Set(middle.tasks.map(\.id))
    XCTAssertTrue(middle.tasks.allSatisfy { Set($0.dependsOn ?? []).isSubset(of: ids) }, "no broken link")
    let late = kept([1, 2])
    XCTAssertEqual(task(late, 1)?.dependsOn, old.dependsOn, "the first part kept takes the task's place")
    XCTAssertTrue(try XCTUnwrap(task(late, 1)).notes.contains("Chapter 12"))
    XCTAssertNil(late.tasks.first { $0.id == old.id })
    let none = kept([])
    XCTAssertNotNil(none.tasks.first { $0.id == old.id })
    XCTAssertEqual(none.blocks.filter { !$0.isDeleted }.count, 1)
  }

  // MARK: What Claude is told

  func testPromptWording() {
    let text = preview().rawPrompt
    for phrase in ["planWork", "3 to 5", "under the goal that clearly fits", "practice questions", "don't give days or times", "season.notDoing",
      #""Add a task: …" is one create"#] { XCTAssertTrue(text.contains(phrase), phrase) }
    XCTAssertTrue(CoachSkill.appHelp.contains("Break down with Coach"))
    data.settings.ai.provider = .lmStudio
    XCTAssertTrue(preview().rawPrompt.contains("planWork"))
    XCTAssertFalse(preview("move the essay to Friday").rawPrompt.contains("planWork"), "local models get it only when it is about this")
  }
}
