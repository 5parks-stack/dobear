import AppKit
import Combine
import DoBearCore

@MainActor public final class FocusEngine: ObservableObject {
    @Published public private(set) var session: FocusSession?
    @Published public private(set) var remaining: TimeInterval = 0
    @Published public private(set) var isPaused = false
    public let tracker = ActivityTracker()
    public let blocker = AppBlocker()
    public private(set) var taskBlockedDomains: Set<String> = []
    public func updateTaskBlocking(_ presets: [BlockPreset]) -> Bool {
        taskBlockedDomains = Set(presets.flatMap(\.domains).compactMap(normalDomain))
        return blocker.updateTaskApps(Set(presets.flatMap(\.apps)))
    }
    public let sounds = FocusSounds()
    public lazy var bridge = ExtensionBridge(engine: self)
    /// The browser showed its blocked page for a site.
    public var blockedSite: (() -> Void)?
    public var persist: ((FocusSession, [ActivitySpan]) -> Void)?
    private var pauseStart: Date?
    private var timer: Timer?
    private(set) var domainUnlocks: [String: Date] = [:]
    /// Current pomodoro phase (nil for continuous sessions).
    @Published public private(set) var phase: PomodoroPhase?
    public var endsAt: Date? {
        guard let session, !isPaused else { return nil }
        return session.start.addingTimeInterval(Self.plannedSeconds(session) + session.pausedSeconds)
    }
    public nonisolated static func plannedSeconds(_ s: FocusSession) -> Double { s.pomodoro?.totalSeconds ?? Double(s.plannedMinutes) * 60 }
    /// Active (unpaused) seconds since the session started.
    public func elapsed(now: Date = Date()) -> Double {
        guard let session else { return 0 }
        let paused = session.pausedSeconds + (pauseStart.map { now.timeIntervalSince($0) } ?? 0)
        return max(0, now.timeIntervalSince(session.start) - paused)
    }
    /// Seconds left in the current pomodoro phase.
    public var phaseRemaining: TimeInterval {
        guard let phase else { return remaining }
        return max(0, phase.end - elapsed())
    }
    public nonisolated static func targets(_ value: FocusSession, onBreak: Bool) -> FocusSession {
        guard onBreak, let list = value.breakPreset else { return value }
        var copy = value
        copy.blockedApps = list.apps
        copy.blockedDomains = list.domains
        return copy
    }
    public var blockingSession: FocusSession? {
        guard let session, !blockingRelaxed else { return nil }
        return Self.targets(session, onBreak: phase?.isBreak == true)
    }
    /// Blocking is lifted during a pomodoro break when the session allows it. A locked session never relaxes.
    public var blockingRelaxed: Bool {
        guard let session, let phase, phase.isBreak, let p = session.pomodoro else { return false }
        return p.relaxBlockingOnBreaks && !session.locked
    }
    /// Fires exactly once per ended session (timer, Complete, Stop, work done), after `session` is nil and
    /// after `persist` has recorded it. The UI closes every focus window here and shows the result card.
    public let ended = PassthroughSubject<FocusSession, Never>()
    private let chime: @MainActor (FocusSounds) -> Void
    public convenience init() { self.init(chime: { $0.chime() }) }
    init(chime: @escaping @MainActor (FocusSounds) -> Void) { self.chime = chime }
    public func start(_ value: FocusSession, preferences: FocusPreferences = .init()) {
        guard session == nil, value.end == nil, !value.isDeleted, value.plannedMinutes > 0 else { return }
        session = value
        phase = nil
        domainUnlocks.removeAll()
        tracker.start(value, preferences)
        tick()
        guard session != nil else { return }
        sounds.play(value.sound)
        blocker.start { [weak self] in (self?.blockingSession, self?.remaining ?? 0) }
        timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer!, forMode: .common)
        persist?(value, [])
    }
    private var lastCheckpoint = Date()
    private func tick() {
        if let endsAt {
            let left = max(0, endsAt.timeIntervalSinceNow)
            // Publish only when the shown whole second changes: the 0.5 s tick would otherwise redraw every
            // timer view (widget, menu bar, Today card) twice a second for no visible change.
            if left == 0 || left.rounded(.up) != remaining.rounded(.up) { remaining = left }
            if left == 0 { finish(cancelled: false); return }
        }
        if let p = session?.pomodoro, !isPaused {
            let next = p.phase(atElapsed: elapsed())
            if let next, let phase, next.index != phase.index { chime(sounds) }
            if next != phase { phase = next }
        }
        tracker.sample()
        sounds.keepPlaying()
        if !isPaused, var checkpoint = session, Date().timeIntervalSince(lastCheckpoint) >= 30 {
            lastCheckpoint = Date()
            checkpoint.updatedAt = lastCheckpoint
            persist?(checkpoint, tracker.spans)
        }
        blocker.refresh()
    }
    public func pause() {
        guard session != nil, !isPaused else { return }
        tick()
        guard let session else { return }
        pauseStart = Date()
        isPaused = true
        tracker.suspend()
        sounds.stop()
        persist?(session, tracker.spans)
    }
    public func resume() {
        guard var value = session, let pauseStart else { return }
        value.pausedSeconds += max(0, Date().timeIntervalSince(pauseStart))
        value.updatedAt = Date()
        session = value
        self.pauseStart = nil
        isPaused = false
        tracker.resume()
        sounds.play(value.sound)
        persist?(value, tracker.spans)
    }
    /// Rewinds only the current pomodoro phase to its start: same round, same completed rounds, same session.
    /// The time already spent in it is booked as paused, so it never counts as focus time.
    public func restartRound() {
        guard let value = session, let rewound = Self.rewound(value, elapsed: elapsed(), now: pauseStart ?? Date()) else { return }
        session = rewound
        if isPaused { remaining = max(0, Self.plannedSeconds(rewound) - elapsed()) }
        if let p = rewound.pomodoro { phase = p.phase(atElapsed: elapsed()) }
        tick()
        persist?(rewound, tracker.spans)
    }
    /// Pure rewind: adds the seconds spent in the current phase to `pausedSeconds`. Nil for continuous sessions.
    public nonisolated static func rewound(_ s: FocusSession, elapsed: Double, now: Date = Date()) -> FocusSession? {
        guard let p = s.pomodoro, let current = p.phase(atElapsed: elapsed) else { return nil }
        let spent = elapsed - current.start
        guard spent > 0 else { return nil }
        var value = s
        value.pausedSeconds += spent
        value.updatedAt = now
        return value
    }
    public enum CheckmarkTarget: Equatable {
        case task(UUID), part(UUID, UUID), block(UUID), timer
    }

    /// Only the explicit checkmark completes work early. A natural timer end still uses time credit.
    public nonisolated static func checkmarkTarget(_ session: FocusSession, blocks: [Block], tasks: [TaskItem]) -> CheckmarkTarget {
        let block = blocks.first { $0.id == session.blockId && !$0.isDeleted }
        if let id = session.taskId ?? block?.taskId, let task = tasks.first(where: { $0.id == id && !$0.isDeleted }) {
            if let part = session.subtaskId ?? block?.subtaskId {
                guard task.subtasks.contains(where: { $0.id == part }) else { return .timer }
                return .part(id, part)
            }
            return .task(id)
        }
        if let block { return .block(block.id) }
        return .timer
    }

    public func complete() { guard session?.locked != true || (endsAt?.timeIntervalSinceNow ?? 1) <= 0 else { return }; finish(cancelled: false) }
    public func cancel() { guard session?.locked != true else { return }; finish(cancelled: true) }
    /// The focused task or block was ticked off (anywhere): end and record the session. This also ends a
    /// locked session — the lock protects against quitting early, and the work is done.
    /// Returns true when a session was ended.
    @discardableResult public func endBecauseWorkDone() -> Bool {
        guard session != nil else { return false }
        finish(cancelled: false)
        return true
    }
    /// True when the session should end because its work is finished: the block or task was ticked off.
    /// Deleting the block or task ends an unlocked session too, but never a locked one (no escape hatch). One that was
    /// already deleted when the session began doesn't: the person chose to start it.
    public nonisolated static func workDone(_ session: FocusSession, blocks: [Block], tasks: [TaskItem]) -> Bool {
        func ends(completed: Date?, deleted: Date?) -> Bool {
            if let deleted { return !session.locked && deleted >= session.start }
            return completed != nil
        }
        if let id = session.blockId, let b = blocks.first(where: { $0.id == id }),
           ends(completed: b.completedAt, deleted: b.deletedAt) { return true }
        if let id = session.taskId, let t = tasks.first(where: { $0.id == id }) {
            if ends(completed: t.completedAt, deleted: t.deletedAt) { return true }
            if let part = t.subtasks.first(where: { $0.id == session.subtaskId }), part.isDone { return true }
        }
        return false
    }
    /// Focused work seconds of the running session so far (pauses excluded; Pomodoro: work phases only).
    public func liveWorkSeconds(now: Date = Date()) -> Double {
        guard let session else { return 0 }
        let active = elapsed(now: now)
        return session.pomodoro.map { $0.workSeconds(elapsed: active) } ?? active
    }
    /// Keep unconfirmed timers outside the session index, including all time and score calculations.
    @discardableResult
    public nonisolated static func holdInterrupted(_ data: inout AppData, live: UUID?, now: Date) -> Int {
        var pending = data.interruptedSessions ?? []
        let before = pending.count
        for var s in data.sessions where s.end == nil && !s.isDeleted && s.id != live {
            let last = data.activity[s.id]?.map(\.end).max() ?? s.start
            s.end = max(s.start, min(now, max(last, s.updatedAt)))
            s.score = nil
            pending.append(s)
        }
        guard pending.count > before else { return 0 }
        data.sessions.removeAll { $0.end == nil && !$0.isDeleted && $0.id != live }
        data.interruptedSessions = pending
        return pending.count - before
    }
    private func finish(cancelled: Bool) {
        guard var value = session else { return }
        let now = Date()
        if let pauseStart { value.pausedSeconds += max(0, now.timeIntervalSince(pauseStart)) }
        // The first tick after sleep can arrive hours after the timer ran out.
        let end = max(value.start, min(now, value.start.addingTimeInterval(Self.plannedSeconds(value) + value.pausedSeconds)))
        value.end = end
        if var p = value.pomodoro {
            p.roundsCompleted = p.completedRounds(elapsed: max(0, end.timeIntervalSince(value.start) - value.pausedSeconds))
            value.pomodoro = p
        }
        phase = nil
        value.updatedAt = now
        if cancelled { value.deletedAt = now }
        timer?.invalidate()
        timer = nil
        tracker.stop(at: end)
        blocker.stop()
        sounds.stop()
        session = nil
        remaining = 0
        isPaused = false
        pauseStart = nil
        domainUnlocks.removeAll()
        persist?(value, tracker.spans)
        ended.send(value)
        // Finish and persist the session before touching the audio device.
        if !cancelled && session == nil { chime(sounds) }
    }
    func unlockDomain(_ domain: String) -> Bool {
        guard !taskBlockedDomains.contains(where: { domain == $0 || domain.hasSuffix("." + $0) }),
              let session = blockingSession, session.blocking == .soft, !session.locked,
              session.blockedDomains.compactMap(normalDomain).contains(domain) else { return false }
        domainUnlocks[domain] = Date().addingTimeInterval(300)
        return true
    }
}

