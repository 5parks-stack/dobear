import XCTest
@testable import DoBearCore

final class NestedListTests: XCTestCase {
    private func lists() -> (uni: TaskList, maths: TaskList, algebra: TaskList, errands: TaskList, all: [TaskList]) {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let uni = TaskList(name: "Uni", order: 0, now: t0)
        let maths = TaskList(name: "Maths", order: 0, now: t0, parentId: uni.id)
        let algebra = TaskList(name: "Algebra", order: 0, now: t0, parentId: maths.id)
        let errands = TaskList(name: "Errands", order: 1, now: t0)
        return (uni, maths, algebra, errands, [uni, maths, algebra, errands])
    }

    func testOldJSONWithoutParentDecodes() throws {
        let json = #"{"id":"6F1C7D0E-8B7A-4E59-9B0C-2D4E7A1B9C11","name":"Uni","colorIndex":2,"symbol":"list.bullet","order":0,"createdAt":0,"updatedAt":0}"#
        let l = try JSONDecoder().decode(TaskList.self, from: Data(json.utf8))
        XCTAssertNil(l.parentId)
        XCTAssertEqual(l.name, "Uni")
    }

    func testFlattenedOrderDepthAndCollapse() {
        let s = lists()
        let flat = TaskListTree.flattened(s.all)
        XCTAssertEqual(flat.map(\.list.name), ["Uni", "Maths", "Algebra", "Errands"])
        XCTAssertEqual(flat.map(\.depth), [0, 1, 2, 0])
        XCTAssertEqual(flat.map(\.hasChildren), [true, true, false, false])
        XCTAssertEqual(TaskListTree.flattened(s.all, collapsed: [s.uni.id]).map(\.list.name), ["Uni", "Errands"])
        XCTAssertEqual(TaskListTree.path(s.algebra.id, in: s.all), "Uni › Maths › Algebra")
    }

    func testNoCycles() {
        let s = lists()
        XCTAssertFalse(TaskListTree.canNest(s.uni.id, under: s.uni.id, in: s.all))
        XCTAssertFalse(TaskListTree.canNest(s.uni.id, under: s.maths.id, in: s.all))
        XCTAssertFalse(TaskListTree.canNest(s.uni.id, under: s.algebra.id, in: s.all))
        XCTAssertNil(TaskListTree.nest(s.uni.id, under: s.algebra.id, in: s.all))
        XCTAssertTrue(TaskListTree.canNest(s.errands.id, under: s.algebra.id, in: s.all))
        XCTAssertTrue(TaskListTree.canNest(s.algebra.id, under: nil, in: s.all))
        let moved = TaskListTree.nest(s.errands.id, under: s.maths.id, in: s.all)!
        XCTAssertEqual(TaskListTree.children(of: s.maths.id, in: moved).map(\.name), ["Algebra", "Errands"])
        XCTAssertEqual(TaskListTree.descendants(of: s.uni.id, in: moved), [s.maths.id, s.algebra.id, s.errands.id])
    }

    func testStoredCycleIsTreatedAsTopLevel() {
        var a = TaskList(name: "A"), b = TaskList(name: "B")
        a.parentId = b.id; b.parentId = a.id
        let flat = TaskListTree.flattened([a, b])
        XCTAssertEqual(Set(flat.map(\.list.name)), ["A", "B"], "every list stays visible")
    }

    func testDeleteReparentsChildrenAndTasks() {
        let s = lists()
        var inMaths = TaskItem(title: "Past paper"); inMaths.listId = s.maths.id
        var inAlgebra = TaskItem(title: "Ex 3"); inAlgebra.listId = s.algebra.id
        let r = TaskListTree.delete(s.maths.id, lists: s.all, tasks: [inMaths, inAlgebra])
        XCTAssertTrue(r.lists.first { $0.id == s.maths.id }!.isDeleted)
        XCTAssertEqual(r.lists.first { $0.id == s.algebra.id }?.parentId, s.uni.id)
        XCTAssertEqual(r.tasks[0].listId, s.uni.id, "tasks move to the parent list")
        XCTAssertEqual(r.tasks[1].listId, s.algebra.id)
        XCTAssertEqual(TaskListTree.flattened(r.lists).map(\.list.name), ["Uni", "Algebra", "Errands"])
        // Deleting a top-level list sends its children and tasks to the top level / Inbox.
        let r2 = TaskListTree.delete(s.uni.id, lists: r.lists, tasks: r.tasks)
        XCTAssertNil(r2.lists.first { $0.id == s.algebra.id }?.parentId)
        XCTAssertNil(r2.tasks[0].listId)
    }

