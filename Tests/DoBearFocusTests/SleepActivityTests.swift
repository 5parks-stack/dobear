import DoBearCore
@testable import DoBearFocus
import XCTest

@MainActor final class SleepActivityTests: XCTestCase {
    /// The Mac sleeps for 40 minutes in a session. That time used to go to whichever app was in front.
    func testSleepCountsAsAway() {
        let t = ActivityTracker()
        let begin = Date()
        t.start(FocusSession(title: "Write", plannedMinutes: 60, blocking: .off, locked: false, blockedApps: [], blockedDomains: [], sound: .off), .init())
        t.sample(now: begin.addingTimeInterval(1))
        t.sample(now: begin.addingTimeInterval(2401))
        t.sample(now: begin.addingTimeInterval(2402))
        t.stop(at: begin.addingTimeInterval(2402))
        let away = t.spans.filter { $0.category == .idle }.reduce(0) { $0 + $1.seconds }
        XCTAssertGreaterThanOrEqual(away, 2399)
        XCTAssertEqual(t.spans.reduce(0) { $0 + $1.seconds }, 2402, accuracy: 0.5, "no time lost or counted twice")
        for (a, b) in zip(t.spans, t.spans.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
    }
    func testASlowMomentIsNotSleep() {
        let t = ActivityTracker()
        let begin = Date()
        t.start(FocusSession(title: "Write", plannedMinutes: 60, blocking: .off, locked: false, blockedApps: [], blockedDomains: [], sound: .off), .init())
        t.sample(now: begin.addingTimeInterval(20))
        t.stop(at: begin.addingTimeInterval(20))
        XCTAssertEqual(t.spans.reduce(0) { $0 + $1.seconds }, 20, accuracy: 0.5)
        XCTAssertLessThanOrEqual(t.spans.count, 1)
    }
}

extension SleepActivityTests {
    func testTimerExpiresDuringSleep() {
        let tracker = ActivityTracker()
        tracker.start(FocusSession(title: "Write", plannedMinutes: 25, blocking: .off), .init())
        let lastSample = Date()
        tracker.sample(now: lastSample)
        tracker.stop(at: lastSample.addingTimeInterval(900))
        let away = tracker.spans.filter { $0.category == .idle }.reduce(0) { $0 + $1.seconds }
        XCTAssertEqual(away, 900, accuracy: 0.5)
    }
}
