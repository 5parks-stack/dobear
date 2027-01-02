import XCTest
@testable import DoBearCore

/// Macs set to the Buddhist, Japanese or Hijri calendar still plan, save and share ordinary dates.
final class OtherCalendarsTests: XCTestCase {
    func testDaysAreOrdinaryOnesOnEveryMac() {
        for id in [Calendar.Identifier.buddhist, .japanese, .islamicUmmAlQura, .hebrew, .persian, .gregorian] {
            var system = Calendar(identifier: id)
            system.timeZone = TimeZone(identifier: "Asia/Bangkok")!
            system.locale = Locale(identifier: "en_TH")
            let used = AppCalendar.counting(system)
            let day = used.date(from: DateComponents(year: 2027, month: 1, day: 5))!
            XCTAssertEqual(day.timeIntervalSince1970, 1_799_082_000, "\(id)")
            XCTAssertEqual(used.dateComponents([.year, .month, .day], from: day), DateComponents(year: 2027, month: 1, day: 5), "\(id)")
            XCTAssertEqual(used.timeZone, system.timeZone)
            XCTAssertEqual(TimeFormat.longDate(day, year: true, calendar: used), "5 January 2027", "\(id)")
        }
    }
}
