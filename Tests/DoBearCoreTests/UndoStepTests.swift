import XCTest
@testable import DoBearCore

/// Undo reverses only what the last user action changed (owner report: ⌘Z wiped a focus session and a setting).
@MainActor final class UndoStepTests: XCTestCase {
    private func store() -> (DataStore, URL) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID()).json")
        return (DataStore(fileURL: url), url)
    }

    func testUndoKeepsLaterBackgroundWrites() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = TaskItem(title: "Essay")
        store.mutate { $0.tasks = [task] }
        store.mutate { d in d.tasks[0].completedAt = Date() }                       // the user ticks it
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))                     // later, in another turn
        let other = TaskItem(title: "Synced from Reminders")
        store.mutate(undoable: false) { $0.tasks.append(other) }               // background pull
        store.updateSettings { $0.userName = "Robin" }                          // a setting changes
        store.undo()
        XCTAssertEqual(store.data.tasks.first { $0.id == task.id }?.isDone, false, "the tick is undone")
        XCTAssertTrue(store.data.tasks.contains { $0.id == other.id }, "the background task survives")
        XCTAssertEqual(store.data.settings.userName, "Robin", "the setting survives")
    }

    func testRedoReappliesAndNewChangeClearsRedo() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = TaskItem(title: "Read")
        store.mutate { $0.tasks = [task] }
        store.mutate { $0.tasks[0].title = "Read chapter 2" }
        store.undo()
        XCTAssertEqual(store.data.tasks[0].title, "Read")
        XCTAssertTrue(store.canRedo)
        store.redo()
        XCTAssertEqual(store.data.tasks[0].title, "Read chapter 2")
        store.undo()
        store.mutate { $0.tasks[0].title = "Something else" }
        XCTAssertFalse(store.canRedo)
    }

    func testUndoRemovesAddedAndRestoresDeleted() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let a = TaskItem(title: "A"), b = TaskItem(title: "B")
        store.mutate { $0.tasks = [a] }
        store.mutate { $0.tasks.append(b) }
        store.undo()
        XCTAssertEqual(store.data.tasks.map(\.title), ["A"])
        store.mutate { $0.tasks.removeAll() }
        store.undo()
        XCTAssertEqual(store.data.tasks.map(\.title), ["A"])
    }

    func testSameTurnFollowUpJoinsTheStep() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let task = TaskItem(title: "A")
        store.mutate { $0.tasks = [task] }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        store.mutate { $0.tasks[0].title = "B" }
        store.mutate(undoable: false) { $0.tasks.append(TaskItem(title: "credited follow-up")) }
        store.undo()
        XCTAssertEqual(store.data.tasks.map(\.title), ["A"])
    }

    func testNoOpChangeIsNotAnUndoStep() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        store.mutate { $0.tasks = [TaskItem(title: "A")] }
        store.mutate { _ in }
        store.undo()
        XCTAssertTrue(store.data.tasks.isEmpty)
    }
}

extension UndoStepTests {
    func testUndoAndRedoRestDayKeepLaterPrivacyAndWorkHours() {
        let (store, url) = store()
        defer { try? FileManager.default.removeItem(at: url) }
        let day = AppCalendar.current.startOfDay(for: Date())
        var change = ChangeSet(source: .rule, title: "Rest day", ops: [])
        change.restDay = day
        store.apply(change)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let hours = WorkHours(startMinute: 420, endMinute: 900)
        store.updateSettings {
            $0.ai.privateTags.insert("family")
            $0.planner.hours = hours
        }
        store.undo()
        XCTAssertNil(store.settings.planner.restDays)
        XCTAssertTrue(store.settings.ai.privateTags.contains("family"))
        XCTAssertEqual(store.settings.planner.hours, hours)
        store.updateSettings { $0.ai.privateTags.insert("health") }
        store.redo()
        XCTAssertEqual(store.settings.planner.restDays, [day])
        XCTAssertTrue(store.settings.ai.privateTags.isSuperset(of: ["family", "health"]))
        XCTAssertEqual(store.settings.planner.hours, hours)
    }

    /// Connecting the calendar in the same moment as an edit isn't part of that edit.
    func testUndoKeepsTheConnectedCalendarAndEventLink() throws {
        let store = DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("undo-calendar-\(UUID().uuidString).json"), buildTag: nil)
        let start = Date().addingTimeInterval(86_400), old = Date(timeIntervalSinceNow: -86_400)
        let block = Block(title: "Write", start: start, end: start.addingTimeInterval(3600), now: old)
        store.mutate(undoable: false) { $0.blocks = [block] }
        store.mutate { $0.blocks[0].start = start.addingTimeInterval(1800) }
        store.mutate(undoable: false) { $0.settings.doBearCalendarId = "dobear"; $0.blocks[0].calendarEventId = "e1" }
        XCTAssertNil(store.undo())
        XCTAssertEqual(store.settings.doBearCalendarId, "dobear")
        XCTAssertEqual(store.blocks[0].calendarEventId, "e1")
        XCTAssertEqual(store.blocks[0].start, start)
        XCTAssertGreaterThan(store.blocks[0].updatedAt, Date(timeIntervalSinceNow: -60), "Calendar's old time would win")
    }
}
