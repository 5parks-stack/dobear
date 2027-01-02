import XCTest
@testable import DoBearCore

/// Round 6 scripted benchmark: the access pattern of one Week render (7 day columns × blocks(in:) + a goal
/// lookup per block + header load bars), old linear implementation vs the cached store. Prints timings
/// Asserts only that results match and the cached path isn't slower.
@MainActor
final class StoreBenchmarkTests: XCTestCase {
    func testWeekRenderAccessPattern() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-bench-\(UUID().uuidString).json")
        let store = DataStore(fileURL: url)
        let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let goals = (0..<12).map { Goal(title: "G\($0)", colorIndex: $0 % 8) }
        // ~1 year of history: 5,000 blocks, 2,000 tasks.
        store.mutate(undoable: false) { d in
            d.goals = goals
            d.tasks = (0..<2000).map { TaskItem(title: "T\($0)", goalId: goals[$0 % goals.count].id) }
            d.blocks = (0..<5000).map { i in
                let s = t0.addingTimeInterval(Double(i) * 6300)
                return Block(title: "B\(i)", goalId: goals[i % goals.count].id, start: s, end: s.addingTimeInterval(3600))
            }
        }
        let weekStart = t0.addingTimeInterval(86400 * 200)
        let days = (0..<7).map { DateInterval(start: weekStart.addingTimeInterval(Double($0) * 86400), duration: 86400) }
        let frames = 120  // one second of 120 Hz body passes

        // Old implementation, inlined: filter tombstones, then filter the interval, then linear goal lookups.
        func oldPass() -> Int {
            var n = 0
            for day in days {
                let live = store.data.blocks.filter { !$0.isDeleted }
                let visible = live.filter { $0.end > day.start && $0.start < day.end }
                for b in visible { n += store.data.goals.first { $0.id == b.goalId }?.colorIndex ?? 7 }
                n += store.data.blocks.filter { !$0.isDeleted }.filter { $0.end > day.start && $0.start < day.end }.count
            }
            return n
        }
        func newPass() -> Int {
            var n = 0
            for day in days {
                let visible = store.blocks(in: day)
                for b in visible { n += store.goal(b.goalId)?.colorIndex ?? 7 }
                n += store.blocks(in: day).count
            }
            return n
        }
        XCTAssertEqual(oldPass(), newPass())

        let a = CFAbsoluteTimeGetCurrent()
        for _ in 0..<frames { _ = oldPass() }
        let old = (CFAbsoluteTimeGetCurrent() - a) / Double(frames) * 1000
        let b = CFAbsoluteTimeGetCurrent()
        for _ in 0..<frames { _ = newPass() }
        let new = (CFAbsoluteTimeGetCurrent() - b) / Double(frames) * 1000
        // First access after a mutation pays one rebuild (sort + index).
        store.mutate(undoable: false) { $0.blocks[0].title = "x" }
        let c = CFAbsoluteTimeGetCurrent()
        _ = newPass()
        let cold = (CFAbsoluteTimeGetCurrent() - c) * 1000
        print(String(format: "PERF week-render store access: old=%.3fms/frame cached=%.3fms/frame cold-after-mutate=%.3fms", old, new, cold))
        XCTAssertLessThan(new, old)
    }
}
