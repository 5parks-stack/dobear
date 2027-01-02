import XCTest
@testable import DoBearCore

/// Scale benchmark for a heavy user (about three years of use): the per-edit cost of `mutate`, the first
/// calendar query after an edit, and the save/load cost of the JSON store. Prints `PERF heavy …` lines
/// Asserts only correctness, never timings.
@MainActor
final class HeavyStoreBenchmarkTests: XCTestCase {
    static func heavyData(now: Date) -> AppData {
        var d = AppData()
        let goals = (0..<40).map { Goal(title: "Goal \($0)", colorIndex: $0 % 8) }
        d.goals = goals
        d.tasks = (0..<20_000).map { i in
            var t = TaskItem(title: "Task \(i) with a realistic title", goalId: goals[i % goals.count].id,
                             notes: i % 5 == 0 ? String(repeating: "note ", count: 30) : "")
            if i % 3 != 0 { t.completedAt = now.addingTimeInterval(-Double(i) * 3000) }
            return t
        }
        d.blocks = (0..<30_000).map { i in
            let s = now.addingTimeInterval(-Double(30_000 - i) * 3200)
            return Block(title: "Block \(i)", taskId: d.tasks[i % d.tasks.count].id, goalId: goals[i % goals.count].id,
                         start: s, end: s.addingTimeInterval(3000))
        }
        d.sessions = (0..<6_000).map { i in
            FocusSession(title: "Session \(i)", blockId: d.blocks[i * 5].id, start: d.blocks[i * 5].start, plannedMinutes: 50)
        }
        for s in d.sessions.prefix(3_000) {
            d.activity[s.id] = (0..<8).map { k in
                ActivitySpan(start: s.start.addingTimeInterval(Double(k) * 300), end: s.start.addingTimeInterval(Double(k + 1) * 300),
                             bundleId: "com.example.app\(k)", appName: "App \(k)", category: .onPlan)
            }
        }
        d.reflections = (0..<1_100).map { i in
            Reflection(kind: .note, date: now.addingTimeInterval(-Double(i) * 86400), text: String(repeating: "Journal words. ", count: 40))
        }
        return d
    }

    private func ms(_ body: () -> Void) -> Double {
        let a = CFAbsoluteTimeGetCurrent(); body(); return (CFAbsoluteTimeGetCurrent() - a) * 1000
    }

    func testHeavyStoreEditAndSaveCost() throws {
        let now = Date()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-heavy-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        store.mutate(undoable: false) { $0 = Self.heavyData(now: now) }
        store.flushPendingSaves()
        let week = DateInterval(start: now.addingTimeInterval(-7 * 86400), duration: 7 * 86400)
        _ = store.blocks(in: week); _ = store.tasks; _ = store.task(store.data.tasks[0].id)

        let rounds = 20
        // One keystroke in a task title: the commonest edit.
        let titleEdit = ms { for k in 0..<rounds { store.mutate { $0.tasks[k].title = "Edited \(k)" } } } / Double(rounds)
        // An edit that touches no tasks (a settings toggle, a journal entry).
        let otherEdit = ms { for k in 0..<rounds { store.mutate { $0.reflections[k].text = "Edited \(k)" } } } / Double(rounds)
        // First Week render queries after an edit: one that did not touch tasks or blocks, then a task edit.
        func query() { _ = store.blocks(in: week); _ = store.tasks; _ = store.goal(store.data.goals[0].id) }
        query()
        store.mutate { $0.reflections[0].text = "again" }
        let coldQuery = ms { query() }
        store.mutate { $0.tasks[0].title = "again" }
        let coldTaskQuery = ms { query() }
        XCTAssertEqual(store.data.tasks[3].title, "Edited 3")
        // Task edits still reach their blocks.
        let linked = store.data.blocks.first { $0.taskId == store.data.tasks[3].id }
        XCTAssertEqual(linked?.title, "Edited 3")

        // Launch: load and repair the saved store.
        store.flushPendingSaves()
        var loaded: DataStore?
        let load = ms { loaded = DataStore(fileURL: url, buildTag: nil) }
        XCTAssertEqual(loaded?.data.tasks.count, store.data.tasks.count)
        var bytes = Data()
        let encode = ms { bytes = try! DataStore.encoder.encode(store.data) }
        let decode = ms { _ = try! DataStore.decoder.decode(AppData.self, from: bytes) }
        print(String(format: "PERF heavy store: tasks=%d blocks=%d size=%.1fMB mutate(task title)=%.2fms mutate(other)=%.2fms first-query-after-edit=%.2fms (after task edit %.2fms) encode=%.0fms decode=%.0fms launch-load=%.0fms",
                     store.data.tasks.count, store.data.blocks.count, Double(bytes.count) / 1_048_576,
                     titleEdit, otherEdit, coldQuery, coldTaskQuery, encode, decode, load))
        store.flushPendingSaves()
    }
}