    func testMoveAmongSiblings() {
        let s = lists()
        let moved = TaskListTree.move(s.errands.id, by: -1, in: s.all)
        XCTAssertEqual(TaskListTree.children(of: nil, in: moved).map(\.name), ["Errands", "Uni"])
    }
}

private final class FakeEventCalendar: CalendarService, @unchecked Sendable {
    var access: AccessState = .granted
    var created: [EventDraft] = []
    var mirror = false
    var live = [String: EventDraft]()
    func removeConfirmation(id: String, calendarId: String, marker: UUID) throws {
        guard let event = live[id] else { return }
        guard event.calendarId == calendarId, calendarId == "dobear",
              event.confirmationMarker == marker else { throw EventDraftError.readOnly }
        live.removeValue(forKey: id)
    }
    func calendarAccess() -> AccessState { access }
    func requestCalendarAccess() async -> Bool { true }
    func calendars() -> [CalendarInfo] { [] }
    func ensureDoBearCalendar(existingId: String?) throws -> String { "dobear" }
    func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] { [] }
    func upsertMirror(of block: Block, calendarId: String) throws -> String { mirror = true; return "m" }
    func deleteMirror(eventId: String) throws { mirror = false }
    func onChange(_ handler: @escaping @Sendable () -> Void) {}
    func createEvent(_ draft: EventDraft) throws -> String {
        created.append(draft)
        let id = "ev\(created.count)/\(draft.start.timeIntervalSince1970)"
        live[id] = draft
        return id
    }
    var updated: [(String, EventDraft)] = []
    var deleted: [String] = []
    func updateEvent(id: String, draft: EventDraft) throws -> String {
        updated.append((id, draft))
        return "ev1/\(draft.start.timeIntervalSince1970)"
    }
    func deleteEvent(id: String) throws { deleted.append(id) }
}

/// A service that only implements the original protocol: `createEvent` falls back to the default.
private final class LegacyCalendar: CalendarService, @unchecked Sendable {
    func calendarAccess() -> AccessState { .granted }
    func requestCalendarAccess() async -> Bool { true }
    func calendars() -> [CalendarInfo] { [] }
    func ensureDoBearCalendar(existingId: String?) throws -> String { "" }
    func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] { [] }
    func upsertMirror(of block: Block, calendarId: String) throws -> String { "" }
    func deleteMirror(eventId: String) throws {}
    func onChange(_ handler: @escaping @Sendable () -> Void) {}
}

final class EventCreationTests: XCTestCase {
    let cals = [
        CalendarInfo(id: "holidays", title: "Holidays", sourceTitle: "iCloud", colorHex: "#FF0000", isWritable: false),
        CalendarInfo(id: "work", title: "Work", sourceTitle: "iCloud", colorHex: "#00FF00", isWritable: true),
        CalendarInfo(id: "dobear", title: "DoBear", sourceTitle: "iCloud", colorHex: "#0000FF", isWritable: true),
    ]
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testDefaultCalendarPrefersDoBear() {
        XCTAssertEqual(EventCreation.defaultCalendarId(cals, doBearId: "dobear"), "dobear")
        XCTAssertEqual(EventCreation.defaultCalendarId(cals, doBearId: nil), "dobear")
        XCTAssertEqual(EventCreation.defaultCalendarId(Array(cals.prefix(2)), doBearId: "gone"), "work")
        XCTAssertNil(EventCreation.defaultCalendarId(Array(cals.prefix(1)), doBearId: nil))
    }

