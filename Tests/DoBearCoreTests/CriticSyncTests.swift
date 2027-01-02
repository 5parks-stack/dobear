import XCTest
@testable import DoBearCore

private final class CriticCalendar: CalendarService, @unchecked Sendable {
    var events: [String: Block] = [:]
    var deleted: [String] = []
    var times: [String: DateInterval] = [:]
    func calendarAccess() -> AccessState { .granted }
    func requestCalendarAccess() async -> Bool { true }
    func calendars() -> [CalendarInfo] { [] }
    func ensureDoBearCalendar(existingId: String?) throws -> String { "cal" }
    func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] { [] }
    func upsertMirror(of block: Block, calendarId: String) throws -> String {
        XCTAssertEqual(calendarId, "cal")
        if block.title == "fail" { throw CocoaError(.fileWriteUnknown) }
        let id = block.calendarEventId ?? "ev-\(block.id.uuidString.prefix(4))"
        events[id] = block
        return id
    }
    func deleteMirror(eventId: String) throws { deleted.append(eventId); events[eventId] = nil }
    func onChange(_ handler: @escaping @Sendable () -> Void) {}
    func mirrorTimes(eventIds: [String]) -> [String: MirrorTime] {
        times.filter { eventIds.contains($0.key) }.mapValues { MirrorTime($0) }
    }
}

private final class CriticNotes: AppleNotesService, @unchecked Sendable {
    var notes: [String: AppleNote] = [:]
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var counter = 0
    func automationAccess(ask: Bool) -> AccessState { .granted }
    func fetchNotes() throws -> [AppleNote] { Thread.sleep(forTimeInterval: 0.01); return Array(notes.values) + notes.values.reversed() }
    func createNote(text: String) throws -> AppleNote {
        counter += 1
        let n = AppleNote(id: "x-\(counter)", text: text, modifiedAt: clock)
        notes[n.id] = n
        return n
    }
    func updateNote(id: String, text: String) throws -> AppleNote {
        let n = AppleNote(id: id, text: text, modifiedAt: clock)
        notes[id] = n
        return n
    }
    func deleteNote(id: String) throws { notes[id] = nil }
}

final class CriticSyncTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1800000000)

    func testSimultaneousEdits() throws {
        var local = Note(text: "Mac edit", now: now+10)
        local.appleNoteId = "x"
        local.appleNoteSyncedAt = now
        let remote = AppleNote(id: "x", text: "Phone edit", modifiedAt: now+20)
        let merged = NotesMerge.plan(local: [local], remote: [remote], now: now+30)
        // Existing intentional whole-note last-writer-wins policy.
        XCTAssertEqual(merged.notes.map(\.text), ["Phone edit"])
    }

    func testRepeatedNoteInFetch() throws {
        let service = CriticNotes()
        service.notes["x"] = AppleNote(id: "x", text: "Draft", modifiedAt: now)
        let (notes, _) = try NotesMerge.run(service: service, local: [], now: now)
        XCTAssertEqual(notes.count, 1)
    }

    func testReminderReplayAndFailure() throws {
        var a = TaskItem(title: "Call")
        a.reminderId = "x"
        var b = TaskItem(title: "Lunch")
        b.reminderId = "y"
        let plan = try ReminderMerge.plan(local: [], now: now) {
            Thread.sleep(forTimeInterval: 0.01)
            return [a,b,b,a].map { .init(task: $0) }
        }
        XCTAssertEqual(plan.tasks.count, 2)
        XCTAssertThrowsError(try ReminderMerge.plan(local: plan.tasks, now: now) { throw CocoaError(.fileReadUnknown) })
    }

    func testEditsDuringReminderReplay() throws {
        var a = TaskItem(title: "Call", now: now)
        a.reminderId = "x"
        var local = try XCTUnwrap(ReminderMerge.plan(local: [], now: now) { [.init(task: a)] }.tasks.first)
        local.title = "Call home"
        local.updatedAt = now+10
        a.notes = "After dinner"
        a.updatedAt = now+20
        let merged = try ReminderMerge.plan(local: [local], now: now+30) { [.init(task: a), .init(task: a)] }
        XCTAssertEqual(merged.tasks.map(\.title), ["Call home"])
        XCTAssertEqual(merged.tasks.map(\.notes), ["After dinner"])
    }


    func testMirrorRetryAndDeletionLimit() {
        let service = CriticCalendar()
        let blocks = ["ok","fail"].map { Block(title: $0, start: now, end: now+60) }
        for order in [blocks, Array(blocks.reversed())] {
            let result = BlockMirror.apply((order, (1...40).map(String.init)), service: service, calendarId: "cal", linkedCount: 40)
            XCTAssertEqual(result.unwritten, [blocks[1].id])
            XCTAssertEqual(service.events.count, 1)
            XCTAssertTrue(service.deleted.isEmpty)
        }
    }
}
