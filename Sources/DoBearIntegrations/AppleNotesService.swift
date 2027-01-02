import AppKit
import CoreServices
import DoBearCore

/// Apple Notes through Apple events (NSAppleScript) on Notes.app. Notes live in a "DoBear" folder of the
/// default account. Every method blocks: call from a background queue. Scripts carry their own timeout.
public final class AppleScriptNotesService: AppleNotesService, @unchecked Sendable {
    public static let bundleId = "com.apple.Notes"
    private let lock = NSLock()
    private let timeout: Int
    public init(timeoutSeconds: Int = 30) { timeout = timeoutSeconds }

    public enum NotesError: LocalizedError {
        case notAllowed, notRunning, script(String)
        public var errorDescription: String? {
            switch self {
            case .notAllowed: "DoBear isn’t allowed to control Notes. Turn it on in System Settings › Privacy & Security › Automation › DoBear."
            case .notRunning: "Notes isn’t available."
            case .script(let message): "Apple Notes: " + message
            }
        }
    }

    public func automationAccess(ask: Bool) -> AccessState {
        if ask, NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleId).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleId) {
            // The permission check needs Notes running; start it in the background without activating it.
            let config = NSWorkspace.OpenConfiguration()
            config.activates = false
            config.hides = true
            let done = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in done.signal() }
            _ = done.wait(timeout: .now() + 10)
        }
        let target = NSAppleEventDescriptor(bundleIdentifier: Self.bundleId)
        guard let desc = target.aeDesc else { return .notDetermined }
        let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch Int(status) {
        case Int(noErr): return .granted
        case -1743: return .denied            // errAEEventNotPermitted
        default: return .notDetermined        // -1744 would ask, -600 Notes not running
        }
    }

    func folderScript(_ body: String) -> String {
        """
        with timeout of \(timeout) seconds
        tell application id "\(Self.bundleId)"
        set acct to default account
        set folderName to "DoBear"
        if exists folder "\(ProductMigration.previous)" of acct then set folderName to "\(ProductMigration.previous)"
        if not (exists folder folderName of acct) then make new folder at acct with properties {name:folderName}
        set f to folder folderName of acct
        \(body)
        end tell
        end timeout
        """
    }

    private func run(_ source: String) throws -> NSAppleEventDescriptor {
        lock.lock(); defer { lock.unlock() }
        guard let script = NSAppleScript(source: source) else { throw NotesError.script("couldn’t compile the script") }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let code = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            if code == -1743 { throw NotesError.notAllowed }
            if code == -600 { throw NotesError.notRunning }
            throw NotesError.script((error[NSAppleScript.errorMessage] as? String) ?? "error \(code)")
        }
        return result
    }

    private static func literal(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func list(_ d: NSAppleEventDescriptor?) -> [NSAppleEventDescriptor] {
        guard let d, d.numberOfItems > 0 else { return [] }
        return (1...d.numberOfItems).compactMap { d.atIndex($0) }
    }

    private static func note(_ d: NSAppleEventDescriptor) throws -> AppleNote {
        let parts = list(d)
        guard parts.count == 3, let id = parts[0].stringValue else { throw NotesError.script("unexpected reply") }
        return AppleNote(id: id, text: NotesText.markdown(fromHTML: parts[1].stringValue ?? ""), modifiedAt: parts[2].dateValue ?? Date())
    }

    public func fetchNotes() throws -> [AppleNote] {
        let reply = try run(folderScript("return {id of every note of f, body of every note of f, modification date of every note of f, password protected of every note of f}"))
        return try Self.decodeNotes(reply)
    }

    static func decodeNotes(_ reply: NSAppleEventDescriptor) throws -> [AppleNote] {
        let columns = Self.list(reply)
        guard columns.count == 4 else { throw NotesError.script("unexpected reply") }
        let ids = Self.list(columns[0]), bodies = Self.list(columns[1]), dates = Self.list(columns[2]), locks = Self.list(columns[3])
        // A partial column could pair a body or lock flag with a different id, or look like a deletion.
        guard bodies.count == ids.count, dates.count == ids.count, locks.count == ids.count else {
            throw NotesError.script("unexpected reply")
        }
        return try ids.indices.map { i in
            guard let id = ids[i].stringValue, !id.isEmpty, let date = dates[i].dateValue else {
                throw NotesError.script("unexpected reply")
            }
            return AppleNote(id: id, text: NotesText.markdown(fromHTML: bodies[i].stringValue ?? ""), modifiedAt: date,
                             locked: locks[i].booleanValue)
        }
    }

    public func createNote(text: String) throws -> AppleNote {
        let html = Self.literal(NotesText.html(fromMarkdown: text))
        return try Self.note(run(folderScript("""
        set n to make new note at f with properties {body:\(html)}
        return {id of n, body of n, modification date of n}
        """)))
    }

    public func updateNote(id: String, text: String) throws -> AppleNote {
        let html = Self.literal(NotesText.html(fromMarkdown: text))
        return try Self.note(run(folderScript("""
        set n to note id \(Self.literal(id))
        if (count of attachments of n) > 0 then error "a note with pictures or files was left as it is, so they aren’t lost."
        set body of n to \(html)
        return {id of n, body of n, modification date of n}
        """)))
    }

    public func deleteNote(id: String) throws {
        _ = try run(folderScript("""
        if exists note id \(Self.literal(id)) then delete note id \(Self.literal(id))
        """))
    }
}
