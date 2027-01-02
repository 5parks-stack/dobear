import XCTest
@testable import DoBearCore

/// Round 1 data safety: unreadable-store guard, schema migrations with pre-upgrade backups, empty-save guard.
@MainActor
final class StoreSafetyTests: XCTestCase {
    private var dir: URL!
    private var storeURL: URL { dir.appendingPathComponent("store.json") }
    private var backupsDir: URL { dir.appendingPathComponent("backups") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-safety-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    func testAFullDiskIsNamedAndARetrySavesByItself() async throws {
        let full = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteOutOfSpaceError)
        XCTAssertTrue(DataStore.saveProblem(full).contains("out of space"))
        let wrapped = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))])
        XCTAssertTrue(DataStore.saveProblem(wrapped).contains("out of space"))
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        store.saveRetryDelay = 0.3
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir.path)
        store.mutate { $0.tasks = [TaskItem(title: "Essay")] }
        store.saveNow()
        XCTAssertNotNil(store.saveProblem)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        try await Task.sleep(for: .seconds(1))
        XCTAssertNil(store.saveProblem, "saved without another change")
        XCTAssertEqual(DataStore(fileURL: storeURL, buildTag: nil).tasks.map(\.title), ["Essay"])
    }

    private func files(in url: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }
    private func storeJSON(version: Int, taskTitle: String = "Keep me") throws -> Data {
        var d = AppData()
        d.schemaVersion = version
        d.tasks = [TaskItem(title: taskTitle)]
        return try DataStore.encoder.encode(d)
    }
    private func storedVersion() throws -> Int {
        let obj = try JSONSerialization.jsonObject(with: Data(contentsOf: storeURL)) as? [String: Any]
        return try XCTUnwrap(obj?["schemaVersion"] as? Int)
    }

    func testMissingFileStartsNormally() {
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        XCTAssertNil(store.safeMode)
        XCTAssertTrue(store.tasks.isEmpty)
        store.upsert(TaskItem(title: "First"), in: \.tasks)
        store.saveNow()
        XCTAssertEqual(DataStore(fileURL: storeURL, buildTag: nil).tasks.map(\.title), ["First"])
        XCTAssertEqual(try storedVersion(), StoreMigrations.currentSchemaVersion)
        XCTAssertFalse(FileManager.default.fileExists(atPath: backupsDir.path), "first launch writes no backup")
    }

    func testCorruptFileIsCopiedAsideAndSavesAreBlocked() throws {
        let garbage = Data("{\"schemaVersion\": 2, \"tasks\": [ { broken".utf8)
        try garbage.write(to: storeURL)
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        let mode = try XCTUnwrap(store.safeMode)
        XCTAssertEqual(mode.reason, .unreadable)
        let aside = files(in: dir).filter { $0.hasPrefix("store.unreadable-") && $0.hasSuffix(".json") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(mode.keptFileURL?.lastPathComponent, aside.first)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(aside[0])), garbage)
        XCTAssertFalse(mode.message.isEmpty)

        store.upsert(TaskItem(title: "New"), in: \.tasks)
        store.flushPendingSaves()
        store.saveNow()
        XCTAssertEqual(try Data(contentsOf: storeURL), garbage, "store.json must not be overwritten in safe mode")
    }

    func testWrongShapeJSONIsUnreadable() throws {
        try Data("{\"schemaVersion\": 2, \"tasks\": 5}".utf8).write(to: storeURL)
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        XCTAssertEqual(store.safeMode?.reason, .unreadable)
    }

    func testOldSchemaIsBackedUpThenMigrated() throws {
        let v1 = try storeJSON(version: 1)
        try v1.write(to: storeURL)
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        XCTAssertNil(store.safeMode)
        XCTAssertEqual(store.data.schemaVersion, StoreMigrations.currentSchemaVersion)
        XCTAssertEqual(store.tasks.map(\.title), ["Keep me"])
        let backups = files(in: backupsDir)
        XCTAssertEqual(backups.count, 1)
        XCTAssertTrue(backups[0].hasPrefix("store-v1-"))
        XCTAssertEqual(try Data(contentsOf: backupsDir.appendingPathComponent(backups[0])), v1, "backup is the untouched old file")
        XCTAssertEqual(try storedVersion(), StoreMigrations.currentSchemaVersion, "upgraded file is persisted")

        // Reopening the upgraded store migrates nothing and writes no new backup.
        _ = DataStore(fileURL: storeURL, buildTag: nil)
        XCTAssertEqual(files(in: backupsDir).count, 1)
    }

    func testMigrationStepsRunInOrder() throws {
        var d = AppData(); d.schemaVersion = 1
        try StoreMigrations.migrate(&d, from: 1, steps: [.init(from: 1) { $0.tasks.append(TaskItem(title: "added by v1→v2")) }] + StoreMigrations.steps.dropFirst())
        XCTAssertEqual(d.schemaVersion, StoreMigrations.currentSchemaVersion)
        XCTAssertEqual(d.tasks.map(\.title), ["added by v1→v2"])
        // A missing step is an error, not a silent skip.
        XCTAssertThrowsError(try StoreMigrations.migrate(&d, from: 1, steps: []))
    }

    func testFutureSchemaOpensInSafeMode() throws {
        let future = try storeJSON(version: StoreMigrations.currentSchemaVersion + 1)
        try future.write(to: storeURL)
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        XCTAssertEqual(store.safeMode?.reason, .newerVersion)
        XCTAssertEqual(store.tasks.map(\.title), ["Keep me"], "readable data is still shown")
        store.upsert(TaskItem(title: "New"), in: \.tasks)
        store.flushPendingSaves()
        store.saveNow()
        XCTAssertEqual(try Data(contentsOf: storeURL), future)
    }

    func testEmptySnapshotNeverOverwritesContent() throws {
        try storeJSON(version: StoreMigrations.currentSchemaVersion).write(to: storeURL)
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        let before = try Data(contentsOf: storeURL)
        store.mutate { $0.tasks = [] }
        store.flushPendingSaves()
        store.saveNow()
        XCTAssertEqual(try Data(contentsOf: storeURL), before)

        store.eraseAll()
        XCTAssertTrue(DataStore(fileURL: storeURL, buildTag: nil).tasks.isEmpty, "eraseAll may write an empty store")
    }

    func testEraseInSafeModeKeepsACopy() throws {
        let garbage = Data("not json".utf8)
        try garbage.write(to: storeURL)
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        XCTAssertNotNil(store.safeMode)
        store.eraseAll()
        XCTAssertNil(store.safeMode)
        let erased = files(in: dir).filter { $0.hasPrefix("store.erased-") }
        XCTAssertEqual(erased.count, 1)
        XCTAssertEqual(try Data(contentsOf: dir.appendingPathComponent(erased[0])), garbage)
    }

    func testBackupPruningKeepsNewestTen() throws {
        try FileManager.default.createDirectory(at: backupsDir, withIntermediateDirectories: true)
        let base = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var names: [String] = []
        for i in 0..<13 {
            let name = "store-v1-\(StoreLoader.timestamp(base.addingTimeInterval(Double(i) * 60))).json"
            names.append(name)
            try Data("{}".utf8).write(to: backupsDir.appendingPathComponent(name))
        }
        try Data("x".utf8).write(to: backupsDir.appendingPathComponent("last-build"))
        StoreLoader.pruneBackups(in: backupsDir)
        let left = files(in: backupsDir)
        XCTAssertEqual(Set(left), Set(names.suffix(10) + ["last-build"]))

        // A real backup lands newest and pushes the oldest out.
        try storeJSON(version: 1).write(to: storeURL)
        _ = DataStore(fileURL: storeURL, buildTag: nil)
        let after = files(in: backupsDir).filter { $0.hasPrefix("store-") }
        XCTAssertEqual(after.count, 10)
        XCTAssertFalse(after.contains(names[3]))
    }

    /// Info.plist versions are fixed ("1.0"/"1"), so each rebuilt binary must still get its own tag (and backup).
    func testBuildTagChangesWithEachBinary() throws {
        let a = DataStore.buildTag(short: "1.0", build: "1", binaryDate: Date(timeIntervalSince1970: 1_000))
        let b = DataStore.buildTag(short: "1.0", build: "1", binaryDate: Date(timeIntervalSince1970: 2_000))
        XCTAssertNotEqual(a, b)
        try storeJSON(version: StoreMigrations.currentSchemaVersion).write(to: storeURL)
        _ = DataStore(fileURL: storeURL, buildTag: a)
        _ = DataStore(fileURL: storeURL, buildTag: b)
        XCTAssertEqual(files(in: backupsDir).filter { $0.hasPrefix("store-build-") }.count, 2)
    }

    func testManyBuildBackupsNeverPruneTheUpgradeBackup() throws {
        try storeJSON(version: 1).write(to: storeURL)
        _ = DataStore(fileURL: storeURL, buildTag: nil)
        for i in 0..<12 { _ = DataStore(fileURL: storeURL, buildTag: "1.0-1-\(i)") }
        let left = files(in: backupsDir)
        XCTAssertEqual(left.filter { $0.hasPrefix("store-v1-") }.count, 1, "the pre-upgrade backup survives")
        XCTAssertEqual(left.filter { $0.hasPrefix("store-build-") }.count, 10)
    }

    func testNewBuildBackupOncePerBuild() throws {
        try storeJSON(version: StoreMigrations.currentSchemaVersion).write(to: storeURL)
        _ = DataStore(fileURL: storeURL, buildTag: "1.0-7")
        _ = DataStore(fileURL: storeURL, buildTag: "1.0-7")
        XCTAssertEqual(files(in: backupsDir).filter { $0.hasPrefix("store-build-1.0-7-") }.count, 1)
        _ = DataStore(fileURL: storeURL, buildTag: "1.0-8")
        XCTAssertEqual(files(in: backupsDir).filter { $0.hasPrefix("store-build-") }.count, 2)
    }
}

