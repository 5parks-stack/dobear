import Foundation

/// Why the store opened in safe mode (saves blocked).
public struct StoreSafeMode: Equatable, Sendable {
    public enum Reason: String, Sendable {
        /// store.json exists but could not be read or decoded.
        case unreadable
        /// store.json was written by a newer DoBear (schemaVersion above `StoreMigrations.currentSchemaVersion`).
        case newerVersion
        /// A migration was needed but the pre-upgrade backup (or the migration itself) failed.
        case migrationFailed
    }
    public var reason: Reason
    /// The technical error, for the log and the alert.
    public var detail: String
    /// Where the untouched copy of the store lives (the moved-aside copy, or store.json itself).
    public var keptFileURL: URL?

    /// Short alert copy.
    public var title: String { "DoBear couldn’t open your data safely" }
    public var message: String {
        let place = keptFileURL?.path ?? "your DoBear folder"
        switch reason {
        case .unreadable:
            return "store.json couldn’t be read. A copy is at \(place). DoBear won’t save anything until it’s fixed."
        case .newerVersion:
            return "Your data was saved by a newer DoBear. It’s untouched at \(place). DoBear won’t save anything in this version."
        case .migrationFailed:
            return "Upgrading your data failed. It’s untouched at \(place). DoBear won’t save anything until it’s fixed."
        }
    }
}

/// Ordered schema migrations. Each step upgrades data stored at `from` to `from + 1`.
public enum StoreMigrations {
    public static let currentSchemaVersion = 3

    public struct Step: Sendable {
        public let from: Int
        public let apply: @Sendable (inout AppData) throws -> Void
    }

    /// Keep sorted by `from`. Steps must be additive: never drop or rename user data.
    public static let steps: [Step] = [
        // v1 → v2: identity. Exercises the backup + migration path; Round 2b adds real data changes.
        Step(from: 1) { _ in },
        Step(from: 2) { TaskParts.migrate(&$0) },
    ]

    public struct MigrationError: Error, CustomStringConvertible {
        public let description: String
    }

    /// Runs every step from `stored` up to `currentSchemaVersion` and stamps the new version.
    public static func migrate(_ data: inout AppData, from stored: Int, steps: [Step] = StoreMigrations.steps) throws {
        var version = stored
        while version < currentSchemaVersion {
            guard let step = steps.first(where: { $0.from == version }) else {
                throw MigrationError(description: "no migration from schema v\(version)")
            }
            try step.apply(&data)
            version += 1
            data.schemaVersion = version
        }
    }
}

/// Loads store.json with the Round 1 safety rules: unreadable files are copied aside and block saves,
/// newer schemas block saves, older schemas are backed up and migrated.
enum StoreLoader {
    struct Outcome {
        var data: AppData
        var safeMode: StoreSafeMode?
        var migrated = false
    }
    /// How many files `backups/` keeps.
    static let backupLimit = 10

    private struct VersionPeek: Decodable { var schemaVersion: Int? }