    func testCreateWritesThroughServiceAndReturnsVisibleEvent() throws {
        let fake = FakeEventCalendar()
        let d = EventDraft(title: "  Mock interview with Robin ", start: start, end: start + 3600, calendarId: "work", location: " Library ", notes: "")
        let e = try EventCreation.create(d, service: fake, calendars: cals, calendar: cal)
        XCTAssertEqual(fake.created.count, 1)
        XCTAssertEqual(fake.created[0].title, "Mock interview with Robin")
        XCTAssertEqual(fake.created[0].location, "Library")
        XCTAssertNil(fake.created[0].notes)
        XCTAssertEqual(e.title, "Mock interview with Robin")
        XCTAssertEqual(e.calendarTitle, "Work")
        XCTAssertEqual(e.id, "ev1/\(start.timeIntervalSince1970)")
        XCTAssertFalse(e.isPrivate)
    }

    func testAllDaySnapsToWholeDays() throws {
        let fake = FakeEventCalendar()
        let d = EventDraft(title: "Trip", start: start + 5000, end: start + 5000, isAllDay: true, calendarId: "dobear")
        let e = try EventCreation.create(d, service: fake, calendars: cals, calendar: cal)
        XCTAssertEqual(e.start, cal.startOfDay(for: start + 5000))
        XCTAssertEqual(e.end.timeIntervalSince(e.start), 86_400)
        XCTAssertTrue(e.isAllDay)
    }

    func testValidation() {
        let fake = FakeEventCalendar()
        XCTAssertThrowsError(try EventCreation.create(EventDraft(title: " ", start: start, end: start + 60, calendarId: "work"), service: fake, calendars: cals)) {
            XCTAssertEqual($0 as? EventDraftError, .emptyTitle)
        }
        XCTAssertThrowsError(try EventCreation.create(EventDraft(title: "A", start: start, end: start, calendarId: "work"), service: fake, calendars: cals)) {
            XCTAssertEqual($0 as? EventDraftError, .invalidRange)
        }
        XCTAssertThrowsError(try EventCreation.create(EventDraft(title: "A", start: start, end: start + 60, calendarId: "holidays"), service: fake, calendars: cals)) {
            XCTAssertEqual($0 as? EventDraftError, .noCalendar)
        }
        fake.access = .denied
        XCTAssertThrowsError(try EventCreation.create(EventDraft(title: "A", start: start, end: start + 60, calendarId: "work"), service: fake, calendars: cals)) {
            XCTAssertEqual($0 as? EventDraftError, .noAccess)
        }
        XCTAssertTrue(fake.created.isEmpty)
    }

    func testLegacyServiceThrowsUnsupported() {
        XCTAssertThrowsError(try EventCreation.create(EventDraft(title: "A", start: start, end: start + 60, calendarId: "work"),
                                                      service: LegacyCalendar(), calendars: cals)) {
            XCTAssertEqual($0 as? EventDraftError, .unsupported)
        }
    }

    func testUserEventMarker() {
        let e = ExternalEvent(id: "x", calendarId: "dobear", calendarTitle: "DoBear", title: "A", start: start, end: start + 60,
                              isAllDay: false, isPrivate: false, url: ExternalEvent.userEventMarker())
        XCTAssertTrue(e.isDoBearUserEvent)
        var mirror = e; mirror.url = URL(string: "dobear://block/\(UUID().uuidString)")
        XCTAssertFalse(mirror.isDoBearUserEvent)
    }
}

final class EventEditingTests: XCTestCase {
    let cals = [
        CalendarInfo(id: "holidays", title: "Holidays", sourceTitle: "iCloud", colorHex: "#FF0000", isWritable: false),
        CalendarInfo(id: "work", title: "Work", sourceTitle: "iCloud", colorHex: "#00FF00", isWritable: true),
        CalendarInfo(id: "dobear", title: "DoBear", sourceTitle: "iCloud", colorHex: "#0000FF", isWritable: true),
    ]
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func event(_ calendarId: String = "dobear", editable: Bool = true, allDay: Bool = false, days: Int = 1) -> ExternalEvent {
        let s = allDay ? cal.startOfDay(for: start) : start
        let e = allDay ? cal.date(byAdding: .day, value: days, to: s)! : start.addingTimeInterval(3600)
        return ExternalEvent(id: "ev1/\(s.timeIntervalSince1970)", calendarId: calendarId, calendarTitle: "DoBear", title: "Gym",
                             start: s, end: e, isAllDay: allDay, isPrivate: false, location: "Hall", url: ExternalEvent.userEventMarker(),
                             notes: "Legs", isEditable: editable)
    }

