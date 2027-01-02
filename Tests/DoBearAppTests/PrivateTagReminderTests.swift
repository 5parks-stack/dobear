import DoBearCore
import XCTest

@testable import DoBear

@MainActor final class PrivateTagReminderTests: XCTestCase {
  /// "Private" on a task and "private" in Settings are the same tag. The task went to Reminders before.
  func testPrivateTagsMatchWhateverTheirCapitals() {
    let goal = Goal(title: "Health", isPrivate: true)
    let tagged = TaskItem(title: "Call the clinic", tags: ["Private"])
    let under = TaskItem(title: "Book a check-up", goalId: goal.id)
    let open = TaskItem(title: "Buy milk", tags: ["errand"])
    var data = AppData()
    data.goals = [goal]
    data.tasks = [tagged, under, open]
    data.settings.ai.privateTags = ["private"]
    XCTAssertEqual(AppEnvironment.keptFromReminders(data), [tagged.id, under.id])
  }
}
