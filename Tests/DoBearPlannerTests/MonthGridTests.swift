import XCTest
@testable import DoBearPlanner

final class MonthGridTests: XCTestCase {
    private func calendar(firstWeekday: Int, zone: String = "Europe/London") -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.locale = Locale(identifier: "en_GB")
        c.timeZone = TimeZone(identifier: zone)!
        c.firstWeekday = firstWeekday
        return c
    }

    private func month(_ year: Int, _ month: Int, _ cal: Calendar) -> Date {
        cal.date(from: DateComponents(year: year, month: month, day: 15, hour: 12))!
    }

    /// Rows of text: weekday letters, "" for a blank, or the day number.
    private func rows(_ cells: [MonthGrid.Cell]) -> [[String]] {
        let text = cells.map { cell -> String in
            switch cell.content {
            case .weekday(let s): return s
            case .blank: return ""
            case .day(_, let n): return String(n)
            }
        }
        return stride(from: 0, to: text.count, by: 7).map { Array(text[$0..<min($0 + 7, text.count)]) }
    }

    func testTuesdayStartWithMondayFirstWeek() {
        let cal = calendar(firstWeekday: 2)
        let r = rows(MonthGrid.cells(for: month(2026, 12, cal), calendar: cal))
        XCTAssertEqual(r[0], ["M", "T", "W", "T", "F", "S", "S"])
        XCTAssertEqual(r[1], ["", "1", "2", "3", "4", "5", "6"])
        XCTAssertEqual(r[2], ["7", "8", "9", "10", "11", "12", "13"])
        XCTAssertEqual(r.last, ["28", "29", "30", "31"])
    }

    func testTuesdayStartWithSundayFirstWeek() {
        let cal = calendar(firstWeekday: 1)
        let r = rows(MonthGrid.cells(for: month(2026, 12, cal), calendar: cal))
        XCTAssertEqual(r[0], ["S", "M", "T", "W", "T", "F", "S"])
        XCTAssertEqual(r[1], ["", "", "1", "2", "3", "4", "5"])
        XCTAssertEqual(r[2], ["6", "7", "8", "9", "10", "11", "12"])
    }

    /// February 2026 starts on a Sunday: no blanks Sunday-first, six Monday-first.
    func testSundayStart() {
        let sunday = calendar(firstWeekday: 1), monday = calendar(firstWeekday: 2)
        XCTAssertEqual(rows(MonthGrid.cells(for: month(2026, 2, sunday), calendar: sunday))[1], ["1", "2", "3", "4", "5", "6", "7"])
        XCTAssertEqual(rows(MonthGrid.cells(for: month(2026, 2, monday), calendar: monday))[1], ["", "", "", "", "", "", "1"])
    }

    /// Every month, every first weekday, and a zone whose clocks change at midnight: all days present once, in the
    /// right column, at the start of the day, with no repeated ids (repeats made the grid drop 1 to 7).
    func testEveryMonthIsCompleteWithUniqueIds() {
        for zone in ["Europe/London", "America/Havana"] {
            for firstWeekday in 1...7 {
                let cal = calendar(firstWeekday: firstWeekday, zone: zone)
                for year in 2024...2027 {
                    for m in 1...12 {
                        let date = month(year, m, cal), cells = MonthGrid.cells(for: date, calendar: cal)
                        XCTAssertEqual(Set(cells.map(\.id)).count, cells.count)
                        var numbers: [Int] = []
                        for (i, cell) in cells.enumerated() {
                            guard case .day(let day, let n) = cell.content else { continue }
                            numbers.append(n)
                            XCTAssertEqual(day, cal.startOfDay(for: day))
                            XCTAssertEqual(cal.component(.day, from: day), n)
                            XCTAssertEqual((cal.component(.weekday, from: day) - firstWeekday + 7) % 7, i % 7)
                        }
                        XCTAssertEqual(numbers, Array(cal.range(of: .day, in: .month, for: date)!))
                    }
                }
            }
        }
    }
}
