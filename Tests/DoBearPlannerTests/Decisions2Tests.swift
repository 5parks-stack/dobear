import XCTest
import DoBearCore
@testable import DoBearPlanner

final class Decisions2Tests: XCTestCase {
    func testSharing() {
        XCTAssertEqual(AISettings(enabled: true).sharing, [.goals: .full, .tasks: .basic, .calendar: .basic, .focusEnergy: .full, .appActivity: .off, .journal: .off])
    }

    func testBands() {
        func band(_ gap: Double, _ previous: GoalStatus) -> GoalStatus {
            Analytics.status(progress: 0.5 + gap, expected: 0.5, pace: nil, weekElapsed: 0, previousStatus: previous).status
        }
        XCTAssertEqual(band(-0.101, .onPace), .behind)
        XCTAssertEqual(band(-0.09, .behind), .behind)
        XCTAssertEqual(band(-0.08, .behind), .onPace)
        XCTAssertEqual(band(-0.24, .offTrack), .offTrack)
        XCTAssertEqual(band(0.11, .onPace), .onPace)
        XCTAssertEqual(band(0.12, .onPace), .ahead)
    }

    func testVisibilityDoesNotFreeTime() throws {
        var s = AppSettings()
        s.hiddenCalendarIds = ["a"]
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s))
        XCTAssertFalse(restored.isCalendarVisible("a"))
        XCTAssertTrue(restored.keepsBusy("a"))
        s.freeCalendars = ["a"]
        XCTAssertFalse(s.keepsBusy("a"))
        XCTAssertEqual(s.planner.freezeHorizonMinutes, 0)
    }
}

extension Decisions2Tests {
    func testAllDayOccurrenceAndImmediateExtension() {
        let cal = AppCalendar.current
        let day = cal.startOfDay(for: Date())
        let now = day.addingTimeInterval(36000)
        var p = PlannerPreferences()
        var event = ExternalEvent(id: "a/1", calendarId: "a", calendarTitle: "", title: "Leave", start: day,
                                  end: day.addingTimeInterval(86400), isAllDay: true, isPrivate: false)
        event.busyAllDay = true
        XCTAssertTrue(event.occupiesTime)
        p.workFreeOccurrences = [event.id: false]
        XCTAssertNil(p.planningEvent(event))
        event.id = "a/2"
        XCTAssertNotNil(p.planningEvent(event))
        event.available = true
        XCTAssertFalse(event.occupiesTime)
        let block = Block(title: "Draft", start: now.addingTimeInterval(-3600), end: now)
        let service = PlannerService(preferences: p, calendar: cal, now: now) { range in
            PlanningInput(interval: range, now: now, calendar: cal, preferences: p, blocks: [block], events: [event])
        }
        XCTAssertEqual(service.keepGoing(block, minutes: 10).changeSet?.ops.first?.after?.end, now.addingTimeInterval(600))
        event.available = false
        XCTAssertNil(service.keepGoing(block, minutes: 15).changeSet)
    }
}