func normalDomain(_ input: String) -> String? {
    let name = input.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    guard !name.isEmpty, name.count <= 253, name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({
        !$0.isEmpty && $0.count <= 63 && $0.first != "-" && $0.last != "-" &&
        $0.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
    }) else { return nil }
    return name
}

enum BlockDecision: Equatable { case allow, shield, hide }
func decision(_ session: FocusSession, id: String, until: Date?, now: Date) -> BlockDecision {
    guard session.blockedApps.contains(id), session.blocking != .off else { return .allow }
    if session.blocking == .hard { return .hide }
    if !session.locked, let until, until > now { return .allow }
    return .shield
}

@MainActor public final class AppBlocker {
    public var shieldRequest: ((String, String, TimeInterval, Bool) -> Void)?
    private var observer: NSObjectProtocol?
    private var current: (() -> (FocusSession?, TimeInterval))?
    private var unlocks: [String: Date] = [:]
    private var presented: String?
    /// The app "Back to work" just put away. One that is still opening can come forward again by itself.
    private var leaving: (id: String, at: Date)?
    public let apps = FrontApps()
    private var taskApps: Set<String> = []
    func start(_ current: @escaping () -> (FocusSession?, TimeInterval)) {
        self.current = current
        unlocks.removeAll()
        presented = nil
        observe()
        refresh()
    }
    fileprivate func updateTaskApps(_ ids: Set<String>) -> Bool {
        guard ids != taskApps else { return false }
        taskApps = ids
        presented = nil
        if ids.isEmpty && current == nil { stop() } else { observe() }
        return true
    }
    private func observe() {
        guard observer == nil else { return }
        observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            MainActor.assumeIsolated {
                self?.presented = nil
                self?.check(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
            }
        }
    }
    public func isTaskBlocked(_ id: String) -> Bool { taskApps.contains(id) }
    private func isBlocked(_ id: String) -> Bool {
        taskApps.contains(id) || (current?().0).map { decision($0, id: id, until: unlocks[id], now: Date()) != .allow } ?? false
    }
    nonisolated static func justLeft(_ id: String, leaving: (id: String, at: Date)?, now: Date) -> Bool {
        leaving.map { $0.id == id && now.timeIntervalSince($0.at) < 1.5 } ?? false
    }
    /// "Back to work": the blocked app is hidden, never quit (it may hold unsaved work), and the app the person was in
    /// before it comes back. With none left to go back to, that is the Finder. Never DoBear.
    public func leave(_ id: String) {
        leaving = (id, Date())
        let finder = "com.apple.finder"
        let work = apps.work { $0 != id && !($0.map(isBlocked) ?? false) }
            ?? (isBlocked(finder) ? nil : NSRunningApplication.runningApplications(withBundleIdentifier: finder).first)
        let first = NSWorkspace.shared.frontmostApplication
        putAway(id)
        if let work, work != first { FrontApps.bring(work) }
        Task { [weak self] in
            // An app that is still opening ignores being hidden, so look again.
            for wait in [300, 600] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard let self, self.isBlocked(id) else { return }
                self.putAway(id)
                let front = NSWorkspace.shared.frontmostApplication
                // Anything else in front now is where the person went.
                guard let work, !work.isTerminated, front != work, front == nil || front == first || front == .current || front?.bundleIdentifier == id
                else { continue }
                FrontApps.bring(work, opening: work.bundleIdentifier != finder)
            }
        }
    }
    private func putAway(_ id: String) {
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) where !app.isHidden { apps.hide(app) }
    }
    public func refresh() { check(NSWorkspace.shared.frontmostApplication) }
    private func check(_ app: NSRunningApplication?) {
        guard let app, let id = app.bundleIdentifier, id != Bundle.main.bundleIdentifier else { return }
        if Self.justLeft(id, leaving: leaving, now: Date()), isBlocked(id) { return apps.hide(app) }
        if taskApps.contains(id) {
            guard presented != id else { return hideAgain(app) }
            presented = id
            apps.hide(app)
            shieldRequest?(app.localizedName ?? id, id, 0, false)
            return
        }
        guard let (value, remaining) = current?(), let value else { return }
        let result = decision(value, id: id, until: unlocks[id], now: Date())
        guard result != .allow else { return }
        guard presented != id else { return hideAgain(app) }
        presented = id
        // A soft shield must also stop interaction on a second display or behind the panel.
        // Only an explicit five-minute unlock brings the app back.
        apps.hide(app)
        shieldRequest?(app.localizedName ?? id, id, remaining, value.blocking == .soft && !value.locked)
    }
    /// An app that is still opening ignores being hidden the first time.
    private func hideAgain(_ app: NSRunningApplication) { if !app.isHidden { apps.hide(app) } }
    @discardableResult public func unlock(_ id: String) -> Bool {
        guard !taskApps.contains(id), let session = current?().0, session.blockedApps.contains(id), !session.locked, session.blocking == .soft else { return false }
        unlocks[id] = Date().addingTimeInterval(300)
        presented = nil
        return true
    }
    func stop() {
        if taskApps.isEmpty {
            if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            observer = nil
        }
        current = nil
        presented = nil
        unlocks.removeAll()
    }
}

