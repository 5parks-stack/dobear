import Foundation
import XCTest
@testable import DoBearCore

final class TaskPartsTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @MainActor func testReopeningChoiceKeepsSkippedProgress() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = DataStore(fileURL: url, buildTag: nil)
        let parts = [Subtask(title: "Draft", isDone: true, completedAt: now), Subtask(title: "Send")]
        let (a, b) = TaskRules.linkChoice(TaskItem(title: "Call"), TaskItem(title: "Write", subtasks: parts))
        store.mutate { $0.tasks = [a, b] }
        for _ in 0..<2 {
            store.mutate { $0.tasks = TaskRules.toggle(a.id, in: $0.tasks, now: now) }
        }
        XCTAssertEqual(store.task(b.id)?.subtasks.map(\.isDone), [true, false])
    }

    private func session(_ task: TaskItem, minutes: Int, part: UUID? = nil, block: UUID? = nil) -> FocusSession {
        var session = FocusSession(title: task.title, blockId: block, taskId: task.id,
                                   start: now, plannedMinutes: minutes, now: now)
        session.end = now.addingTimeInterval(Double(minutes) * 60)
        session.subtaskId = part
        return session
    }

    @MainActor func testV2StoreUpgradesInPlaceWithBackupAndOnlyOnce() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("store.json")
        var data = AppData()
        data.schemaVersion = 2
        var task = TaskItem(title: "Essay", subtasks: [Subtask(title: "Checklist")], estimateMinutes: 120, now: now)
        task.progress = 0.5
        var kept = TaskItem(title: "Exam", estimateMinutes: 120, now: now)
        kept.keepWhole = true
        kept.progress = 0.25
        data.tasks = [task, kept]
        let v2 = try DataStore.encoder.encode(data)
        let json = try JSONSerialization.jsonObject(with: v2) as! [String: Any]
        XCTAssertEqual(json["schemaVersion"] as? Int, 2)
        try v2.write(to: url)
        let store = DataStore(fileURL: url, buildTag: nil)
        XCTAssertNil(store.safeMode)
        var decoded = store.data
        let migrated = decoded.tasks[0]
        XCTAssertEqual(decoded.schemaVersion, 3)
        XCTAssertEqual(decoded.tasks.map(\.id), data.tasks.map(\.id))
        XCTAssertEqual(migrated.subtasks.first, task.subtasks.first)
        XCTAssertEqual(migrated.subtasks.map(\.title), ["Checklist", "Done so far", "Remaining"])
        XCTAssertEqual(migrated.subtasks.compactMap(\.estimateMinutes), [60, 60])
        XCTAssertEqual(migrated.subtasks.map(\.isDone), [false, true, false])
        XCTAssertNil(migrated.progress)
        XCTAssertEqual(decoded.tasks[1], kept)
        try StoreMigrations.migrate(&decoded, from: 2)
        XCTAssertEqual(decoded.tasks[0].subtasks, migrated.subtasks)
        let backups = try FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("backups"),
                                                               includingPropertiesForKeys: nil)
        let backup = try XCTUnwrap(backups.first { $0.lastPathComponent.hasPrefix("store-v2-") })
        XCTAssertEqual(try Data(contentsOf: backup), v2)
        let reloaded = DataStore(fileURL: url, buildTag: nil)
        XCTAssertEqual(reloaded.tasks.first?.subtasks, migrated.subtasks)
    }

    func testUpgradeConvertsFocusedButUnfinishedTasksWithoutChangingCredit() throws {
        var data = AppData()
        let partial = TaskItem(title: "Unit 1", subtasks: [Subtask(title: "Learn")], estimateMinutes: 120, now: now)
        let full = TaskItem(title: "Full", estimateMinutes: 30, now: now)
        let tiny = TaskItem(title: "Tiny", estimateMinutes: 60, now: now)
        var habit = TaskItem(title: "Run", estimateMinutes: 60, now: now)
        habit.habitId = UUID()
        let block = Block(title: "Unit 1", taskId: partial.id, start: now, end: now.addingTimeInterval(7200))
        var a = session(partial, minutes: 50, block: block.id)
        a.taskId = nil
        var b = session(partial, minutes: 40)
        b.pausedSeconds = 600   // 30 min of work
        var tinySession = session(tiny, minutes: 0)
        tinySession.end = now.addingTimeInterval(20)
        data.tasks = [partial, full, tiny, habit]
        data.blocks = [block]
        data.sessions = [a, b, session(full, minutes: 30), tinySession, session(habit, minutes: 20)]
        let creditBefore = TimeCredit.creditedMinutes(partial, blocks: data.blocks, sessions: data.sessions)
        try StoreMigrations.migrate(&data, from: 2)
        let converted = data.tasks[0]
        XCTAssertEqual(converted.subtasks.map(\.title), ["Learn", "Done so far", "Remaining"])
        XCTAssertEqual(converted.subtasks.compactMap(\.estimateMinutes), [80, 40])
        XCTAssertFalse(converted.isDone)
        XCTAssertEqual(TimeCredit.creditedMinutes(converted, blocks: data.blocks, sessions: data.sessions), creditBefore, accuracy: 0.01)
        XCTAssertEqual(Array(data.tasks.dropFirst()), [full, tiny, habit], "full focus, under a minute and habits stay as they are")
        let again = data
        try StoreMigrations.migrate(&data, from: 2)
        XCTAssertEqual(data.tasks, again.tasks)
    }

    func testLastTimedPartTicksOnlyThePartUntilTheTaskTimeIsFocused() {
        var done = Subtask(title: "Done so far", isDone: true, estimateMinutes: 99, completedAt: now)
        done.progressRole = .doneSoFar
        var remaining = Subtask(title: "Remaining", estimateMinutes: 21)
        remaining.progressRole = .remaining
        let task = TaskItem(title: "Unit 1", subtasks: [Subtask(title: "Learn"), done, remaining], estimateMinutes: 120, now: now)
        let s = session(task, minutes: 21, part: remaining.id)
        var ticked = task
        TaskParts.setDone(&ticked.subtasks[2], true, now: now)
        TaskParts.updateParent(&ticked, now: now)
        XCTAssertFalse(ticked.isDone, "an open untimed item keeps the parent open")
        var earlier = session(task, minutes: 99)
        earlier.subtaskId = done.id
        XCTAssertEqual(TimeCredit.creditedMinutes(task, blocks: [], sessions: [earlier, s]), 120)
        let owner = TaskItem(title: "Essay", subtasks: [Subtask(title: "Outline", estimateMinutes: 30), Subtask(title: "Draft")],
                             estimateMinutes: 120, now: now)
        let o = session(owner, minutes: 30, part: owner.subtasks[0].id)
        XCTAssertEqual(TimeCredit.creditedMinutes(owner, blocks: [], sessions: [o]), 30)
    }

    func testRenamingOrLinkingAPartNeverReopensADoneParent() {
        let task = TaskItem(title: "Unit 1", subtasks: [Subtask(title: "Learn"), Subtask(title: "Worksheet")],
                            completedAt: now, now: now)
        var edited = task
        edited.subtasks[0].title = "Read"
        edited.subtasks[1].reminderId = "linked"
        TaskParts.reconcile(&edited, before: task, now: now)
        XCTAssertTrue(edited.isDone)
        var unticked = task
        unticked.subtasks.append(Subtask(title: "New"))
        TaskParts.reconcile(&unticked, before: task, now: now)
        XCTAssertFalse(unticked.isDone, "adding an open part still reopens the parent")
    }

    func testFirstAndRepeatedPartialFocusKeepTheSameTwoParts() throws {
        let task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        let first = session(task, minutes: 60)
        var data = AppData()
        let partial = try XCTUnwrap(TimeCredit.recordingParts(first, task: task, data: data))
        XCTAssertEqual(partial.subtasks.map(\.title), ["Done so far", "Remaining"])
        XCTAssertEqual(partial.subtasks.map(\.isDone), [true, false])
        XCTAssertEqual(TaskParts.doneMinutes(partial), 60)
        XCTAssertEqual(TaskRules.remainingMinutes(partial), 60)
        XCTAssertEqual(TaskRules.progressFraction(partial), 0.5)
        XCTAssertEqual(TimeCredit.creditedMinutes(partial, blocks: [], sessions: [first]), 60)
        data.sessions = [first]
        let second = session(task, minutes: 20, part: TaskParts.remaining(partial)?.id)
        let repeated = try XCTUnwrap(TimeCredit.recordingParts(second, task: partial, data: data))
        XCTAssertEqual(repeated.subtasks.map(\.id), partial.subtasks.map(\.id))
        XCTAssertEqual(TaskParts.doneMinutes(repeated), 80)
        XCTAssertEqual(TaskRules.remainingMinutes(repeated), 40)
        XCTAssertNil(repeated.progress)

        let last = session(task, minutes: 40, part: TaskParts.remaining(repeated)?.id)
        XCTAssertEqual(TimeCredit.workSeconds(last), 2400)
    }

    func testPartialFocusHonorsProtectedWindowsAndKeepsLegacyProgress() {
        let task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        let block = Block(title: "Essay", taskId: task.id, start: now, end: now.addingTimeInterval(7200))
        let protection = Block(title: "Exam", kind: .protected, start: now, end: block.end)
        var data = AppData()
        data.blocks = [block, protection]
        let focused = session(task, minutes: 30, block: block.id)
        XCTAssertNil(TimeCredit.recordingParts(focused, task: task, data: data))
        XCTAssertEqual(TimeCredit.recordingFocus(focused, task: task, blocks: data.blocks, sessions: [])?.progress, 0.25)
        let index = TimeCredit.Index(blocks: data.blocks, sessions: [focused])
        XCTAssertNil(TimeCredit.remainingSeconds(block: block, task: task, index: index, blocks: data.blocks))
    }

    func testReopeningPartReopensParentAndOnlyThatBlock() {
        var task = TaskItem(title: "Essay", subtasks: [
            Subtask(title: "A", estimateMinutes: 20), Subtask(title: "B", estimateMinutes: 40)
        ], estimateMinutes: 100, now: now)
        let done = TaskRules.toggle(task.id, in: [task], now: now)[0]
        XCTAssertTrue(done.isDone)
        XCTAssertTrue(done.subtasks.allSatisfy(\.isDone))
        // Owner parts never shrink the task: max(estimate 100, parts 60).
        XCTAssertEqual(TimeCredit.creditedMinutes(done, blocks: [], sessions: []), 100)
        task = done
        TaskParts.setDone(&task.subtasks[0], false, now: now)
        TaskParts.updateParent(&task, now: now)
        XCTAssertFalse(task.isDone)
        XCTAssertEqual(TimeCredit.creditedMinutes(task, blocks: [], sessions: []), 40)
        var a = Block(title: "A", taskId: task.id, start: now, end: now.addingTimeInterval(1200), completedAt: now)
        var b = Block(title: "B", taskId: task.id, start: now, end: now.addingTimeInterval(2400), completedAt: now)
        TaskParts.link(&a, to: task.subtasks[0], of: task)
        TaskParts.link(&b, to: task.subtasks[1], of: task)
        let changes = TaskRules.syncedBlocks(for: [task], blocks: [a, b], now: now)
        XCTAssertEqual(changes.map(\.id), [a.id])
        XCTAssertNil(changes.first?.completedAt)
        XCTAssertEqual(changes.first?.title, "Essay › A")
    }

    func testKeepWholeAfterSplitBanksFocusWithoutCreatingAnotherPart() throws {
        var task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        var data = AppData()
        let first = session(task, minutes: 60)
        task = try XCTUnwrap(TimeCredit.recordingParts(first, task: task, data: data))
        task.keepWhole = true
        let part = try XCTUnwrap(TaskParts.remaining(task))
        let second = session(task, minutes: 15, part: part.id)
        data.sessions = [first, second]
        XCTAssertNil(TimeCredit.recordingParts(second, task: task, data: data))
        XCTAssertEqual(TimeCredit.creditedMinutes(task, blocks: [], sessions: data.sessions), 75)
        let third = session(task, minutes: 45, part: part.id)
        XCTAssertEqual(TimeCredit.creditedMinutes(task, blocks: [], sessions: data.sessions + [third]), 120)
    }

    func testCreditedTimeUsesEachCompletedPartsOwnDate() {
        let dayOne = now.addingTimeInterval(-86400)
        let task = TaskItem(title: "Essay", subtasks: [
            Subtask(title: "Outline", estimateMinutes: 20, completedAt: dayOne),
            Subtask(title: "Draft", estimateMinutes: 40, completedAt: now),
            Subtask(title: "Review", estimateMinutes: 30)
        ], now: now)
        let entries = TimeCredit.entries(task, index: .init(blocks: [], sessions: []))
        XCTAssertEqual(entries.map(\.seconds), [1200, 2400])
        XCTAssertEqual(entries.map { $0.interval.end }, [dayOne, now])
    }

    func testAReviewedPartialMoveCannotOverrideKeepWhole() {
        var task = TaskItem(title: "Essay", estimateMinutes: 120)
        let block = Block(title: task.title, taskId: task.id, start: now, end: now.addingTimeInterval(7200))
        var moved = block
        moved.start = block.end
        moved.end = moved.start.addingTimeInterval(1800)
        var op = ChangeOp(kind: .move, before: block, after: moved, reason: "Part remaining")
        op.resizeAllowed = true
        var data = AppData()
        task.keepWhole = true
        data.tasks = [task]; data.blocks = [block]
        let check = ChangeSetAcceptance.evaluate([op], source: .rule, blocks: [block], events: [], data: data)
        XCTAssertTrue(check.accepted.isEmpty)
        XCTAssertEqual(check.skipped.count, 1)
    }

    @MainActor func testOneUndoRestoresParentAndBlockTogether() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let store = DataStore(fileURL: url)
        let task = TaskItem(title: "Essay", estimateMinutes: 120, now: now)
        let block = Block(title: task.title, taskId: task.id, start: now, end: now.addingTimeInterval(7200))
        store.mutate { data in data.tasks = [task]; data.blocks = [block] }
        let split = TimeCredit.recordingParts(session(task, minutes: 60, block: block.id), task: task, data: store.data)!
        store.mutate { data in
            data.tasks = [split]
            TaskParts.link(&data.blocks[0], to: TaskParts.remaining(split)!, of: split)
        }
        XCTAssertNotNil(store.blocks.first?.subtaskId)
        store.undo()
        XCTAssertEqual(store.tasks, [task])
        XCTAssertEqual(store.blocks, [block])
    }
}
