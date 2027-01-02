import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Replan → propose → accept (the path `AppEnvironment.accept` runs) on a sample evening schedule.
@MainActor final class ReplanAcceptTests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Asia/Kolkata")!; c.firstWeekday = 2; return c }()
    func ist(_ day: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: day, hour: h, minute: m))! }

    /// The accept path: per-op check against live blocks and the planner's (visible) events, then `DataStore.apply`.
    func accept(_ store: DataStore, only ids: Set<UUID>?, events: [ExternalEvent]) -> ChangeSetAcceptance.Result {
        let cs = BlockLength.enforce(store.pendingChangeSet!, tasks: store.data.tasks)
        let r = ChangeSetAcceptance.evaluate(cs.ops.filter { ids?.contains($0.id) ?? true }, source: cs.source, blocks: store.blocks, events: events)
        store.apply(cs, only: r.acceptedIds)
        return r
    }

    func sampleStore() -> (DataStore, PlanningInput, PlanningInput) {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("replan-accept-\(UUID()).json")
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        var prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 660, endMinute: 60))
        prefs.bufferMinutes = 10; prefs.freezeHorizonMinutes = 30; prefs.minChunkMinutes = 25
        func item(_ title: String, _ a: Date, _ b: Date) -> (TaskItem, Block) {
            let t = TaskItem(title: title, estimateMinutes: Int(b.timeIntervalSince(a) / 60))
            var bl = Block(title: title, taskId: t.id, kind: .task, start: a, end: b)
            bl.calendarEventId = "EK:\(title)"
            return (t, bl)
        }
        let items = [item("Newsletter Post", ist(26, 16), ist(26, 16, 5)), item("Music", ist(26, 17, 45), ist(26, 19, 45)),
                     item("Workout", ist(26, 21), ist(26, 22)), item("Garden", ist(26, 21, 30), ist(26, 23, 30))]
        store.mutate { d in d.tasks = items.map(\.0); d.blocks = items.map(\.1); d.settings.planner = prefs }
        let now = ist(26, 20, 21)
        let workDay = prefs.workDay(for: prefs.anchorDay(containing: now, calendar: cal), calendar: cal)
        let day = PlanningInput(interval: workDay, now: now, calendar: cal, preferences: prefs, tasks: store.tasks, blocks: store.blocks)
        var week = day; week.interval = cal.dateInterval(of: .weekOfYear, for: now)!
        return (store, day, week)
    }

    func testKeepAllMovesTheBlocksEvenAfterTheMirrorWroteBack() throws {
        let (store, day, week) = sampleStore()
        store.propose(Planner.replanWeek(day: day, week: week).changeSet)
        let moves = store.pendingChangeSet!.ops.filter { $0.kind == .move }
        XCTAssertGreaterThanOrEqual(moves.count, 3)
        // The calendar mirror touches the blocks between propose and Keep (event ids, updatedAt).
        store.mutate(undoable: false) { d in for i in d.blocks.indices { d.blocks[i].calendarEventId! += "-v2"; d.blocks[i].updatedAt = Date() } }
        let r = accept(store, only: nil, events: [])
        XCTAssertTrue(r.skipped.isEmpty)
        for op in moves { XCTAssertEqual(store.block(op.before!.id)?.start, op.after!.start, op.before!.title) }
        XCTAssertNil(store.pendingChangeSet)
    }

    func testReviewKeepsOnlyTickedOps() throws {
        let (store, day, week) = sampleStore()
        store.propose(Planner.replanWeek(day: day, week: week).changeSet)
        let ops = store.pendingChangeSet!.ops
        // Garden (which clashed with Workout) moves out; tick only that one.
        let garden = try XCTUnwrap(ops.first { $0.before?.title == "Garden" })
        let r = accept(store, only: [garden.id], events: [])
        XCTAssertEqual(r.acceptedIds, [garden.id])
        XCTAssertEqual(store.block(garden.before!.id)?.start, garden.after!.start)
        for op in ops where op.id != garden.id {
            if let b = op.before { XCTAssertEqual(store.block(b.id)?.start, b.start, "unticked \(b.title) stays") }
            if let a = op.after, op.kind == .add { XCTAssertNil(store.block(a.id)) }
        }
    }

    func testAClashSkipsOneOpAndKeepsTheRest() throws {
        let (store, day, week) = sampleStore()
        store.propose(Planner.replanWeek(day: day, week: week).changeSet)
        let ops = store.pendingChangeSet!.ops.filter { $0.kind == .move }
        // An op no other op depends on (its slot frees nothing another op moves into).
        func overlaps(_ a: Block, _ b: Block) -> Bool { a.start < b.end && b.start < a.end }
        let free = try XCTUnwrap(ops.last { op in !ops.contains { o in o.id != op.id && overlaps(o.after!, op.before!) } })
        let target = free.after!
        let clash = ExternalEvent(id: "x", calendarId: "c", calendarTitle: "", title: "New meeting",
                                  start: target.start, end: target.start.addingTimeInterval(600), isAllDay: false, isPrivate: false)
        let r = accept(store, only: nil, events: [clash])
        XCTAssertEqual(r.skipped.map(\.op.id), [free.id])
        XCTAssertEqual(r.notice, "1 change skipped: time taken")
        XCTAssertEqual(store.block(free.before!.id)?.start, free.before!.start)
        for op in ops where op.id != free.id { XCTAssertEqual(store.block(op.before!.id)?.start, op.after!.start) }
    }

    /// Ticking an op whose slot an unticked op was meant to free is skipped with a notice, not applied on top.
    func testTickedOpIntoAnUntickedVacatedSlotIsSkipped() throws {
        let (store, day, week) = sampleStore()
        store.propose(Planner.replanWeek(day: day, week: week).changeSet)
        let ops = store.pendingChangeSet!.ops
        let garden = try XCTUnwrap(ops.first { $0.before?.title == "Garden" })
        let dependent = try XCTUnwrap(ops.first { $0.id != garden.id && $0.after!.start < garden.before!.end && garden.before!.start < $0.after!.end })
        let r = accept(store, only: [dependent.id], events: [])
        XCTAssertTrue(r.accepted.isEmpty); XCTAssertEqual(r.notice, "1 change skipped: time taken")
        XCTAssertEqual(store.block(dependent.before!.id)?.start, dependent.before!.start)
    }

    /// Optional: the owner's real store (a copy) when DOBEAR_STORE / DOBEAR_NOW are set.
    func testStoreCopy() throws {
        let copy = try storeTempCopy()
        defer { try? FileManager.default.removeItem(at: copy.dir) }
        let store = DataStore(fileURL: copy.file)
        let now = ISO8601DateFormatter().date(from: ProcessInfo.processInfo.environment["DOBEAR_NOW"] ?? "2026-11-26T14:51:00Z")!
        func input(_ r: DateInterval) -> PlanningInput {
            var p = PlanningInput(interval: r, now: now, calendar: cal, preferences: store.settings.planner, tasks: store.tasks,
                                  goals: store.data.goals, blocks: store.blocks, events: [], sessions: store.sessions)
            p.milestones = store.data.milestones; p.habits = store.habits; return p
        }
        let prefs = store.settings.planner
        let wd = prefs.workDay(for: prefs.anchorDay(containing: now, calendar: cal), calendar: cal)
        store.propose(Planner.replanWeek(day: input(wd), week: input(cal.dateInterval(of: .weekOfYear, for: now)!)).changeSet)
        let ops = store.pendingChangeSet!.ops
        let r = accept(store, only: nil, events: [])
        XCTAssertTrue(r.skipped.isEmpty)
        for op in ops where op.kind == .move { XCTAssertEqual(store.block(op.before!.id)?.start, op.after!.start) }
    }
}

