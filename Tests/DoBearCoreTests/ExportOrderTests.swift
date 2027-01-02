import XCTest
@testable import DoBearCore

@MainActor final class ExportOrderTests: XCTestCase {
    func testRepeatedExports() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let a = DataStore(fileURL: folder.appendingPathComponent("first.json"), buildTag: nil)
        a.mutate {
            $0.tasks = [TaskItem(title: "📚"), TaskItem(title: "読書")]
            let dates = (0..<6).map { Date(timeIntervalSince1970: 1_800_000_000 + Double($0) * 86400) }
            $0.tasks[0].reminderFieldEdits = [.notes: dates[0], .title: dates[1], .dueDate: dates[2]]
            var h = Habit(title: "走る")
            h.skips = Set(dates.prefix(3))
            for (i, day) in dates.enumerated() { h.completions[day] = Double(i) }
            $0.habits = [h]
            $0.activity = Dictionary(uniqueKeysWithValues: dates.map { _ in (UUID(), []) })
            $0.settings.ai.privateGoalIds = Set($0.activity.keys)
            $0.settings.planner.workDays = Set(1...7)
            $0.settings.ai.privateTags = ["family", "home", "work", "private"]
        }
        let first = try a.exportJSON()
        let url = folder.appendingPathComponent("second.json")
        try first.write(to: url)
        let b = DataStore(fileURL: url, buildTag: nil)
        XCTAssertNil(b.safeMode)
        let second = try b.exportJSON()
        let d = try DataStore.decoder.decode(AppData.self, from: first)
        XCTAssertEqual(d.tasks, b.data.tasks)
        XCTAssertEqual(d.settings, b.settings)
        XCTAssertEqual(d.habits, b.data.habits)
        XCTAssertEqual(d.activity, b.data.activity)
        XCTAssertEqual(first, second)
    }
}
