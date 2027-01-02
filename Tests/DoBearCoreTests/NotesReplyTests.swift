import AppKit
import XCTest
@testable import DoBearIntegrations

final class NotesReplyTests: XCTestCase {
    private typealias Descriptor = NSAppleEventDescriptor

    private func list(_ values: [Descriptor]) -> Descriptor {
        let result = Descriptor.list()
        for value in values { result.insert(value, at: 0) }
        return result
    }

    func testIncompleteNotesColumnsCannotMasqueradeAsDeletionsOrUnlockedNotes() throws {
        let id = Descriptor(string: "a")
        let body = Descriptor(string: "<div>Words</div>")
        let date = Descriptor(date: Date(timeIntervalSince1970: 1_800_000_000))
        let lock = Descriptor(boolean: true)
        let columns = [list([id]), list([body]), list([date]), list([lock])]
        let good = try AppleScriptNotesService.decodeNotes(list(columns))
        XCTAssertEqual(good.first?.text, "Words")
        XCTAssertEqual(good.first?.locked, true)
        for i in columns.indices {
            var short = columns
            short[i] = list([])
            XCTAssertThrowsError(try AppleScriptNotesService.decodeNotes(list(short)), "column \(i)")
        }
        XCTAssertThrowsError(try AppleScriptNotesService.decodeNotes(list([])))
        XCTAssertTrue(try AppleScriptNotesService.decodeNotes(list(Array(repeating: list([]), count: 4))).isEmpty)
    }
}
