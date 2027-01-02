import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBear

/// "Plan next week" in the app: keeping the plan moves missed work once, and undo puts everything back.
@MainActor final class NextWeekAcceptTests: XCTestCase {
  func testKeepingThePlanMovesMissedWorkAndUndoPutsItBack() throws {
    let env = AppEnvironment(store: DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), buildTag: nil))
    env.calendarService = nil
    let cal = env.calendar, store = env.store
    let monday = cal.dateInterval(of: .weekOfYear, for: cal.date(byAdding: .day, value: 14, to: Date())!)!.start
    func at(_ day: Int, _ hour: Int) -> Date { cal.date(bySettingHour: hour, minute: 0, second: 0, of: cal.date(byAdding: .day, value: day, to: monday)!)! }
    AppClock.override = at(-1, 18)
    defer { AppClock.override = nil }
    let season = Season(title: "S", start: at(-14, 0), end: at(70, 0))
    var gym = Goal(seasonId: season.id, title: "Get stronger", now: at(-14, 0)); gym.weekRhythm = WeekRhythm(sessions: 3, minutes: 60)
    let lifts = ["A", "B", "C"].map { TaskItem(title: "Session " + $0, goalId: gym.id, estimateMinutes: 60, now: at(-14, 0)) }
    let slipped = TaskItem(title: "Write the referral email", estimateMinutes: 45, now: at(-14, 0))
    let old = Block(title: slipped.title, taskId: slipped.id, start: at(-3, 14), end: at(-3, 14).addingTimeInterval(2700), now: at(-14, 0))
    store.mutate(undoable: false) { d in
      d.settings.syncReminders = false
      d.settings.planner.workDays = [2, 3, 4, 5, 6]
      d.settings.planner.hours = WorkHours(startMinute: 540, endMinute: 1080)
      d.seasons = [season]; d.goals = [gym]; d.tasks = lifts + [slipped]; d.blocks = [old]
    }
    let week = DateInterval(start: monday, end: at(7, 0))
    let plan = env.planner.week(week, seasons: store.data.seasons)
    env.proposeChangeSet(plan, whole: true)
    XCTAssertTrue(env.accept(try XCTUnwrap(store.pendingChangeSet), kept: true))

    let mail = store.blocks.filter { $0.taskId == slipped.id }
    XCTAssertEqual(mail.map(\.id), [old.id])
    XCTAssertTrue(week.contains(try XCTUnwrap(mail.first).start))
    XCTAssertEqual(mail.first?.minutes, 45)
    let days = store.blocks.filter { $0.goalId == gym.id }.map { cal.startOfDay(for: $0.start) }
    XCTAssertEqual(days.count, 3)
    XCTAssertEqual(Set(days).count, 3)
    let kept = Set(store.blocks.map(\.id))
    XCTAssertTrue(env.planner.week(week, seasons: store.data.seasons).isEmpty, "asking again adds nothing")

    store.undo()
    XCTAssertEqual(store.blocks.map(\.id), [old.id])
    XCTAssertEqual(store.blocks.first?.start, old.start)
    store.redo()
    XCTAssertEqual(Set(store.blocks.map(\.id)), kept)
  }
}