    static func load(from url: URL, buildTag: String? = nil) -> Outcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return Outcome(data: AppData()) }   // first launch
        let bytes: Data
        do { bytes = try Data(contentsOf: url) } catch { return unreadable(url, error) }

        let stored: Int
        do { stored = try DataStore.decoder.decode(VersionPeek.self, from: bytes).schemaVersion ?? 1 } catch {
            return unreadable(url, error)
        }
        if stored > StoreMigrations.currentSchemaVersion {
            // Show what we can, but never write: this build doesn't know the newer format.
            let shown = (try? DataStore.decoder.decode(AppData.self, from: bytes)) ?? AppData()
            return Outcome(data: shown, safeMode: StoreSafeMode(
                reason: .newerVersion, detail: "stored schema v\(stored) > supported v\(StoreMigrations.currentSchemaVersion)",
                keptFileURL: url))
        }

        var decoded: AppData
        do { decoded = try DataStore.decoder.decode(AppData.self, from: bytes) } catch { return unreadable(url, error) }

        if let buildTag { backupForNewBuild(store: url, bytes: bytes, buildTag: buildTag) }
        guard stored < StoreMigrations.currentSchemaVersion else { return Outcome(data: decoded) }

        // Pre-upgrade backup first; no backup, no migration.
        guard let backup = writeBackup(bytes, store: url, name: "store-v\(stored)") else {
            return Outcome(data: decoded, safeMode: StoreSafeMode(
                reason: .migrationFailed, detail: "pre-upgrade backup failed", keptFileURL: url))
        }
        do {
            try StoreMigrations.migrate(&decoded, from: stored)
        } catch {
            Log.store.error("Migration from v\(stored) failed: \(String(describing: error), privacy: .public)")
            return Outcome(data: decoded, safeMode: StoreSafeMode(
                reason: .migrationFailed, detail: String(describing: error), keptFileURL: backup))
        }
        Log.store.notice("Migrated store v\(stored) → v\(StoreMigrations.currentSchemaVersion); backup at \(backup.path, privacy: .public)")
        return Outcome(data: decoded, migrated: true)
    }

    private static func unreadable(_ url: URL, _ error: Error) -> Outcome {
        Log.store.error("store.json unreadable: \(String(describing: error), privacy: .public)")
        let copy = copyAside(url, prefix: "store.unreadable")
        return Outcome(data: AppData(), safeMode: StoreSafeMode(
            reason: .unreadable, detail: String(describing: error), keptFileURL: copy ?? url))
    }

    // MARK: Files

    static func timestamp(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return f.string(from: date)
    }

    /// Copies `url` to `<prefix>-<timestamp>.json` next to it. Never deletes or moves the original.
    @discardableResult
    static func copyAside(_ url: URL, prefix: String) -> URL? {
        let dest = uniqueURL(in: url.deletingLastPathComponent(), base: "\(prefix)-\(timestamp())")
        return Log.attempt("copy store aside", Log.store) {
            try FileManager.default.copyItem(at: url, to: dest)
            Log.store.notice("Kept a copy of the store at \(dest.path, privacy: .public)")
            return dest
        }
    }

    static func backupsURL(for store: URL) -> URL {
        store.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
    }

    /// Writes `bytes` to `backups/<name>-<timestamp>.json` and prunes to the newest `backupLimit`.
    @discardableResult
    static func writeBackup(_ bytes: Data, store: URL, name: String) -> URL? {
        let dir = backupsURL(for: store)
        let result: URL? = Log.attempt("write backup \(name)", Log.store) {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = uniqueURL(in: dir, base: "\(name)-\(timestamp())")
            try bytes.write(to: dest, options: [.atomic])
            return dest
        }
        // Per-build and pre-upgrade backups are pruned separately, so frequent rebuilds never push out the upgrade backup.
        if result != nil { pruneBackups(in: dir, prefix: name.hasPrefix("store-build-") ? "store-build-" : "store-v") }
        return result
    }

    /// Once per app build (tracked in `backups/last-build`): a cheap copy before the new build touches the data.
    static func backupForNewBuild(store: URL, bytes: Data, buildTag: String) {
        let marker = backupsURL(for: store).appendingPathComponent("last-build")
        if let last = try? String(contentsOf: marker, encoding: .utf8), last == buildTag { return }
        let safeTag = buildTag.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" ? $0 : "_" }
        guard writeBackup(bytes, store: store, name: "store-build-\(String(safeTag))") != nil else { return }
        Log.attempt("write build marker", Log.store) { try buildTag.write(to: marker, atomically: true, encoding: .utf8) }
    }

    /// Keeps the newest `limit` `<prefix>*.json` backups (by the timestamp in the name). Never touches other files.
    static func pruneBackups(in dir: URL, limit: Int = backupLimit, prefix: String = "store-") {
        guard let names = Log.attempt("list backups", Log.store, { try FileManager.default.contentsOfDirectory(atPath: dir.path) })
        else { return }
        let backups = names.compactMap { name -> (String, String)? in
            guard name.hasPrefix(prefix), name.hasSuffix(".json"), let stamp = stampOf(name) else { return nil }
            return (stamp, name)
        }.sorted { $0 > $1 }   // newest first
        for (_, name) in backups.dropFirst(limit) {
            Log.attempt("prune backup \(name)", Log.store) { try FileManager.default.removeItem(at: dir.appendingPathComponent(name)) }
        }
    }

    /// The `yyyyMMdd-HHmmss-SSS` stamp (plus any `-n` dedupe suffix) at the end of a backup name.
    static func stampOf(_ name: String) -> String? {
        let stem = String(name.dropLast(".json".count))
        guard let r = stem.range(of: #"\d{8}-\d{6}-\d{3}(-\d+)?$"#, options: .regularExpression) else { return nil }
        let raw = String(stem[r])
        // Pad the dedupe counter so string order matches time order.
        let parts = raw.split(separator: "-")
        let n = parts.count > 3 ? Int(parts[3]) ?? 0 : 0
        return "\(parts[0])-\(parts[1])-\(parts[2])-\(String(format: "%06d", n))"
    }

    private static func uniqueURL(in dir: URL, base: String) -> URL {
        var url = dir.appendingPathComponent("\(base).json")
        var n = 1
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base)-\(n).json"); n += 1
        }
        return url
    }
}
