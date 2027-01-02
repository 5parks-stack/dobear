import DoBearCore
@testable import DoBearFocus
import XCTest

@MainActor final class BlockSessionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private func block(_ from: Double, _ to: Double, task: TaskItem? = nil) -> Block {
        Block(title: task?.title ?? "Write", taskId: task?.id, start: now.addingTimeInterval(from * 60), end: now.addingTimeInterval(to * 60))
    }

    func testLengthFollowsTheBlock() {
        XCTAssertEqual(BlockSession.minutes(block(-20, 40), task: nil, now: now), 40, "running: until its end")
        XCTAssertEqual(BlockSession.minutes(block(30, 75), task: nil, now: now), 45, "later: the whole block")
        let task = TaskItem(title: "Draft", estimateMinutes: 90)
        XCTAssertEqual(BlockSession.minutes(block(-60, -30, task: task), task: task, now: now), 90, "over: the estimate")
        XCTAssertEqual(BlockSession.minutes(block(-60, -30), task: nil, now: now), 30, "over, no task: the block")
        XCTAssertEqual(BlockSession.minutes(block(-60, 1), task: nil, now: now), 5)
    }

    func testUsesTheTasksListThenTheLastOne() {
        var prefs = FocusPreferences(defaultBlocking: .hard, defaultSound: .cafe)
        let a = BlockPreset(name: "A", apps: ["a"]), b = BlockPreset(name: "B", apps: ["b"]), c = BlockPreset(name: "C", apps: ["c"])
        prefs.presets = [a, b, c]
        var task = TaskItem(title: "Draft")
        task.blockingRule = TaskBlockingRule(presetID: b.id, period: .scheduled)
        let own = BlockSession.make(block(0, 30, task: task), task: task, preferences: prefs, now: now, lastPresetID: c.id)
        XCTAssertEqual(own.blockedApps, ["b"])
        XCTAssertEqual(own.blocking, .hard)
        XCTAssertEqual(own.sound, .cafe)
        XCTAssertFalse(own.locked)
        let last = BlockSession.make(block(0, 30), task: nil, preferences: prefs, now: now, lastPresetID: c.id)
        XCTAssertEqual(last.blockedApps, ["c"])
        prefs.presets = []
        XCTAssertEqual(BlockSession.make(block(0, 30), task: nil, preferences: prefs, now: now).blocking, .off, "nothing to block")
    }

    func testStartsAndUndoLeavesNoTime() {
        let e = FocusEngine(chime: { _ in })
        var saved: FocusSession?
        e.persist = { s, _ in saved = s }
        let b = block(0, 30)
        e.start(BlockSession.make(b, task: nil, preferences: .init(), now: now))
        XCTAssertEqual(e.session?.blockId, b.id)
        XCTAssertFalse(e.isPaused)
        e.cancel()
        XCTAssertNil(e.session)
        XCTAssertNotNil(saved?.deletedAt)
    }
}
