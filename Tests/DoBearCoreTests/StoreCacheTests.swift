import XCTest
@testable import DoBearCore

/// Round 6: the DataStore's derived caches must be invalidated by every kind of `data` change.
@MainActor
final class StoreCacheTests: XCTestCase {
    private func makeStore() -> DataStore {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-cache-\(UUID().uuidString).json")
        return DataStore(fileURL: url)
    }
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func at(_ h: Double) -> Date { t0.addingTimeInterval(h * 3600) }

    func testListsReflectUpsertDeleteUndo() {
        let store = makeStore()
        let task = TaskItem(title: "A")
        XCTAssertTrue(store.tasks.isEmpty)               // warm the cache
        store.upsert(task, in: \.tasks)
        XCTAssertEqual(store.tasks.map(\.id), [task.id])
        XCTAssertEqual(store.task(task.id)?.title, "A")
        var renamed = task; renamed.title = "B"
        store.upsert(renamed, in: \.tasks)
        XCTAssertEqual(store.task(task.id)?.title, "B")
        store.delete(task.id, in: \.tasks)
        XCTAssertTrue(store.tasks.isEmpty)
        XCTAssertNotNil(store.task(task.id), "id lookup still sees tombstones, as before")
        store.undo()
        XCTAssertEqual(store.tasks.map(\.title), ["B"])
    }

    func testRevisionBumpsOnEveryChange() {
        let store = makeStore()
        let r0 = store.revision
        store.upsert(Goal(title: "G"), in: \.goals)
        XCTAssertGreaterThan(store.revision, r0)
        let r1 = store.revision
        store.undo()
        XCTAssertGreaterThan(store.revision, r1)
        let r2 = store.revision
        store.updateSettings { _ in }                    // no-op must not bump
        XCTAssertEqual(store.revision, r2)
    }

    func testGoalCacheHonoursArchive() {
        let store = makeStore()
        var goal = Goal(title: "G")
        store.upsert(goal, in: \.goals)
        XCTAssertEqual(store.goals.count, 1)
        goal.archived = true
        store.upsert(goal, in: \.goals)
        XCTAssertTrue(store.goals.isEmpty)
        XCTAssertEqual(store.goal(goal.id)?.archived, true)
    }

    func testBlocksInIntervalMatchesLinearFilter() {
        let store = makeStore()
        // A long block that starts well before the query window must still be found.
        let blocks = [
            Block(title: "long", start: at(0), end: at(10)),
            Block(title: "a", start: at(1), end: at(2)),
            Block(title: "b", start: at(5), end: at(6)),
            Block(title: "c", start: at(8), end: at(9)),
            Block(title: "edge", start: at(6), end: at(7)),
        ]
        for b in blocks { store.upsert(b, in: \.blocks) }
        let windows = [DateInterval(start: at(4), end: at(6)), DateInterval(start: at(6), end: at(8)),
                       DateInterval(start: at(11), end: at(12)), DateInterval(start: at(-5), end: at(30))]
        for w in windows {
            let expected = Set(store.blocks.filter { $0.end > w.start && $0.start < w.end }.map(\.title))
            XCTAssertEqual(Set(store.blocks(in: w).map(\.title)), expected, "\(w)")
        }
        // Moving a block invalidates the sorted cache.
        var moved = blocks[2]; moved.start = at(20); moved.end = at(21)
        store.apply(ChangeSet(source: .user, title: "m", ops: [ChangeOp(kind: .move, before: blocks[2], after: moved, reason: "")]))
        XCTAssertFalse(store.blocks(in: windows[0]).contains { $0.id == moved.id })
        XCTAssertTrue(store.blocks(in: DateInterval(start: at(19), end: at(22))).contains { $0.id == moved.id })
        XCTAssertEqual(store.block(moved.id)?.start, at(20))
        store.delete(moved.id, in: \.blocks)
        XCTAssertNil(store.block(moved.id))
        XCTAssertTrue(store.blocks(in: DateInterval(start: at(19), end: at(22))).isEmpty)
    }

    func testEraseClearsCaches() {
        let store = makeStore()
        store.upsert(Block(title: "x", start: at(0), end: at(1)), in: \.blocks)
        XCTAssertEqual(store.blocks.count, 1)
        store.eraseAll()
        XCTAssertTrue(store.blocks.isEmpty)
        XCTAssertTrue(store.blocks(in: DateInterval(start: at(-1), end: at(2))).isEmpty)
    }

    func testBackgroundSaveRoundTrips() throws {
        let store = makeStore()
        store.upsert(TaskItem(title: "persist me"), in: \.tasks)
        store.flushPendingSaves()
        let reloaded = DataStore(fileURL: store.fileURL)
        XCTAssertEqual(reloaded.tasks.map(\.title), ["persist me"])
    }
}
