import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// The Completed view of the Tasks tab, read through the functions the screen uses.
@MainActor final class CompletedViewTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-completed-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
  }
  override func tearDown() async throws {
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }

  /// What the Completed view lists.
  private func listed() -> [TaskItem] {
    SearchIndex.taskList("is:open", items: SearchData.items(env), goals: store.goals, now: AppClock.now, calendar: env.calendar, sort: .due)
      .compactMap { store.task($0.refId) }.filter(\.isDone)
  }

  func testCountMatchesTheListAndUntickingMovesATaskBack() {
    let now = AppClock.now
    var fromReminders = TaskItem(title: "From Reminders", completedAt: now.addingTimeInterval(-86_400))
    fromReminders.reminderId = "r1"
    var deleted = TaskItem(title: "Deleted", completedAt: now)
    deleted.deletedAt = now
    var habit = TaskItem(title: "Habit", completedAt: now)
    habit.habitId = UUID()
    let open = TaskItem(title: "Open")
    store.mutate { $0.tasks = [TaskItem(title: "Done", completedAt: now), fromReminders, deleted, habit, open] }

    XCTAssertEqual(Set(listed().map(\.title)), ["Done", "From Reminders"])
    var buckets = TaskBuckets.current(env)
    XCTAssertEqual(buckets.completed, 2)
    XCTAssertEqual(buckets.inbox, [open.id], "finished tasks are not counted as open")

    Actions.toggle(listed().first { $0.title == "Done" }!, store: store)
    XCTAssertEqual(listed().map(\.title), ["From Reminders"])
    buckets = TaskBuckets.current(env)
    XCTAssertEqual(buckets.completed, 1)
    XCTAssertEqual(buckets.inbox.count, 2)
  }

  func testThousandsOfFinishedTasksStayQuick() {
    let now = AppClock.now
    store.mutate { d in d.tasks = (0..<5000).map { TaskItem(title: "Task \($0)", completedAt: now.addingTimeInterval(-Double($0) * 3600)) } }
    _ = SearchData.items(env)  // built once per change and shared with search
    let started = Date()
    XCTAssertEqual(TaskBuckets.current(env).completed, 5000)
    let groups = CompletedTasks.byDay(listed(), calendar: env.calendar)
    let seconds = Date().timeIntervalSince(started)
    XCTAssertEqual(groups.reduce(0) { $0 + $1.tasks.count }, 5000)
    XCTAssertEqual(groups.first?.tasks.first?.title, "Task 0")
    print("Completed view with 5000 tasks: \(Int(seconds * 1000)) ms")
    XCTAssertLessThan(seconds, 1)
  }
}