/// Optional real-store tests open a temp copy of `DOBEAR_STORE` (migrations, backups and saves land there, never on the
/// given file), as RealStoreUpgradeTests does. Returns the temp folder (remove it when done) and the copied file.
func storeTempCopy() throws -> (dir: URL, file: URL) {
    guard let path = ProcessInfo.processInfo.environment["DOBEAR_STORE"] else { throw XCTSkip("set DOBEAR_STORE to a copy of store.json") }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-replan-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let file = dir.appendingPathComponent("store.json")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file)
    return (dir, file)
}

extension ReplanAcceptTests {
    func testKeepUndoAndRepeatOvernightReplan() {
        let (store, day, week) = sampleStore()
        let original = store.blocks
        var kept = [UUID: Date]()
        for pass in 0..<2 {
            var today = day, range = week
            today.blocks = store.blocks
            range.blocks = store.blocks
            let plan = Planner.replanWeek(day: today, week: range).changeSet
            XCTAssertFalse(plan.ops.isEmpty)
            store.propose(plan)
            XCTAssertEqual(accept(store, only: nil, events: []).acceptedIds.count, plan.ops.count)
            XCTAssertEqual(store.blocks.count, original.count)
            for b in original {
                XCTAssertEqual(store.blocks.first { $0.id == b.id }?.duration, b.duration)
            }
            let starts = Dictionary(uniqueKeysWithValues: store.blocks.map { ($0.id, $0.start) })
            if pass == 0 {
                kept = starts
                store.undo()
                XCTAssertEqual(store.blocks.map(\.start), original.map(\.start))
            } else {
                XCTAssertEqual(starts, kept)
                today.blocks = store.blocks
                range.blocks = store.blocks
                XCTAssertTrue(Planner.replanWeek(day: today, week: range).changeSet.ops.isEmpty)
            }
        }
    }
}
