import XCTest
import DoBearCore
@testable import DoBearIntegrations

final class ProductMigrationTests: XCTestCase {
    let old = ProductMigration.previous
    func testBundleIdentity() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = try PropertyListSerialization.propertyList(from: Data(contentsOf: root.appending(path: "Resources/Info.plist")),
                                                             format: nil) as? [String: Any]
        XCTAssertEqual(info?["CFBundleIdentifier"] as? String, Log.appIdentifier)
        XCTAssertEqual(Log.appIdentifier, "app.dobear.mac")
    }

    func testFolders() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for suffix in ["", " Demo", " Preview"] {
            let source = root.appendingPathComponent(old + suffix, isDirectory: true)
            let dest = root.appendingPathComponent("DoBear" + suffix, isDirectory: true)
            let bytes = Data("existing".utf8)
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            try bytes.write(to: source.appending(path: "store.json"))
            XCTAssertEqual(ProductMigration.folder(in: root, suffix: suffix) { _,_ in throw CocoaError(.fileWriteUnknown) }, source)
            XCTAssertEqual(ProductMigration.folder(in: root, suffix: suffix), dest)
            XCTAssertEqual(try Data(contentsOf: dest.appending(path: "store.json")), bytes)
            XCTAssertFalse(fm.fileExists(atPath: source.path))
            try fm.createDirectory(at: source, withIntermediateDirectories: true)
            XCTAssertEqual(ProductMigration.folder(in: root, suffix: suffix), dest)
            XCTAssertTrue(fm.fileExists(atPath: source.path))
        }
    }

    func testDefaults() throws {
        let suite = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        d.set(5, forKey: old + ".size")
        d.set(2, forKey: old.lowercased() + ".key")
        d.set(3, forKey: "dobear.key")
        for _ in 0..<2 { ProductMigration.preferences(d, domain: suite) }
        XCTAssertNil(d.object(forKey: old + ".size"))
        XCTAssertEqual(d.integer(forKey: "DoBear.size"), 5)
        XCTAssertEqual(d.integer(forKey: "dobear.key"), 3)
    }

    func testMarkersAndCalendar() throws {
        let id = UUID()
        for scheme in [old.lowercased(), "dobear"] {
            XCTAssertTrue(ProductMigration.matchesBlock(URL(string: "\(scheme)://block/\(id)"), id: id))
            let event = ExternalEvent(id: "1", calendarId: "1", calendarTitle: "Test", title: "Event",
                                      start: Date(), end: Date().addingTimeInterval(60), isAllDay: false, isPrivate: false,
                                      url: URL(string: "\(scheme)://event/\(id)"))
            XCTAssertTrue(event.isDoBearUserEvent)
            XCTAssertTrue(ProductMigration.recognizes(URL(string: "\(scheme)://task/\(id)")?.scheme))
        }
        XCTAssertFalse(ProductMigration.recognizes("https"))
        XCTAssertTrue(ProductMigration.renameCalendar(title: old, id: "1", saved: "1", marked: false))
        XCTAssertTrue(ProductMigration.renameCalendar(title: old, id: "1", saved: nil, marked: true))
        XCTAssertFalse(ProductMigration.renameCalendar(title: old, id: "1", saved: nil, marked: false))
        XCTAssertFalse(ProductMigration.renameCalendar(title: old, id: "1", saved: "2", marked: true))
        XCTAssertFalse(ProductMigration.renameCalendar(title: "DoBear", id: "1", saved: "1", marked: true))
        let settings = AppSettings(doBearCalendarId: "1")
        let bytes = try JSONEncoder().encode(settings)
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("onTrackCalendarId")) // legacy-name
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: bytes).doBearCalendarId, "1")
    }

    func testNotesScriptWithoutSendingAppleEvents() {
        let script = AppleScriptNotesService().folderScript("return f")
        XCTAssertTrue(script.contains("if exists folder \"\(old)\" of acct then set folderName to \"\(old)\""))
        XCTAssertTrue(script.contains("set folderName to \"DoBear\""))
        XCTAssertTrue(script.contains("set f to folder folderName of acct"))
    }
}
