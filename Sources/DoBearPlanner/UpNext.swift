import Foundation
import DoBearCore

/// The block to work on: the one running now, else the next one today. Every "Now / Up next" label uses this.
public struct UpNext: Sendable {
    public let block: Block
    /// Already started: shown as "Now, until 11:00", never "Next at 9:30".
    public let live: Bool

    public static func find(_ blocks: [Block], now: Date, dayEnd: Date) -> UpNext? {
        blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.completedAt == nil && $0.end > now && $0.start < dayEnd }
            .min { $0.start < $1.start }
            .map { UpNext(block: $0, live: $0.start <= now) }
    }

    public var title: String { live ? "Now" : "Up next" }
    /// "until 11:00 AM" while it runs, else "at 1:30 PM".
    public var when: String { live ? "until " + TimeFormat.time(block.end) : "at " + TimeFormat.time(block.start) }
    /// One line: "Now, until 11:00 AM" or "Next at 1:30 PM".
    public var line: String { live ? "Now, " + when : "Next " + when }
}
