import XCTest
@testable import DoBearCore

private final class FakeCalendar: CalendarService, @unchecked Sendable {
    var events: [String: Block] = [:]
    var deleted: [String] = []
    var times: [String: DateInterval] = [:]
    func calendarAccess() -> AccessState { .granted }
    func requestCalendarAccess() async -> Bool { true }
    func calendars() -> [CalendarInfo] { [] }
    func ensureDoBearCalendar(existingId: String?) throws -> String { "cal" }
    func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] { [] }
    func upsertMirror(of block: Block, calendarId: String) throws -> String {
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

private final class FakeNotes: AppleNotesService, @unchecked Sendable {
    var notes: [String: AppleNote] = [:]
    var clock = Date(timeIntervalSince1970: 1_800_000_000)
    var counter = 0
    func automationAccess(ask: Bool) -> AccessState { .granted }
    func fetchNotes() throws -> [AppleNote] { Array(notes.values) }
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

final class AppleSyncTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func linked(_ text: String, apple: String, synced: Date, updated: Date) -> Note {
        var n = Note(text: text, now: updated)
        n.appleNoteId = apple
        n.appleNoteSyncedAt = synced
        return n
    }

    // MARK: Notes merge

    func testNewLocalNoteIsCreatedAndNewAppleNoteIsImported() {
        let local = Note(text: "Groceries\nmilk", now: t0)
        let plan = NotesMerge.plan(local: [local], remote: [AppleNote(id: "a", text: "Ideas\nship it", modifiedAt: t0)], now: t0)
        XCTAssertEqual(plan.creates, [local.id])
        XCTAssertEqual(plan.notes.count, 2)
        XCTAssertEqual(plan.notes.last?.appleNoteId, "a")
        XCTAssertEqual(plan.notes.last?.headline, "Ideas")
    }

    func testOnlyRemoteChangedPulls() {
        let n = linked("Old", apple: "a", synced: t0, updated: t0)
        let plan = NotesMerge.plan(local: [n], remote: [AppleNote(id: "a", text: "New", modifiedAt: t0 + 60)], now: t0 + 90)
        XCTAssertEqual(plan.notes[0].text, "New")
        XCTAssertEqual(plan.notes[0].appleNoteSyncedAt, t0 + 60)
        XCTAssertTrue(plan.updates.isEmpty)
    }

    func testOnlyLocalChangedPushes() {
        let n = linked("Mine", apple: "a", synced: t0, updated: t0 + 60)
        let plan = NotesMerge.plan(local: [n], remote: [AppleNote(id: "a", text: "Old", modifiedAt: t0)], now: t0 + 90)
        XCTAssertEqual(plan.updates, [n.id])
        XCTAssertEqual(plan.notes[0].text, "Mine")
    }

    func testBothChangedLastWriteWins() {
        let localNewer = linked("Local", apple: "a", synced: t0, updated: t0 + 120)
        var plan = NotesMerge.plan(local: [localNewer], remote: [AppleNote(id: "a", text: "Remote", modifiedAt: t0 + 60)], now: t0 + 200)
        XCTAssertEqual(plan.updates, [localNewer.id])
        let remoteNewer = linked("Local", apple: "a", synced: t0, updated: t0 + 60)
        plan = NotesMerge.plan(local: [remoteNewer], remote: [AppleNote(id: "a", text: "Remote", modifiedAt: t0 + 120)], now: t0 + 200)
        XCTAssertTrue(plan.updates.isEmpty)
        XCTAssertEqual(plan.notes[0].text, "Remote")
    }

    func testUnchangedNoteIsLeftAlone() {
        let n = linked("Same", apple: "a", synced: t0, updated: t0)
        let plan = NotesMerge.plan(local: [n], remote: [AppleNote(id: "a", text: "Same ", modifiedAt: t0)], now: t0 + 90)
        XCTAssertEqual(plan, NotesMerge.Plan(notes: [n]))
    }

    func testDeletedInAppleNotesTombstonesLocal() {
        let n = linked("Gone", apple: "a", synced: t0, updated: t0)
        let plan = NotesMerge.plan(local: [n], remote: [], now: t0 + 90)
        XCTAssertEqual(plan.notes[0].deletedAt, t0 + 90)
        XCTAssertTrue(plan.creates.isEmpty)
    }

    func testDeletedInAppleNotesButEditedHereIsRecreated() {
        let n = linked("Edited", apple: "a", synced: t0, updated: t0 + 60)
        let plan = NotesMerge.plan(local: [n], remote: [], now: t0 + 90)
        XCTAssertNil(plan.notes[0].deletedAt)
        XCTAssertNil(plan.notes[0].appleNoteId)
        XCTAssertEqual(plan.creates, [n.id])
    }

    func testDeletedHereDeletesAppleNote() {
        var n = linked("Bye", apple: "a", synced: t0, updated: t0 + 60)
        n.deletedAt = t0 + 60
        let plan = NotesMerge.plan(local: [n], remote: [AppleNote(id: "a", text: "Bye", modifiedAt: t0)], now: t0 + 90)
        XCTAssertEqual(plan.deletes, ["a"])
        // Once gone on both sides, nothing more happens.
        let again = NotesMerge.plan(local: plan.notes, remote: [], now: t0 + 120)
        XCTAssertEqual(again, NotesMerge.Plan(notes: plan.notes))
    }

    func testRunAgainstFakeServiceConverges() throws {
        let notes = FakeNotes()
        let local = [Note(text: "Plan\n- [ ] call **Robin**", now: t0)]
        notes.notes["r"] = AppleNote(id: "r", text: "From Notes\nhello", modifiedAt: t0)
        let (merged, error) = try NotesMerge.run(service: notes, local: local, now: t0)
        XCTAssertNil(error)
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(notes.notes.count, 2)
        XCTAssertTrue(merged.allSatisfy { $0.appleNoteId != nil })
        // A second run changes nothing on either side.
        let (second, _) = try NotesMerge.run(service: notes, local: merged, now: t0 + 60)
        XCTAssertEqual(second, merged)
        XCTAssertEqual(notes.counter, 1)
    }

    func testNotesRunHoldsDeleteBatchAndStillPushesLiveEdits() throws {
        let service = FakeNotes()
        service.notes["live"] = AppleNote(id: "live", text: "Old", modifiedAt: t0)
        let live = linked("Edited", apple: "live", synced: t0, updated: t0 + 30)
        let missing = (0..<4).map { linked("Missing", apple: "missing-\($0)", synced: t0, updated: t0) }

        let result = try NotesMerge.run(service: service, local: [live] + missing, now: t0 + 60, review: .init())

        XCTAssertEqual(result.review.pending.count, 4)
        XCTAssertTrue(result.notes.allSatisfy { !$0.isDeleted })
        XCTAssertEqual(service.notes["live"]?.text, "Edited")
    }

    func testHTMLRoundTrip() {
        let md = "Shopping\n- milk\nsome **bold** & <stuff>\n\nend"
        let html = NotesText.html(fromMarkdown: md)
        XCTAssertTrue(html.hasPrefix("<div>Shopping</div>"))
        XCTAssertEqual(NotesMerge.normalized(NotesText.markdown(fromHTML: html)), NotesMerge.normalized("Shopping\n- milk\nsome **bold** & <stuff>\n\nend"))
        XCTAssertEqual(NotesText.markdown(fromHTML: "<div>Title</div><div>a&nbsp;b<br></div><ul><li>x</li></ul>"), "Title\na b\n- x")
    }

    // MARK: Calendar mirror

    func testMirrorWritesCreatesMovesAndDeletes() {
        let cal = FakeCalendar()
        let a = Block(title: "Write", start: t0, end: t0 + 3600, now: t0)
        var diff = BlockMirror.changes(from: [], to: [a])
        XCTAssertEqual(diff.upserts.map(\.id), [a.id])
        let ids = BlockMirror.apply(diff, service: cal, calendarId: "cal").eventIds
        var saved = a; saved.calendarEventId = ids[a.id]
        XCTAssertNotNil(saved.calendarEventId)
        // Only the event id changed: nothing to write.
        XCTAssertTrue(BlockMirror.changes(from: [a], to: [saved]).upserts.isEmpty)
        var moved = saved; moved.start += 1800; moved.end += 1800
        diff = BlockMirror.changes(from: [saved], to: [moved])
        _ = BlockMirror.apply(diff, service: cal, calendarId: "cal")
        XCTAssertEqual(cal.events[saved.calendarEventId!]?.start, t0 + 1800)
        var gone = moved; gone.deletedAt = t0
        diff = BlockMirror.changes(from: [moved], to: [gone])
        _ = BlockMirror.apply(diff, service: cal, calendarId: "cal")
        XCTAssertEqual(cal.deleted, [saved.calendarEventId!])
        XCTAssertTrue(cal.events.isEmpty)
        // Removed outright (e.g. undo of a create) also deletes.
        XCTAssertEqual(BlockMirror.changes(from: [moved], to: []).deletes, [saved.calendarEventId!])
    }

    func testMirrorHoldsLargeDeleteBatchAndKeepsUpserts() {
        let service = FakeCalendar()
        let live = Block(title: "Write", start: t0, end: t0 + 3600, now: t0)
        let deletes = (0..<4).map { "event-\($0)" }
        let held = BlockMirror.apply((upserts: [live], deletes: deletes), service: service, calendarId: "cal",
                                     linkedCount: 10)
        XCTAssertTrue(service.deleted.isEmpty)
        XCTAssertNotNil(held.eventIds[live.id])
        XCTAssertEqual(held.review.pending, Set(deletes))

        var review = held.review
        review.resolve(allow: true)
        let allowed = BlockMirror.apply((upserts: [], deletes: deletes), service: service, calendarId: "cal",
                                        linkedCount: 10, review: review)
        XCTAssertEqual(allowed.deleted, Set(deletes))
    }

    func testEventMovedInCalendarMovesBlock() {
        let cal = FakeCalendar()
        var b = Block(title: "Run", start: t0, end: t0 + 3600, now: t0)
        b.calendarEventId = "e1"
        cal.times["e1"] = DateInterval(start: t0 + 7200, end: t0 + 9000)
        let moved = BlockMirror.pulled([b], times: cal.mirrorTimes(eventIds: ["e1"]), now: t0 + 10)
        XCTAssertEqual(moved.first?.start, t0 + 7200)
        XCTAssertEqual(moved.first?.end, t0 + 9000)
        cal.times["e1"] = DateInterval(start: t0, end: t0 + 3600)
        XCTAssertTrue(BlockMirror.pulled([b], times: cal.mirrorTimes(eventIds: ["e1"]), now: t0).isEmpty)
    }

    // MARK: Demo data

    func testClearDemoKeepsBackupAndOwnReminderAndRestoresMissing() {
        var backup = AppData()
        let goal = Goal(seasonId: UUID(), title: "Win")
        let real = TaskItem(title: "Plan/Review", reminderId: "R1")
        let realKept = TaskItem(title: "Kept", now: t0)
        backup.goals = [goal]
        backup.tasks = [real, realKept]
        var current = AppData()
        current.tasks = [realKept, TaskItem(title: "Plan/Review", reminderId: "R1"), TaskItem(title: "Sort receipts", reminderId: "D1")]
        current.blocks = [Block(title: "Demo", start: t0, end: t0 + 60)]
        current.notes = [Note(text: "Demo note")]
        let result = DemoCleanup.clear(current: current, backup: backup, now: t0)
        XCTAssertEqual(result.removed, 3)
        XCTAssertEqual(result.restored, 1)  // the goal; `real` is already present via its reminder
        let live = result.data.tasks.filter { !$0.isDeleted }.map(\.title).sorted()
        XCTAssertEqual(live, ["Kept", "Plan/Review"])
        XCTAssertTrue(result.data.blocks.allSatisfy(\.isDeleted))
        XCTAssertTrue(result.data.noteList.allSatisfy(\.isDeleted))
        XCTAssertEqual(result.data.goals.map(\.title), ["Win"])
    }
}

extension AppleSyncTests {
    func testLocalEditWithinASecondOfSyncSurvivesRemoteRemoval() throws {
        let service = FakeNotes()
        service.notes["other"] = AppleNote(id: "other", text: "Another", modifiedAt: t0)
        let local = linked("Last sentence", apple: "missing", synced: t0, updated: t0 + 0.5)
        let (merged, _) = try NotesMerge.run(service: service, local: [local], now: t0 + 60)
        XCTAssertFalse(merged[0].isDeleted)
        XCTAssertTrue(service.notes.values.contains { $0.text == local.text })
    }
}

extension AppleSyncTests {
    func testUndoAfterFirstNotesSyncUpdatesTheSameAppleNote() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_010)
        let service = FakeNotes()
        service.clock = Date(timeIntervalSince1970: 1_700_000_000)
        var before = AppData()
        before.notes = [Note(text: "Draft", now: t0 - 60)]
        var after = before
        after.notes?[0].text = "Revised"
        after.notes?[0].updatedAt = t0 - 30
        let step = UndoStep(before: before, after: after)
        var synced = after
        synced.notes = try NotesMerge.run(service: service, local: after.noteList, now: t0).0
        let originalID = try XCTUnwrap(synced.notes?.first?.appleNoteId)
        let undone = step.revert(synced)
        let (again, _) = try NotesMerge.run(service: service, local: undone.noteList, now: t0 + 60)
        XCTAssertEqual(again.count, 1)
        XCTAssertEqual(again.first?.text, "Draft")
        XCTAssertEqual(service.notes[originalID]?.text, "Draft")
        XCTAssertEqual(service.counter, 1)
    }
}
