import DoBearCore
import XCTest

final class TaskBlockingTests: XCTestCase {
    func testScheduleBoundaryAndUntilDoneRelease() {
        let start = Date(timeIntervalSinceReferenceDate: 1000)
        let end = start.addingTimeInterval(1800)
        let scheduled = BlockPreset(name: "Scheduled", domains: ["example.com"])
        let untilDone = BlockPreset(name: "Until done", apps: ["example.app"])
        var task = TaskItem(title: "Draft")
        var second = TaskItem(title: "Review")
        task.blockingRule = .init(presetID: scheduled.id, period: .scheduled)
        second.blockingRule = .init(presetID: untilDone.id, period: .untilDone)
        var block = Block(title: task.title, taskId: task.id, start: start, end: end)
        func active(_ now: Date) -> [UUID] {
            TaskBlockingRule.activePresets(tasks: [task, second], blocks: [block],
                presets: [scheduled, untilDone], now: now).map(\.id)
        }

        XCTAssertEqual(active(start.addingTimeInterval(-1)), [untilDone.id])
        XCTAssertEqual(active(start), [scheduled.id, untilDone.id])
        XCTAssertEqual(active(end), [untilDone.id])
        second.completedAt = start
        XCTAssertEqual(active(end), [])
        block.deletedAt = start
        XCTAssertEqual(active(start), [])
    }

    func testProtectedWindowCanBlockWithoutTask() {
        let now = Date(timeIntervalSinceReferenceDate: 1000)
        let preset = BlockPreset(name: "Quiet window", domains: ["example.com"])
        var window = Block(title: "Protected", kind: .protected, start: now, end: now.addingTimeInterval(3600))
        window.blockingPresetID = preset.id
        XCTAssertEqual(TaskBlockingRule.activePresets(tasks: [], blocks: [window], presets: [preset], now: now), [preset])
        XCTAssertEqual(TaskBlockingRule.activePresets(tasks: [], blocks: [window], presets: [], now: now), [])
    }
}

extension TaskBlockingTests {
    @MainActor func testCarryCountsOnlyForwardMovesFromCurrentOrPastDaysAndUndoRestores() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("json")
        let store = DataStore(fileURL: url, buildTag: nil)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: today))
        let task = TaskItem(title: "Draft")
        let start = yesterday.addingTimeInterval(12 * 3600)
        let block = Block(title: task.title, taskId: task.id, start: start, end: start.addingTimeInterval(3600))
        store.mutate { $0.tasks = [task]; $0.blocks = [block] }

        func move(_ at: Date) {
            store.mutate { data in
                data.blocks[0].start = at
                data.blocks[0].end = at.addingTimeInterval(3600)
            }
        }
        move(start.addingTimeInterval(3600))
        XCTAssertNil(store.blocks.first?.carryCount)
        move(today.addingTimeInterval(12 * 3600))
        XCTAssertEqual(store.blocks.first?.carryCount, 1)
        move(tomorrow.addingTimeInterval(12 * 3600))
        XCTAssertEqual(store.blocks.first?.carryCount, 2)
        move(tomorrow.addingTimeInterval(36 * 3600))
        XCTAssertEqual(store.blocks.first?.carryCount, 2)
        store.undo()
        store.undo()
        XCTAssertEqual(store.blocks.first?.carryCount, 1)
    }
}