    func testDraftFromEventPrefillsEveryField() {
        let d = EventCreation.draft(from: event(), calendar: cal)
        XCTAssertEqual(d, EventDraft(title: "Gym", start: start, end: start.addingTimeInterval(3600), calendarId: "dobear", location: "Hall", notes: "Legs"))
    }

    func testAllDayDraftShowsLastDayAndRoundTrips() {
        let e = event(allDay: true, days: 3)
        let d = EventCreation.draft(from: e, calendar: cal)
        XCTAssertEqual(d.end, cal.date(byAdding: .day, value: 2, to: e.start))
        XCTAssertEqual(try EventCreation.normalized(d, calendar: cal).end, e.end)
    }

    func testUpdateMapsDraftToServiceAndReturnsUpdatedEvent() throws {
        let svc = FakeEventCalendar()
        let original = event()
        var draft = EventCreation.draft(from: original, calendar: cal)
        draft.title = "  Gym (legs) "; draft.calendarId = "work"; draft.notes = "  "
        draft.start = start.addingTimeInterval(1800); draft.end = start.addingTimeInterval(5400)
        let updated = try EventCreation.update(original, with: draft, service: svc, calendars: cals, calendar: cal)
        XCTAssertEqual(svc.updated.count, 1)
        XCTAssertEqual(svc.updated[0].0, original.id)
        XCTAssertEqual(svc.updated[0].1.title, "Gym (legs)")
        XCTAssertNil(svc.updated[0].1.notes)
        XCTAssertEqual(updated.id, "ev1/\(draft.start.timeIntervalSince1970)")
        XCTAssertEqual(updated.calendarId, "work")
        XCTAssertEqual(updated.calendarTitle, "Work")
        XCTAssertEqual(updated.start, draft.start)
        XCTAssertEqual(updated.location, "Hall")
        XCTAssertTrue(updated.isEditable)
    }

    func testUpdateRejectsReadOnlyAndInvalid() {
        let svc = FakeEventCalendar()
        let ro = event("holidays", editable: false)
        XCTAssertThrowsError(try EventCreation.update(ro, with: EventCreation.draft(from: ro), service: svc, calendars: cals)) {
            XCTAssertEqual($0 as? EventDraftError, .readOnly)
        }
        var d = EventCreation.draft(from: event(), calendar: cal)
        d.calendarId = "holidays"
        XCTAssertThrowsError(try EventCreation.update(event(), with: d, service: svc, calendars: cals, calendar: cal)) {
            XCTAssertEqual($0 as? EventDraftError, .noCalendar)
        }
        d = EventCreation.draft(from: event(), calendar: cal); d.end = d.start
        XCTAssertThrowsError(try EventCreation.update(event(), with: d, service: svc, calendars: cals, calendar: cal))
        var mirror = event(); mirror.url = URL(string: "dobear://block/\(UUID().uuidString)")
        XCTAssertThrowsError(try EventCreation.update(mirror, with: d, service: svc, calendars: cals))
        XCTAssertTrue(svc.updated.isEmpty)
    }

    func testDeleteOnlyEditable() throws {
        let svc = FakeEventCalendar()
        XCTAssertThrowsError(try EventCreation.delete(event("holidays", editable: false), service: svc))
        try EventCreation.delete(event(), service: svc)
        XCTAssertEqual(svc.deleted, [event().id])
    }

    func testLegacyServiceUnsupported() {
        XCTAssertThrowsError(try LegacyCalendar().updateEvent(id: "x", draft: EventCreation.draft(from: event()))) {
            XCTAssertEqual($0 as? EventDraftError, .unsupported)
        }
        XCTAssertThrowsError(try LegacyCalendar().deleteEvent(id: "x"))
    }

