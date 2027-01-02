import XCTest
import DoBearCore
@testable import DoBearIntegrations

final class MirrorLookupTests: XCTestCase {
    func testMovedBlockFindsItsOriginalEventAfterIdentifierChange() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let block = Block(title: "Study", start: start, end: start + 3600, calendarEventId: "stale")
        let oldStart = start - 86400
        let marker = URL(string: "dobear://block/\(block.id)")!
        let other = URL(string: "dobear://block/\(UUID())")!
        let found: URL? = EventKitCalendarService.findMirror(of: block, existing: nil, matches: {
            ProductMigration.matchesBlock($0, id: block.id)
        }, fetch: { interval in
            interval.contains(oldStart) ? [other, marker] : [other]
        })
        XCTAssertEqual(found, marker, "Creating a new event here would leave the old one behind")
        let stable = EventKitCalendarService.findMirror(of: block, existing: marker, matches: { $0 == marker },
                                                            fetch: { _ in XCTFail("Unnecessary scan"); return [] })
        XCTAssertEqual(stable, marker)
    }
}
