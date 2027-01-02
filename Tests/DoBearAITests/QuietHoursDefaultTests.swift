import XCTest
@testable import DoBearAI

/// Audit L5: default nudge quiet hours follow work hours (night shifts get quiet hours in the day).
final class QuietHoursDefaultTests: XCTestCase {
    func testOfficeHours() {
        let q = ProactiveSettings.quietHours(forWorkStart: 9 * 60, end: 18 * 60)
        XCTAssertEqual(q.start, 20 * 60); XCTAssertEqual(q.end, 8 * 60)
    }
    func testNightShift() {
        let q = ProactiveSettings.quietHours(forWorkStart: 22 * 60, end: 6 * 60)
        XCTAssertEqual(q.start, 8 * 60); XCTAssertEqual(q.end, 21 * 60)
    }
}