extension StoreSafetyTests {
    func testEarlierBackgroundSuccessCannotClearALaterSaveFailure() async throws {
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        store.upsert(TaskItem(title: "Saved"), in: \.tasks)
        store.flushPendingSaves() // Written, with the result still queued on main.
        let other = DataStore(fileURL: storeURL, buildTag: nil)
        other.upsert(TaskItem(title: "Elsewhere"), in: \.tasks)
        other.saveNow()
        store.upsert(TaskItem(title: "Unsaved"), in: \.tasks)
        store.saveNow()
        XCTAssertNotNil(store.saveProblem)
        await withCheckedContinuation { resume in
            DispatchQueue.main.async { resume.resume() }
        }
        XCTAssertTrue(store.saveProblem?.contains("another copy") == true)
    }

    func testTwoWriters() throws {
        let url = storeURL
        let a = DataStore(fileURL: url, buildTag: nil)
        a.upsert(TaskItem(title: "Initial"), in: \.tasks)
        a.saveNow()
        let b = DataStore(fileURL: url, buildTag: nil)
        a.upsert(TaskItem(title: "First"), in: \.tasks)
        a.saveNow()
        b.upsert(TaskItem(title: "Second"), in: \.tasks)
        b.saveNow()
        b.saveNow() // A retry must not replace the first writer's work either.
        let c = DataStore(fileURL: url, buildTag: nil)
        XCTAssertTrue(c.tasks.contains { $0.title == "First" })
        XCTAssertTrue(b.saveProblem?.contains("another copy") == true)
        XCTAssertTrue(b.tasks.contains { $0.title == "Second" }, "nothing is dropped from the open copy")
    }

