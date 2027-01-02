import XCTest

@testable import DoBearCore

final class OpenAtStartModelTests: XCTestCase {
  func testRoundTripAndOldDataStillDecodes() throws {
    var t = TaskItem(title: "Read chapter 4")
    t.openAtStart = [LaunchItem(name: "ch4.pdf", url: "file:///tmp/ch4.pdf", bookmark: Data([1, 2])), LaunchItem(name: "course.org", url: "https://course.org")]
    var b = Block(title: "Read", taskId: t.id, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600))
    b.openAtStart = [LaunchItem(name: "notes", url: "https://notes.example")]
    let enc = JSONEncoder(), dec = JSONDecoder()
    XCTAssertEqual(try dec.decode(TaskItem.self, from: enc.encode(t)).openAtStart, t.openAtStart)
    XCTAssertEqual(try dec.decode(Block.self, from: enc.encode(b)).openAtStart, b.openAtStart)

    // A task saved before this field existed.
    var json = try JSONSerialization.jsonObject(with: enc.encode(TaskItem(title: "Old"))) as! [String: Any]
    json["openAtStart"] = nil
    XCTAssertNil(try dec.decode(TaskItem.self, from: JSONSerialization.data(withJSONObject: json)).openAtStart)
  }
}