    /// Mirror reconcile only deletes ids taken from blocks; user events in the DoBear calendar are never in the diff.
    func testMirrorDiffNeverTargetsNonBlockEvents() {
        let b = Block(title: "Deep work", kind: .task, start: start, end: start.addingTimeInterval(3600), calendarEventId: "mirror-1")
        var gone = b; gone.deletedAt = start
        let diff = BlockMirror.changes(from: [b], to: [gone])
        XCTAssertEqual(diff.deletes, ["mirror-1"])
        XCTAssertTrue(BlockMirror.changes(from: [], to: []).deletes.isEmpty)
    }

    /// Calendar.app events in the DoBear calendar (no marker, or a user URL) show; only block mirrors hide.
    func testHidingBlockMirrorsKeepsUserEvents() {
        func ev(_ id: String, url: URL?, ekId: String?) -> ExternalEvent {
            ExternalEvent(id: id, calendarId: "dobear", calendarTitle: "DoBear", title: id, start: start, end: start + 3600,
                          isAllDay: false, isPrivate: false, url: url, isEditable: true, eventIdentifier: ekId)
        }
        let blockId = UUID()
        let all = [
            ev("byURL", url: URL(string: "dobear://block/\(blockId.uuidString)"), ekId: "x1"),
            ev("byId", url: nil, ekId: "mirror-1"),
            ev("calendarApp", url: nil, ekId: "user-1"),
            ev("userURL", url: URL(string: "https://zoom.us/j/1"), ekId: "user-2"),
            ev("marked", url: ExternalEvent.userEventMarker(), ekId: "user-3"),
            ev("noEkId", url: nil, ekId: nil),
        ]
        let blocks = [Block(title: "Deep work", kind: .task, start: start, end: start + 3600, calendarEventId: "mirror-1"),
                      Block(title: "No mirror", kind: .task, start: start, end: start + 3600)]
        XCTAssertEqual(blocks.mirrorEventIds, ["mirror-1"])
        XCTAssertEqual(all.hidingBlockMirrors(blocks.mirrorEventIds).map(\.id), ["calendarApp", "userURL", "marked", "noEkId"])
        XCTAssertEqual(all.hidingBlockMirrors([]).map(\.id), ["byId", "calendarApp", "userURL", "marked", "noEkId"])
    }

    /// An unmarked all-day Calendar.app event in the DoBear calendar is shown and editable.
    func testUnmarkedAllDayDoBearEventShows() {
        let e = ExternalEvent(id: "bday/1", calendarId: "dobear", calendarTitle: "DoBear", title: "Cabin weekend - Sam Birthday",
                              start: start, end: start + 86400, isAllDay: true, isPrivate: false, isEditable: true, eventIdentifier: "u")
        XCTAssertEqual([e].hidingBlockMirrors(["m"]), [e])
    }

    func testRetimeKeepsFieldsAndRejectsAllDay() throws {
        let svc = FakeEventCalendar()
        let moved = try EventCreation.retime(event(), start: start + 900, end: start + 4500, service: svc, calendars: cals, calendar: cal)
        XCTAssertEqual(svc.updated.count, 1)
        XCTAssertEqual(svc.updated[0].1, EventDraft(title: "Gym", start: start + 900, end: start + 4500, calendarId: "dobear", location: "Hall", notes: "Legs"))
        XCTAssertEqual(moved.start, start + 900)
        XCTAssertThrowsError(try EventCreation.retime(event(allDay: true), start: start, end: start + 60, service: svc, calendars: cals, calendar: cal))
        XCTAssertThrowsError(try EventCreation.retime(event("holidays", editable: false), start: start + 60, end: start + 120, service: svc, calendars: cals))
    }

