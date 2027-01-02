import XCTest
@testable import DoBearAI

final class NudgeDigestTests: XCTestCase {
  private func note(_ title: String, _ kind: NudgeKind = .overdueTask) -> Nudge {
    Nudge(id: title, kind: kind, title: title, detail: "Detail of \(title)", actions: [], fact: CoachFact(text: "", plainText: ""),
          blockID: nil, taskID: nil, goalID: nil, weight: 0)
  }
  private func check(_ batch: [Nudge], _ title: String, _ body: String, line: UInt = #line) {
    let t = NudgeDigest.text(batch)
    XCTAssertEqual(t.title, title, line: line)
    XCTAssertEqual(t.body, body, line: line)
  }

  func testManyRemindersMakeOneShortLine() {
    let late = ["Pay rent", "Order pens", "File receipts", "Clean desk"].map { note("Schedule " + $0) }
    let free = note("You have 4 h 45 min free today", .lightDay), review = note("Daily review", .noDailySync)
    check([late[0]], "Schedule Pay rent", "Detail of Schedule Pay rent")
    check(late, "4 overdue tasks need a time", "Pay rent, Order pens and 2 more.")
    check(Array(late.prefix(2)), "2 overdue tasks need a time", "Pay rent and Order pens.")
    check(late + [free], "4 overdue tasks need a time", "Pay rent, Order pens and 2 more. You have 4 h 45 min free today.")
    check([free] + late, "You have 4 h 45 min free today", "4 overdue tasks need a time.")
    check([review, late[0]], "Daily review", "Schedule Pay rent.")
    check([review, free] + (1...3).map { note("Goal \($0)", .goalBehind) }, "Daily review", "You have 4 h 45 min free today. Goal 1. 2 more on Today.")
  }
}
