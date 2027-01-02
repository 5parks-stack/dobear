import XCTest
@testable import DoBearCore

final class ScreenTimeRewardsTests: XCTestCase {
    /// The feature is gone, but a planner that used it must open and keep its saved record.
    func testOlderPlannerWithScreenTimeStillOpens() throws {
        var data = AppData()
        var old = ScreenTimeRewards(presetID: UUID(), focusedSeconds: 1500, redeemedMinutes: 5)
        old.focusedByDay = [Date(timeIntervalSince1970: 0): 1500]
        old.passStart = Date(timeIntervalSince1970: 0)
        old.lastAward = .init(sessionID: UUID(), minutes: 5)
        data.screenTimeRewards = old
        let opened = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(data))
        XCTAssertEqual(opened.screenTimeRewards, old)
    }
}
