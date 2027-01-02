import XCTest
@testable import DoBearCore

final class CalendarVisibilityTests: XCTestCase {
    func testOldStoreWithoutHiddenFieldDecodesAsEmpty() throws {
        var s = AppSettings()
        s.visibleCalendarIds = ["a"]
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
        json.removeValue(forKey: "hiddenCalendars")
        let decoded = try JSONDecoder().decode(AppSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertEqual(decoded.hiddenCalendarIds, [])
        XCTAssertEqual(decoded.visibleCalendarIds, ["a"])
    }

    func testMigrationHidesKnownCalendarsOutsideAllowListAndNewOnesStayVisible() {
        var s = AppSettings(visibleCalendarIds: ["work", "home"])
        XCTAssertFalse(s.migrateCalendarVisibility(knownCalendarIds: []), "waits for the calendar list")
        XCTAssertEqual(s.visibleCalendarIds, ["work", "home"])
        XCTAssertTrue(s.migrateCalendarVisibility(knownCalendarIds: ["work", "home", "holidays"]))
        XCTAssertEqual(s.hiddenCalendarIds, ["holidays"])
        XCTAssertEqual(s.visibleCalendarIds, [])
        XCTAssertTrue(s.isCalendarVisible("brand-new"), "calendars added later are shown")
        XCTAssertFalse(s.isCalendarVisible("holidays"))
        XCTAssertFalse(s.migrateCalendarVisibility(knownCalendarIds: ["work"]), "runs once")
    }

    func testEmptyHiddenSetStoresNil() {
        var s = AppSettings()
        s.hiddenCalendarIds = ["x"]; s.hiddenCalendarIds = []
        XCTAssertNil(s.hiddenCalendars)
    }
}
