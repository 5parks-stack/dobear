import DoBearCore
import XCTest

@testable import DoBearFocus

final class BlockingChoicesTests: XCTestCase {
    private func entry(_ id: String, _ name: String, _ group: AppGroup? = nil) -> AppEntry { AppEntry(id: id, name: name, group: group) }
    private func group(_ name: String, _ category: String? = nil, id: String = "x.test") -> AppGroup? {
        AppGroups.group(bundleID: id, name: name, category: category.map { "public.app-category." + $0 })
    }

    func testCategoriesAndCorrections() {
        XCTAssertEqual(group("Block Puzzle", "puzzle-games"), .games)
        XCTAssertEqual(group("Arcade", "games"), .games)
        XCTAssertEqual(group("Friends", "social-networking"), .social)
        XCTAssertEqual(group("Films", "entertainment"), .streaming)
        XCTAssertEqual(group("Headlines", "news"), .news)
        XCTAssertEqual(group("Spotify"), .music)
        XCTAssertEqual(group("Slack", "business"), .work)
        XCTAssertEqual(group("\u{200E}WhatsApp", "social-networking"), .social)
        XCTAssertEqual(group("Anything", id: "com.apple.MobileSMS"), .social)
        for name in ["Logic Pro", "GarageBand", "zoom.us", "QuickTime Player", "Photo Booth", "Image Playground"] {
            XCTAssertNil(group(name, "entertainment"), name)
        }
        XCTAssertNil(group("Audio Workshop", "music"))
        XCTAssertNil(group("Cutting Room", "video"))
        XCTAssertNil(group("Newsroom Notes", "productivity"))
    }

    private var apps: [AppEntry] {
        [entry("mail", "Mail", .work), entry("news", "News", .news), entry("g2", "Zed Game", .games), entry("chat", "Chat", .social),
         entry("g1", "Alpha Game", .games), entry("write", "Writer"), entry("me", "DoBear")]
    }

    func testSuggestionOrderCountsAndSearch() {
        let list = AppPickerList(apps: apps, blocked: ["write", "gone"], names: ["gone": "Old App"], ownID: "me")
        XCTAssertEqual(list.suggested.map(\.id), ["chat", "g1", "g2", "news", "mail"])
        XCTAssertEqual(list.rows(.suggested).map(\.id), ["gone", "write", "chat", "g1", "g2", "news", "mail"])
        XCTAssertEqual(list.filters, [.suggested, .all, .group(.social), .group(.games), .group(.news), .group(.work)])
        XCTAssertEqual(list.count(.all), 6)
        XCTAssertEqual(list.count(.group(.games)), 2)
        XCTAssertEqual(list.rows(.group(.games), search: "writ").map(\.id), ["write"])
        XCTAssertEqual(list.rows(.suggested, search: "old").map(\.name), ["Old App"])
        XCTAssertFalse(list.rows(.all).contains { $0.id == "me" })
        XCTAssertTrue(AppPickerList(apps: [], blocked: ["a"], names: [:], ownID: nil, loaded: false).missing.isEmpty)
    }

    func testBlockAllAndUnblockAllLeaveOtherAppsAlone() {
        var preset = BlockPreset(name: "Work", apps: ["gone", "g1"], appNames: ["gone": "Old App", "g1": "Alpha Game"], domains: ["example.com"])
        let games = AppPickerList(apps: apps, blocked: preset.apps, names: preset.appNames, ownID: "me").rows(.group(.games))
        preset.setBlocked(games, true)
        XCTAssertEqual(preset.apps, ["gone", "g1", "g2"])
        XCTAssertEqual(preset.appNames["g2"], "Zed Game")
        preset.setBlocked(games, false)
        XCTAssertEqual(preset.apps, ["gone"])
        XCTAssertEqual(preset.appNames, ["gone": "Old App"])
        XCTAssertEqual(preset.domains, ["example.com"])
    }

    func testSiteNames() {
        XCTAssertEqual(siteName(" https://www.Example.com/watch?v=1 "), "example.com")
        XCTAssertEqual(siteName("example.com/path"), "example.com")
        XCTAssertEqual(siteName("http://news.example.co.uk:8080#top"), "news.example.co.uk")
        XCTAssertEqual(siteName("example.com."), "example.com")
        for bad in ["", "example", "two words.com", "ftp://example.com", "me@example.com", "192.168.0.1", "http://", "-a.com", "a..com"] {
            XCTAssertNil(siteName(bad), bad)
        }
    }

    func testCopyingTheExtensionFolder() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("dobear-ext-" + UUID().uuidString)
        defer { try? manager.removeItem(at: root) }
        let resources = root.appendingPathComponent("Resources")
        let source = resources.appendingPathComponent("ChromeExtension")
        try manager.createDirectory(at: source, withIntermediateDirectories: true)
        XCTAssertNil(ExtensionFolder.bundled(in: resources))
        XCTAssertThrowsError(try ExtensionFolder.copy(from: nil, to: root.appendingPathComponent("a"))) {
            XCTAssertEqual($0 as? ExtensionFolder.Failure, .missing)
        }
        try Data(#"{"name": "DoBear Blocker"}"#.utf8).write(to: source.appendingPathComponent("manifest.json"))
        try Data("one".utf8).write(to: source.appendingPathComponent("worker.js"))
        XCTAssertEqual(ExtensionFolder.bundled(in: resources)?.path, source.path)

        let saved = root.appendingPathComponent("DoBear Blocker")
        try ExtensionFolder.copy(from: source, to: saved)
        XCTAssertEqual(try String(contentsOf: saved.appendingPathComponent("worker.js"), encoding: .utf8), "one")

        try Data("two".utf8).write(to: source.appendingPathComponent("worker.js"))
        try ExtensionFolder.copy(from: source, to: saved)
        XCTAssertEqual(try String(contentsOf: saved.appendingPathComponent("worker.js"), encoding: .utf8), "two")

        let other = root.appendingPathComponent("Holiday")
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: other.appendingPathComponent("note.txt"))
        XCTAssertThrowsError(try ExtensionFolder.copy(from: source, to: other)) {
            XCTAssertEqual($0 as? ExtensionFolder.Failure, .occupied)
        }
        XCTAssertEqual(try manager.contentsOfDirectory(atPath: other.path), ["note.txt"])
    }
}
