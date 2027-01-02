import Foundation
import os

public enum ProductMigration {
    public static let previous = "OnTrack" // legacy-name
    public static let directory = folder(in: .applicationSupportDirectory)

    public static func folder(in root: URL, suffix: String = "",
                              move: (URL, URL) throws -> Void = FileManager.default.moveItem) -> URL {
        let old = root.appendingPathComponent(previous + suffix, isDirectory: true)
        let new = root.appendingPathComponent("DoBear" + suffix, isDirectory: true)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: new.path), fm.fileExists(atPath: old.path) else { return new }
        do { try move(old, new); return new }
        catch {
            Log.store.error("Folder migration failed, using original folder: \(error.localizedDescription, privacy: .public)")
            return old
        }
    }

    public static func preferences(_ defaults: UserDefaults, domain: String) {
        let values = defaults.persistentDomain(forName: domain) ?? [:]
        for (key, value) in values where key.localizedCaseInsensitiveContains(previous) {
            let next = key.replacingOccurrences(of: previous, with: "DoBear")
                .replacingOccurrences(of: previous.uppercased(), with: "DOBEAR")
                .replacingOccurrences(of: previous.lowercased(), with: "dobear")
                .replacingOccurrences(of: previous, with: "doBear", options: .caseInsensitive)
            if values[next] == nil { defaults.set(value, forKey: next) }
            defaults.removeObject(forKey: key)
        }
    }

    public static func recognizes(_ scheme: String?) -> Bool {
        scheme == "dobear" || scheme == previous.lowercased()
    }

    public static func matchesBlock(_ url: URL?, id: UUID) -> Bool {
        guard let url, recognizes(url.scheme), url.host == "block" else { return false }
        return UUID(uuidString: url.lastPathComponent) == id
    }

    public static func renameCalendar(title: String, id: String, saved: String?, marked: @autoclosure () -> Bool) -> Bool {
        title == previous && (saved == id || (saved == nil && marked()))
    }
}