    func testAnIdleSecondCopyHasNothingToLose() throws {
        let a = DataStore(fileURL: storeURL, buildTag: nil)
        a.upsert(TaskItem(title: "Initial"), in: \.tasks)
        a.saveNow()
        let b = DataStore(fileURL: storeURL, buildTag: nil)
        a.upsert(TaskItem(title: "First"), in: \.tasks)
        a.saveNow()
        b.saveNow()
        XCTAssertNil(b.saveProblem, "quitting an unused copy asks nothing")
        XCTAssertTrue(DataStore(fileURL: storeURL, buildTag: nil).tasks.contains { $0.title == "First" })
    }

    func testAMissingPlannerFileIsWrittenAgain() throws {
        let a = DataStore(fileURL: storeURL, buildTag: nil)
        a.upsert(TaskItem(title: "Kept"), in: \.tasks)
        a.saveNow()
        try FileManager.default.removeItem(at: storeURL)
        a.saveNow()
        XCTAssertNil(a.saveProblem)
        a.upsert(TaskItem(title: "Next"), in: \.tasks)
        a.saveNow()
        XCTAssertNil(a.saveProblem)
        XCTAssertEqual(Set(DataStore(fileURL: storeURL, buildTag: nil).tasks.map(\.title)), ["Kept", "Next"])
    }

    func testABusyLockIsRetried() throws {
        let a = DataStore(fileURL: storeURL, buildTag: nil)
        a.upsert(TaskItem(title: "Waits"), in: \.tasks)
        a.saveNow()
        let lock = Darwin.open(storeURL.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_NONBLOCK)
        XCTAssertGreaterThanOrEqual(lock, 0)
        a.upsert(TaskItem(title: "Then saved"), in: \.tasks)
        a.saveNow()
        XCTAssertNotNil(a.saveProblem)
        Darwin.close(lock)
        a.saveNow()
        XCTAssertNil(a.saveProblem)
        XCTAssertEqual(DataStore(fileURL: storeURL, buildTag: nil).tasks.count, 2)
    }
}

extension StoreSafetyTests {
    func testPastedStepsStayInOrderAcrossASecondBoundary() {
        let store = DataStore(fileURL: storeURL, buildTag: nil)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let steps = [0.9, 1.1, 1.2, 1.3, 2.1, 2.2].enumerated().map { index, offset in
            TaskItem(title: "Step \(index)", now: start.addingTimeInterval(offset))
        }
        store.mutate { $0.tasks = steps }
        store.saveNow()
        let reopened = DataStore(fileURL: storeURL, buildTag: nil)
        XCTAssertEqual(reopened.tasks.sorted { $0.createdAt < $1.createdAt }.map(\.id), steps.map(\.id))
        XCTAssertEqual(Set(reopened.tasks.map(\.createdAt)).count, steps.count)
    }
}
