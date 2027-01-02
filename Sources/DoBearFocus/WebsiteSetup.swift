import Foundation

/// Turns what someone typed or pasted into a bare site name such as "example.com". nil when it isn't a website.
public func siteName(_ input: String) -> String? {
    var text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let scheme = text.range(of: "://") {
        guard ["http", "https"].contains(String(text[..<scheme.lowerBound])) else { return nil }
        text = String(text[scheme.upperBound...])
    }
    text = String(text.prefix { !"/?#".contains($0) })
    guard !text.contains("@"), !text.contains(where: \.isWhitespace) else { return nil }
    if let colon = text.firstIndex(of: ":") {
        guard text[text.index(after: colon)...].allSatisfy(\.isNumber) else { return nil }
        text = String(text[..<colon])
    }
    if text.hasPrefix("www.") { text.removeFirst(4) }
    guard let name = normalDomain(text), name.contains("."),
          name.split(separator: ".").last?.contains(where: \.isLetter) == true else { return nil }
    return name
}

/// The browser extension that ships inside the app, saved out to a folder Chrome can load.
public enum ExtensionFolder {
    public static let folderName = "ChromeExtension"
    public static let savedName = "DoBear Blocker"

    public enum Failure: LocalizedError, Equatable {
        case missing, occupied, failed
        public var errorDescription: String? {
            switch self {
            case .missing: "This copy of DoBear doesn’t include the extension."
            case .occupied: "That name is already used by other files. Choose a different name."
            case .failed: "Couldn’t save the extension. Try another folder."
            }
        }
    }

    public static func bundled(in resources: URL?) -> URL? {
        guard let folder = resources?.appendingPathComponent(folderName, isDirectory: true), isExtension(folder) else { return nil }
        return folder
    }

    static func isExtension(_ folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("manifest.json")),
              let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return manifest["name"] as? String == savedName
    }

    /// Replaces only an earlier copy of the extension. Anything else at `destination` is left alone.
    public static func copy(from source: URL?, to destination: URL) throws {
        guard let source, isExtension(source) else { throw Failure.missing }
        let manager = FileManager.default
        let exists = manager.fileExists(atPath: destination.path)
        if exists && !isExtension(destination) { throw Failure.occupied }
        do {
            if exists {
                let staging = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
                defer { try? manager.removeItem(at: staging) }
                let next = staging.appendingPathComponent(destination.lastPathComponent)
                try manager.copyItem(at: source, to: next)
                _ = try manager.replaceItemAt(destination, withItemAt: next)
            } else {
                try manager.copyItem(at: source, to: destination)
            }
        } catch {
            throw Failure.failed
        }
    }
}
