import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Season recap stats on realistic and hostile data (round 8 season-review hang).
final class SeasonRecapTests: XCTestCase {
    private var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Los_Angeles")!; return c }

    private func assertSane(_ r: Recap, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(r.minutesByHour.count, 24, file: file, line: line)
        XCTAssertGreaterThan(r.heatmap.count, 0, file: file, line: line)
        XCTAssertTrue(r.heatmap.allSatisfy { $0.count == 7 }, file: file, line: line)
        XCTAssertTrue(r.focusedHours.isFinite && r.beforeNoonPercent.isFinite, file: file, line: line)
        XCTAssertTrue((r.minutesByHour + r.heatmap.flatMap { $0 }).allSatisfy { $0.isFinite && $0 >= 0 }, file: file, line: line)
        if let s = r.averageScore { XCTAssertTrue(s.isFinite, file: file, line: line) }
    }

    /// Runs against a copy of your own store when DOBEAR_STORE points at it.
    func testRealStoreRecap() throws {
        guard let path = ProcessInfo.processInfo.environment["DOBEAR_STORE"] else { throw XCTSkip("DOBEAR_STORE not set") }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let data = try decoder.decode(AppData.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        for season in data.seasons {
            let started = Date()
            assertSane(Analytics.recap(season: season, sessions: data.sessions, calendar: cal))
            XCTAssertLessThan(Date().timeIntervalSince(started), 1)
        }
    }

    func testHostileSessionsAndSeasons() {
        let now = Date(timeIntervalSince1970: 1_793_000_000)
        let seasons = [
            Season(title: "Normal", start: now.addingTimeInterval(-50 * 86400), end: now.addingTimeInterval(34 * 86400)),
            Season(title: "Inverted", start: now, end: now.addingTimeInterval(-86400)),
            Season(title: "Empty", start: now, end: now),
            Season(title: "Year", start: now.addingTimeInterval(-365 * 86400), end: now),
        ]
        var sessions: [FocusSession] = []
        func add(_ start: Date, _ seconds: Double, paused: Double = 0) {
            var s = FocusSession(title: "x", start: start, plannedMinutes: 25)
            s.end = start.addingTimeInterval(seconds); s.pausedSeconds = paused
            sessions.append(s)
        }
        add(now.addingTimeInterval(-3600), 3000)
        add(now.addingTimeInterval(-7200), 3000, paused: 99_999)      // pause longer than the session
        add(now.addingTimeInterval(-9000), 0)                           // zero length
        add(now.addingTimeInterval(-9000), -60)                         // ends before it starts
        add(now.addingTimeInterval(-400 * 86400), 3000)                 // long before every season
        add(now.addingTimeInterval(-2 * 86400), 30 * 86400)             // spans weeks and season end
        var open = FocusSession(title: "running", start: now, plannedMinutes: 25); open.end = nil
        sessions.append(open)
        for season in seasons { assertSane(Analytics.recap(season: season, sessions: sessions, calendar: cal)) }
    }

    /// The recap shows as many weeks as the season has, short or long, and keeps focus from the last one.
    func testRecapShowsTheSeasonsOwnWeeks() {
        let start = cal.date(from: DateComponents(year: 2026, month: 9, day: 7))!
        for (days, weeks) in [(1, 1), (7, 1), (8, 2), (28, 4), (84, 12), (112, 16), (365, 53)] {
            let end = cal.date(byAdding: .day, value: days, to: start)!
            var s = FocusSession(title: "x", start: end.addingTimeInterval(-36000), plannedMinutes: 30)
            s.end = s.start.addingTimeInterval(1800)
            let r = Analytics.recap(season: Season(title: "S", start: start, end: end), sessions: [s], calendar: cal)
            XCTAssertEqual(r.heatmap.count, weeks, "\(days) days")
            XCTAssertEqual(r.heatmap.last!.reduce(0, +), 30, accuracy: 0.01, "\(days) days")
        }
    }
}
