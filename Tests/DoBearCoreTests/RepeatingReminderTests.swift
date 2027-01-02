import EventKit
import XCTest
import DoBearCore
@testable import DoBearIntegrations

/// Reminders kept in memory only: nothing here is saved or asks for access.
final class RepeatingReminderTests: XCTestCase {
    /// macOS refuses a repeating reminder with no date, and one refusal stopped every other task from syncing too.
    func testTakingTheDateOffARepeatingReminderEndsTheRepeat() {
        let reminder = EKReminder(eventStore: EKEventStore())
        EventKitRemindersService.setDue(Date(timeIntervalSince1970: 1_800_000_000), on: reminder)
        reminder.recurrenceRules = [EKRecurrenceRule(recurrenceWith: .weekly, interval: 1, end: nil)]
        EventKitRemindersService.setDue(Date(timeIntervalSince1970: 1_800_086_400), on: reminder)
        XCTAssertTrue(reminder.hasRecurrenceRules, "A new date keeps the repeat")
        EventKitRemindersService.setDue(nil, on: reminder)
        XCTAssertFalse(reminder.hasRecurrenceRules)
        XCTAssertNil(reminder.dueDateComponents)
    }
}
