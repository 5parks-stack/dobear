import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Audit L6: unticking a habit that "Auto-check from" already met must stick (a manual 0 beats the auto value).
final class HabitManualOverrideTests: XCTestCase {
    func testManualZeroOverridesAutoCheck() {
        var habit = Habit(title: "Read")
        let day = Calendar.current.startOfDay(for: Date())
        let auto: [Date: Double] = [day: 1]
        XCTAssertTrue(HabitStats.isMet(habit, value: HabitStats.value(habit, on: day, auto: auto)))
        habit.completions[day] = 0
        XCTAssertFalse(HabitStats.isMet(habit, value: HabitStats.value(habit, on: day, auto: auto)))
    }
}