    func testAllDayCoversEachDayOfMultiDayEvent() {
        let d0 = cal.startOfDay(for: start)
        let e = ExternalEvent(id: "trip/1", calendarId: "dobear", calendarTitle: "DoBear", title: "Trip", start: d0,
                              end: d0 + 2 * 86400, isAllDay: true, isPrivate: false)
        let timed = ExternalEvent(id: "t/1", calendarId: "work", calendarTitle: "Work", title: "Call", start: d0 + 3600,
                                  end: d0 + 7200, isAllDay: false, isPrivate: false)
        XCTAssertEqual([e, timed].allDay(on: d0, calendar: cal).map(\.id), ["trip/1"])
        XCTAssertEqual([e].allDay(on: d0 + 86400 + 50, calendar: cal).count, 1)
        XCTAssertTrue([e].allDay(on: d0 + 2 * 86400, calendar: cal).isEmpty)
        XCTAssertTrue([e].allDay(on: d0 - 86400, calendar: cal).isEmpty)
    }
}

final class ConfirmationTests: XCTestCase {
    @MainActor func testConfirmUndoRedo() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = DataStore(fileURL: folder.appending(path: "store.json"))
        let service = FakeEventCalendar()
        var hold = HoldRules.make(DateInterval(start: Date(), duration: 1800), note: "Lunch")
        hold.calendarEventId = "m"
        service.mirror = true
        store.mutate(undoable: false) {
            $0.settings.doBearCalendarId = "dobear"
            $0.blocks.append(hold)
        }
        var base = store.data.blocks
        func sync() {
            let result = BlockMirror.apply(BlockMirror.changes(from: base, to: store.data.blocks),
                                           service: service, calendarId: "dobear")
            XCTAssertTrue(result.errors.isEmpty)
            if let id = result.eventIds[hold.id] {
                store.mutate(undoable: false) { $0.blocks[0].calendarEventId = id }
            }
            base = store.data.blocks
        }
        let info = CalendarInfo(id: "dobear", title: "DoBear", sourceTitle: "Local", colorHex: "#000000", isWritable: true)
        let event = try store.confirmHold(hold.id, service: service, calendars: [info])
        sync()
        XCTAssertFalse(service.mirror)
        XCTAssertTrue(store.blocks.isEmpty)
        XCTAssertEqual(service.live[event.id]?.title, "Lunch")
        service.live["another"] = EventDraft(title: "Lunch", start: hold.start, end: hold.end, calendarId: info.id)
        XCTAssertNil(store.undo())
        sync()
        XCTAssertTrue(service.mirror)
        XCTAssertEqual(store.blocks.first?.id, hold.id)
        XCTAssertEqual(Array(service.live.keys), ["another"])
        XCTAssertNil(store.redo())
        sync()
        XCTAssertFalse(service.mirror)
        XCTAssertTrue(store.blocks.isEmpty)
        let recreated = try XCTUnwrap(service.live.keys.first { $0 != "another" })
        XCTAssertNotEqual(recreated, event.id)
        XCTAssertEqual(service.live.count, 2)
        service.live[recreated]?.calendarId = "other"
        XCTAssertNotNil(store.undo())
        XCTAssertEqual(service.live.count, 2)
        XCTAssertTrue(store.blocks.isEmpty)
        service.live.removeValue(forKey: recreated)
        XCTAssertNil(store.undo())
        sync()
        XCTAssertTrue(service.mirror)
        XCTAssertEqual(store.blocks.first?.id, hold.id)
        XCTAssertEqual(Array(service.live.keys), ["another"])
        XCTAssertNil(store.redo())
        sync()
        XCTAssertNil(store.undo())
        sync()
        XCTAssertEqual(Array(service.live.keys), ["another"])
    }
}

extension NestedListTests {
    func testDeepListMenusAndMoveChecksStayResponsive() {
        var lists = [TaskList(name: "Root")]
        for i in 1..<160 {
            lists.append(TaskList(name: String(i), parentId: lists.last?.id))
        }
        let start = ContinuousClock.now
        let rows = TaskListTree.flattened(lists)
        XCTAssertEqual(rows.map(\.depth), Array(lists.indices))
        XCTAssertFalse(TaskListTree.canNest(lists[0].id, under: lists[159].id, in: lists))
        XCTAssertLessThan(start.duration(to: .now), .seconds(2))
    }
}
