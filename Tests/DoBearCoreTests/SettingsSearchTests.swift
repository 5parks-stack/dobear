import XCTest

@testable import DoBearCore

final class SettingsSearchTests: XCTestCase {
  func testFindsByTitleByOtherNamesAndByPane() {
    XCTAssertEqual(SettingsSearch.matches("manifesto").map(\.title), ["Run setup"], "the old name still finds it")
    XCTAssertEqual(SettingsSearch.matches("season letter").map(\.title), ["Run setup"])
    XCTAssertEqual(SettingsSearch.matches("time f").first?.title, "Time format")
    XCTAssertEqual(SettingsSearch.matches("dark").map(\.title), ["Appearance"])
    XCTAssertEqual(SettingsSearch.matches("lunch").map(\.title), ["Avoid mealtimes"])
    XCTAssertTrue(SettingsSearch.matches("focus sound").contains { $0.title == "Sound" })
    XCTAssertEqual(SettingsSearch.matches("sound").first?.title, "Sound", "a title match leads")
    XCTAssertTrue(SettingsSearch.matches("  ").isEmpty)
    XCTAssertTrue(SettingsSearch.matches("zebra").isEmpty)
  }

  func testEveryEntryStillExistsInSettings() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let files = FileManager.default.enumerator(at: root.appendingPathComponent("Sources/DoBear"), includingPropertiesForKeys: nil)!
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    let source = try files.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    XCTAssertEqual(Set(SettingsSearch.all.map(\.id)).count, SettingsSearch.all.count, "no doubles")
    for e in SettingsSearch.all {
      XCTAssertTrue(["FormRow(\"\(e.title)\"", "title: \"\(e.title)\"", "PaneTitle(\"\(e.title)\"", "time(\"\(e.title)\"", "settingAnchor(\"\(e.title)\")"]
        .contains { source.contains($0) }, "\(e.id) is not on screen any more")
    }
  }
}
