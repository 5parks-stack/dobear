import AppKit

/// The apps the person has been in, newest last, by process id. No AppKit, so it is unit-tested.
struct AppTrail {
    let own: pid_t
    private(set) var seen: [pid_t] = []
    private var hiddenAt = Date.distantPast
    private var ownSince: Date?
    /// Hiding an app makes macOS bring the next one forward. For this long, that isn't the person's choice.
    static let settling = 1.0
    /// Opening a notification brings DoBear forward by itself. For this long, the person was in another app.
    static let arriving = 1.5

    init(own: pid_t) { self.own = own }
    mutating func came(_ pid: pid_t, now: Date = Date()) {
        guard now.timeIntervalSince(hiddenAt) > Self.settling else { return }
        ownSince = pid == own && !seen.isEmpty && seen.last != own ? now : nil
        seen.removeAll { $0 == pid }
        seen.append(pid)
        if seen.count > 20 { seen.removeFirst() }
    }
    mutating func hid(now: Date = Date()) { hiddenAt = now }
    /// The latest app that can still be gone back to. Never DoBear.
    func last(where usable: (pid_t) -> Bool) -> pid_t? { seen.last { $0 != own && usable($0) } }
    func justArrived(now: Date = Date()) -> Bool { ownSince.map { now.timeIntervalSince($0) < Self.arriving } ?? false }
}

/// Follows which app is in front, so DoBear can put the person back where they were.
@MainActor public final class FrontApps {
    private(set) var trail = AppTrail(own: ProcessInfo.processInfo.processIdentifier)
    private var observer: NSObjectProtocol?

    public func watch() {
        guard observer == nil else { return }
        if let app = NSWorkspace.shared.frontmostApplication { trail.came(app.processIdentifier) }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
                self?.trail.came(app.processIdentifier)
            }
        }
    }
    func hide(_ app: NSRunningApplication) {
        trail.hid()
        app.hide()
    }
    public var justArrived: Bool { trail.justArrived() }
    /// The app the person was last in: still open, not put away, and allowed.
    public func work(allowed: (String?) -> Bool = { _ in true }) -> NSRunningApplication? {
        trail.last { pid in
            guard let app = NSRunningApplication(processIdentifier: pid) else { return false }
            return !app.isTerminated && !app.isHidden && app.activationPolicy == .regular && allowed(app.bundleIdentifier)
        }.flatMap { NSRunningApplication(processIdentifier: $0) }
    }
    /// `opening` acts as a click in the Dock does. macOS can ignore a plain `activate` from an app that isn't in front itself.
    public static func bring(_ app: NSRunningApplication, opening: Bool = false) {
        if opening, let url = app.bundleURL {
            let how = NSWorkspace.OpenConfiguration()
            how.activates = true
            how.addsToRecentItems = false
            NSWorkspace.shared.openApplication(at: url, configuration: how)
        } else if NSApplication.shared.isActive {
            NSApplication.shared.yieldActivation(to: app)
            app.activate(from: .current, options: [])
        } else {
            app.activate(options: [])
        }
    }
}

/// What asked for the Start focus window.
public enum FocusStartCue: Sendable { case person, notification, automatic }

/// A sheet in DoBear's own window, or a floating window above whatever app is in front.
public enum FocusStartPlace: Equatable, Sendable {
    case sheet, floating
    public static func pick(_ cue: FocusStartCue, active: Bool, justArrived: Bool, mainWindowShowing: Bool) -> Self {
        active && mainWindowShowing && !(cue == .notification && justArrived) ? .sheet : .floating
    }
}
