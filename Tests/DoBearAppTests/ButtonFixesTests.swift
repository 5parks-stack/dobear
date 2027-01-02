import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Buttons that did something other than they said, found by pressing every one of them.
@MainActor final class ButtonFixesTests: XCTestCase {
  private let cal = AppCalendar.current
  private var monday: Date { cal.dateInterval(of: .weekOfYear, for: cal.date(from: DateComponents(year: 2040, month: 5, day: 16))!)!.start }
  private func at(_ day: Int, _ hour: Double) -> Date { cal.date(byAdding: .minute, value: Int(hour * 60), to: cal.date(byAdding: .day, value: day, to: monday)!)! }
  private func env() -> AppEnvironment {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-buttons-" + UUID().uuidString)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
  }
  override func tearDown() async throws { AppClock.override = nil; CalendarSelection.shared.clear() }

  func testRescheduleCountsFromToday() {
    let now = at(2, 10.02)
    let missed = Block(title: "Missed", start: at(-1, 14), end: at(-1, 15)), later = Block(title: "Later", start: at(16, 9), end: at(16, 10))
    let today = Block(title: "Today", start: at(2, 15), end: at(2, 16))
    func to(_ b: Block, _ l: BlockActions.Later) -> Date { BlockActions.moved(b, l, now: now, calendar: cal) }
    XCTAssertEqual(to(missed, .tomorrow), at(3, 14)); XCTAssertEqual(to(later, .tomorrow), at(3, 9)); XCTAssertEqual(to(today, .tomorrow), at(3, 15))
    XCTAssertEqual(to(today, .nextWeek), at(9, 15)); XCTAssertEqual(to(later, .nextWeek), at(9, 9)); XCTAssertEqual(to(missed, .nextWeek), at(13, 14))
    XCTAssertEqual(to(today, .hour), at(2, 16)); XCTAssertGreaterThan(to(missed, .hour), now.addingTimeInterval(3599))
  }

  func testMoveToTomorrowGoesToTomorrow() {
    let e = env(); AppClock.override = at(0, 9)
    let a = Block(title: "A", start: at(2, 9), end: at(2, 10)), b = Block(title: "B", start: at(-3, 13), end: at(-3, 14))
    e.store.mutate { $0.blocks = [a, b] }
    CalendarSelection.shared.set(["b" + a.id.uuidString, "b" + b.id.uuidString])
    CalendarSelectionActions.moveToTomorrow(env: e)
    XCTAssertEqual(e.store.block(a.id)?.start, at(1, 9)); XCTAssertEqual(e.store.block(b.id)?.start, at(1, 13))
    e.store.undo()
    XCTAssertEqual(e.store.block(a.id)?.start, a.start); XCTAssertEqual(e.store.block(b.id)?.start, b.start)
  }

  func testCancelInTheGoalEditorPutsEverythingBack() {
    let season = Season(title: "S", start: at(-7, 0), end: at(70, 0)), goal = Goal(seasonId: season.id, title: "Exam", now: at(-7, 0))
    let mark = Milestone(goalId: goal.id, title: "One"), other = Goal(seasonId: season.id, title: "Other", now: at(-7, 0))
    var task = TaskItem(title: "T", goalId: goal.id); task.milestoneId = mark.id
    var old = AppData(); old.seasons = [season]; old.goals = [goal, other]; old.milestones = [mark]; old.tasks = [task]
    var now = old
    now.goals[0].title = "Renamed"; now.goals[1].title = "Changed elsewhere"; now.milestones[0].isDone = true; now.tasks[0].completedAt = at(0, 9)
    now.milestones.append(Milestone(goalId: goal.id, title: "Added")); now.tasks.append(TaskItem(title: "Added elsewhere"))
    XCTAssertTrue(GoalEditor.differs(goal.id, old, now)); XCTAssertFalse(GoalEditor.differs(goal.id, old, old))
    GoalEditor.restore(goal.id, from: old, in: &now)
    XCTAssertEqual(now.goals.map(\.title), ["Exam", "Changed elsewhere"]); XCTAssertEqual(now.milestones, [mark])
    XCTAssertNil(now.tasks[0].completedAt); XCTAssertEqual(now.tasks.count, 2)
    // A new goal that was cancelled leaves nothing behind.
    let new = Goal(seasonId: season.id, title: "", now: at(0, 0)); var added = old
    added.goals.append(new); added.milestones.append(Milestone(goalId: new.id, title: "Early"))
    GoalEditor.restore(new.id, from: old, in: &added)
    XCTAssertEqual(added.goals, old.goals); XCTAssertEqual(added.milestones, old.milestones)
  }

  func testLinksThatCantOpenSaySo() {
    XCTAssertNil(OpenAtStart.item(link: "ftp://example.com")); XCTAssertNotNil(OpenAtStart.item(link: "example.com"))
    XCTAssertFalse(OpenAtStart.open(OpenAtStart.item(file: URL(fileURLWithPath: "/nowhere/gone.pdf"))))
  }
}

extension ButtonFixesTests {
  func testCancellingGoalEditsKeepsNewerTaskDetails() {
    let goal = Goal(seasonId: UUID(), title: "Exam")
    let mark = Milestone(goalId: goal.id, title: "Read")
    var task = TaskItem(title: "Read", goalId: goal.id)
    task.milestoneId = mark.id
    var before = AppData()
    before.goals = [goal]; before.milestones = [mark]; before.tasks = [task]
    var live = before
    live.milestones[0].weight = 2
    live.tasks[0].notes = "New reference"
    live.tasks[0].reminderId = "new link"
    live.tasks[0].dueDate = at(1, 0)
    let latest = live.tasks
    GoalEditor.restore(goal.id, from: before, in: &live)
    XCTAssertEqual(live.milestones, before.milestones)
    XCTAssertEqual(live.tasks, latest)
  }
}
