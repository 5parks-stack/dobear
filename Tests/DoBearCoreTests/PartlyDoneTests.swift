import XCTest
@testable import DoBearCore

final class PartlyDoneTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testClamping() {
        XCTAssertNil(TaskRules.clampProgress(nil))
        XCTAssertNil(TaskRules.clampProgress(0))
        XCTAssertNil(TaskRules.clampProgress(-0.3))
        XCTAssertNil(TaskRules.clampProgress(.nan))
        XCTAssertEqual(TaskRules.clampProgress(0.001), 0.01)
        XCTAssertEqual(TaskRules.clampProgress(0.333), 0.33)
        XCTAssertEqual(TaskRules.clampProgress(1), 0.99)
        XCTAssertEqual(TaskRules.clampProgress(7), 0.99)
    }

    func testRemainingMinutes() {
        var t = TaskItem(title: "Draft", estimateMinutes: 60)
        XCTAssertEqual(TaskRules.remainingMinutes(t), 60)
        t = TaskRules.markPartlyDone(t)
        XCTAssertEqual(t.progress, 0.5)
        XCTAssertEqual(TaskRules.remainingMinutes(t), 30)
        t = TaskRules.setProgress(t, 0.75)
        XCTAssertEqual(TaskRules.remainingMinutes(t), 15)
        t = TaskRules.setProgress(t, 0.9)   // 6 min exactly
        XCTAssertEqual(TaskRules.remainingMinutes(t), 6)
        t = TaskRules.setProgress(TaskItem(title: "x", estimateMinutes: 25), 0.5)
        XCTAssertEqual(TaskRules.remainingMinutes(t), 13)  // rounds up
        t.completedAt = now
        XCTAssertEqual(TaskRules.remainingMinutes(t), 0)
    }

    func testPartlyDoneIsNotDone() {
        let t = TaskRules.markPartlyDone(TaskItem(title: "a"))
        XCTAssertFalse(t.isDone)
        XCTAssertTrue(TaskRules.isPartlyDone(t))
        XCTAssertEqual(TaskRules.status(t, now: now), .open)
        XCTAssertTrue(TaskRules.schedulable(t, byId: [t.id: t], now: now))
    }

    func testSetProgressReopensDoneTask() {
        var t = TaskItem(title: "a", completedAt: now)
        t.status = .done
        t = TaskRules.setProgress(t, 0.25)
        XCTAssertFalse(t.isDone)
        XCTAssertEqual(t.status, .open)
        XCTAssertEqual(t.progress, 0.25)
        XCTAssertNil(TaskRules.setProgress(t, nil).progress)
    }

    func testWaitingKeepsProgressAndStaysWaiting() {
        var t = TaskRules.markWaiting(TaskItem(title: "a"), on: "Robin", until: nil)
        t = TaskRules.setProgress(t, 0.4)
        XCTAssertEqual(TaskRules.status(t, now: now), .waiting)
        XCTAssertEqual(t.progress, 0.4)
        XCTAssertFalse(TaskRules.schedulable(t, byId: [t.id: t], now: now))
        XCTAssertEqual(TaskRules.markWaiting(t, on: nil, until: nil).progress, 0.4)
    }

    /// Old "Done for now" tasks (status waiting, no progress field) decode and keep behaving as waiting.
    func testLegacyWaitingDecodes() throws {
        let t = TaskRules.markWaiting(TaskItem(title: "old", estimateMinutes: 40), on: "review", until: nil)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(t)) as! [String: Any]
        json.removeValue(forKey: "progress")
        let back = try JSONDecoder().decode(TaskItem.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.progress)
        XCTAssertEqual(TaskRules.status(back, now: now), .waiting)
        XCTAssertFalse(TaskRules.isPartlyDone(back))
        XCTAssertEqual(TaskRules.remainingMinutes(back), 40)
    }

    func testOldGoalDecodesWithoutCompletion() throws {
        let g = Goal(title: "G")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(g)) as! [String: Any]
        json.removeValue(forKey: "completedAt"); json.removeValue(forKey: "autoCompleted")
        let back = try JSONDecoder().decode(Goal.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(back.isCompleted)
    }

    func testToggleCompletesPartlyDoneTask() {
        let t = TaskRules.markPartlyDone(TaskItem(title: "a"))
        let r = TaskRules.setDone(t.id, done: true, tasks: [t], blocks: [], now: now)
        XCTAssertTrue(r.tasks[0].isDone)
        XCTAssertFalse(TaskRules.isPartlyDone(r.tasks[0]))
    }
}
