import XCTest
@testable import DoBearCore

final class AmountTests: XCTestCase {
    func testTypedNumbersFollowTheRegion() {
        let uk = Locale(identifier: "en_GB"), de = Locale(identifier: "de_DE"), fr = Locale(identifier: "fr_FR"), ind = Locale(identifier: "en_IN")
        for (text, locale, value) in [("1,500", uk, 1500), ("72.5", uk, 72.5), ("72,5", uk, 72.5), ("12,345.5", uk, 12345.5), (" 80 ", uk, 80), ("-3", uk, -3),
                                      ("1.500", de, 1500), ("72,5", de, 72.5), ("1.500,5", de, 1500.5), ("1 500,5", fr, 1500.5), ("1.5", de, 1.5), ("1,50,000", ind, 150_000)] {
            XCTAssertEqual(Amount.typed(text, locale: locale), value, "\(text) in \(locale.identifier)")
        }
        for text in ["", "inf", "nan", "0x10", "1e30", String(repeating: "9", count: 25), "7 or 8", "-"] { XCTAssertNil(Amount.typed(text, locale: uk), text) }
    }

    func testResultsWithGroupedThousands() {
        XCTAssertEqual(ScoreText.parse("950/1,000", locale: Locale(identifier: "en_US")).percent, 95)
        XCTAssertEqual(ScoreText.parse("72,5 %", locale: Locale(identifier: "de_DE")).percent, 72.5)
        XCTAssertNil(ScoreText.parse("inf").percent, "never saved as a number")
        XCTAssertEqual(ScoreText.parse("inf").label, "inf")
    }

    func testASlipOfTheKeyboardIsNeverStoredOnAGoal() throws {
        var goal = Goal(title: "Read")
        goal.weeklyHours = 1e25; goal.targetHours = 1e25; goal.targetValue = .infinity; goal.progressValue = .nan; goal.bandMin = -1e25; goal.bandMax = 1e25
        XCTAssertEqual(goal.weeklyMinutes, 168 * 60)
        XCTAssertEqual(goal.targetHours, 100_000)
        XCTAssertEqual([goal.targetValue, goal.progressValue, goal.bandMin, goal.bandMax], [0, 0, -Amount.limit, Amount.limit])
        XCTAssertNoThrow(try DataStore.encoder.encode(goal))
        goal.weeklyHours = -4
        XCTAssertEqual(goal.weeklyHours, 0)
    }
}

extension AmountTests {
    @MainActor func testOlderGoalNumbersAreSafeToCountOnOpening() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("store.json")
        var data = AppData()
        data.goals = [Goal(title: "Read", targetValue: 12, progressValue: 3)]
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: DataStore.encoder.encode(data)) as? [String: Any])
        var goals = try XCTUnwrap(json["goals"] as? [[String: Any]])
        for field in ["weeklyHours", "targetHours", "targetValue", "progressValue", "bandMin", "bandMax"] {
            goals[0][field] = 1e25
        }
        json["goals"] = goals
        try JSONSerialization.data(withJSONObject: json).write(to: url)
        let store = DataStore(fileURL: url, buildTag: nil)
        XCTAssertNil(store.safeMode)
        let goal = try XCTUnwrap(store.goals.first)
        XCTAssertEqual(goal.weeklyHours, 168)
        XCTAssertEqual(goal.targetHours, 100_000)
        XCTAssertEqual([goal.targetValue, goal.progressValue, goal.bandMin, goal.bandMax], Array(repeating: Amount.limit, count: 4))
        if goal.weeklyHours == 168 { XCTAssertEqual(goal.weeklyMinutes, 168 * 60) }
    }
}