@MainActor public final class ActivityTracker {
    public private(set) var spans: [ActivitySpan] = []
    private var session: FocusSession?
    private var preferences = FocusPreferences()
    private var last: ActivitySpan?
    private var domain: String?
    private var domainDate = Date.distantPast
    private var suspended = false
    func start(_ session: FocusSession, _ preferences: FocusPreferences) {
        self.preferences = preferences
        self.session = session
        spans = []
        last = nil
        domain = nil
        suspended = false
        sample()
    }
    func report(_ host: String?) {
        guard session != nil, !suspended, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.google.Chrome",
              !preferences.privateApps.contains("com.google.Chrome") else { return }
        domain = host
        domainDate = Date()
        sample()
    }
    static func category(_ id: String?, domain: String?, idle: Bool, session: FocusSession, preferences: FocusPreferences) -> ActivityCategory {
        if let id, preferences.privateApps.contains(id) { return .privateApp }
        if idle { return .idle }
        if let id, session.blockedApps.contains(id) { return .offPlan }
        if let domain, session.blockedDomains.compactMap(normalDomain).contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) { return .offPlan }
        if let id, preferences.onPlanApps.contains(id) { return .onPlan }
        return .neutral
    }
    private func flush(_ date: Date) {
        guard var prior = last else { return }
        // A long gap between samples means sleep, including when the timer expired before wake.
        if date.timeIntervalSince(prior.start) > 60 {
            prior = ActivitySpan(start: prior.start, end: date, bundleId: nil, appName: nil, domain: nil, category: .idle)
        }
        prior.end = date
        if let index = spans.indices.last, spans[index].end == prior.start, spans[index].category == prior.category,
           spans[index].bundleId == prior.bundleId, spans[index].domain == prior.domain, spans[index].appName == prior.appName {
            spans[index].end = date
        } else { spans.append(prior) }
        last = nil
    }
    func sample(now: Date = Date()) {
        guard let session, !suspended else { return }
        flush(now)
        let app = NSWorkspace.shared.frontmostApplication
        let id = app?.bundleIdentifier
        if id != "com.google.Chrome" || now.timeIntervalSince(domainDate) > 45 { domain = nil }
        let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .init(rawValue: UInt32.max)!) > 120
        let category = Self.category(id, domain: domain, idle: idle, session: session, preferences: preferences)
        let redact = category == .privateApp || category == .idle
        last = ActivitySpan(start: now, end: now, bundleId: redact ? nil : id, appName: redact ? nil : app?.localizedName,
                            domain: redact ? nil : domain, category: category)
    }
    func suspend() { flush(Date()); suspended = true }
    func resume() { suspended = false; sample() }
    func stop(at end: Date) {
        if let last, last.start < end { flush(end) }
        last = nil
        suspended = true
        session = nil
        domain = nil
    }
}
