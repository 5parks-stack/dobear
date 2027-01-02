import XCTest
@testable import DoBearCore

/// Whole days keep their date when the Mac's time zone changes; timed things keep their moment.
@MainActor final class DayZoneTests: XCTestCase {
    private func day(_ zone: String, _ y: Int, _ m: Int, _ d: Int, _ hour: Int = 0) -> Date {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!
        return c.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }
    private func sample(_ z: String) -> AppData {
        var d = AppData()
        d.dayZone = z
        d.seasons = [Season(title: "S", start: day(z, 2026, 11, 2), end: day(z, 2027, 1, 25))]
        var linked = TaskItem(title: "Due", dueDate: day(z, 2027, 1, 1))
        linked.reminderId = "r"; linked.topThingDay = day(z, 2026, 12, 31)
        linked.reminderSyncBase = ReminderSyncBase(local: linked, remote: linked)
        d.tasks = [linked, TaskItem(title: "At five", dueDate: day(z, 2027, 1, 1, 17))]
        d.blocks = [Block(title: "Call", start: day(z, 2027, 1, 1, 9), end: day(z, 2027, 1, 1, 10))]
        d.habits = [Habit(title: "Read", completions: [day(z, 2026, 12, 30): 1, day(z, 2026, 12, 31): 2], skips: [day(z, 2026, 12, 29)])]
        d.settings.planner.restDays = [day(z, 2027, 1, 3)]
        return d
    }

    func testDaysKeepTheirDateInEveryDirection() {
        let zones = ["Asia/Kolkata", "Europe/London", "America/New_York", "Pacific/Auckland", "Pacific/Honolulu", "Australia/Lord_Howe"]
        for a in zones { for b in zones {
            var d = sample(a)
            let editsBefore = d.tasks[0].reminderFieldEdits
            XCTAssertEqual(d.followTimeZone(TimeZone(identifier: b)!), a != b)
            XCTAssertEqual(d.seasons[0].end, day(b, 2027, 1, 25), "\(a) to \(b)")
            XCTAssertEqual(d.tasks[0].dueDate, day(b, 2027, 1, 1))
            XCTAssertEqual(d.tasks[0].topThingDay, day(b, 2026, 12, 31))
            XCTAssertEqual(d.tasks[0].reminderSyncBase?.remote.dueDate, day(b, 2027, 1, 1))
            XCTAssertEqual(d.tasks[0].reminderFieldEdits, editsBefore, "a flight is not an edit")
            XCTAssertEqual(d.tasks[1].dueDate, day(a, 2027, 1, 1, 17), "a time stays the same moment")
            XCTAssertEqual(d.blocks[0].start, day(a, 2027, 1, 1, 9))
            XCTAssertEqual(d.habits?[0].completions, [day(b, 2026, 12, 30): 1, day(b, 2026, 12, 31): 2])
            XCTAssertEqual(d.habits?[0].skips, [day(b, 2026, 12, 29)])
            XCTAssertEqual(d.settings.planner.restDays, [day(b, 2027, 1, 3)])
            // And home again.
            _ = d.followTimeZone(TimeZone(identifier: a)!)
            XCTAssertEqual(d.habits, { var s = sample(a).habits!; s[0].id = d.habits![0].id; s[0].createdAt = d.habits![0].createdAt; s[0].updatedAt = d.habits![0].updatedAt; return s }())
        } }
    }

    /// Clocks that skip midnight: that day starts at one o'clock.
    func testADayWithoutMidnight() {
        var d = AppData(); d.dayZone = "Africa/Cairo"
        d.tasks = [TaskItem(title: "Due", dueDate: day("Africa/Cairo", 2027, 4, 30, 1))]
        _ = d.followTimeZone(TimeZone(identifier: "Asia/Kolkata")!)
        XCTAssertEqual(d.tasks[0].dueDate, day("Asia/Kolkata", 2027, 4, 30))
        _ = d.followTimeZone(TimeZone(identifier: "Africa/Cairo")!)
        XCTAssertEqual(d.tasks[0].dueDate, day("Africa/Cairo", 2027, 4, 30, 1))
    }

    func testOpeningAfterAFlightMovesTheSavedDays() throws {
        let here = AppCalendar.current.timeZone.identifier, away = here == "Pacific/Auckland" ? "Europe/London" : "Pacific/Auckland"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("zone-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try DataStore.encoder.encode(sample(away)).write(to: url)
        let store = DataStore(fileURL: url, buildTag: nil)
        XCTAssertEqual(store.data.dayZone, here)
        XCTAssertEqual(store.data.tasks[0].dueDate, day(here, 2027, 1, 1))
        // A planner saved before DoBear noted the zone opens unchanged.
        var old = sample(here); old.dayZone = nil
        try DataStore.encoder.encode(old).write(to: url)
        let second = DataStore(fileURL: url, buildTag: nil)
        XCTAssertEqual(second.data.habits, old.habits.map { $0.map { h in var h = h; h.createdAt = second.data.habits![0].createdAt; h.updatedAt = second.data.habits![0].updatedAt; return h } })
        XCTAssertEqual(second.data.dayZone, here)
    }
}
