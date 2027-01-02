import Foundation

/// Saved by the removed Screen time feature. Nothing uses it; it stays so older planners open and keep their data.
public struct ScreenTimeRewards: Codable, Hashable, Sendable {
    var presetID: UUID?
    var focusedSeconds = 0
    var redeemedMinutes = 0
    var focusedByDay: [Date: Int] = [:]
    var passStart: Date?
    var passEnd: Date?
    var creditedSessions: Set<UUID> = []
    var lastAward: Award?

    struct Award: Codable, Hashable, Sendable {
        let sessionID: UUID
        let minutes: Int
    }
}
