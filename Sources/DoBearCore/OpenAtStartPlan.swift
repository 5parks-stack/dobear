import Foundation

/// Deterministic rules for "Open at start" (the app's `OpenAtStart` only does the opening and the focus session).
///
/// - A block launches once per occurrence, only while it runs, and only with enough time left (so waking the Mac
///   at 4:58 never opens a 4–5 pm block's files, and waking at 9 pm never opens a 5 pm block).
/// - Deleted or completed blocks, and blocks of a deleted, completed or skipped task, never launch.
/// - Moving a block earlier, or later by less than `refireGap`, does not launch it again; a real reschedule does.
/// - A running focus session is never replaced: another task's block waits until that session ends, and a block of
///   the same task as the running session opens only its own items (the task's files are already open).
public enum OpenAtStartPlan {
    /// A block needs at least this much time left to launch (or half its length, for short blocks).
    public static let minRemaining: TimeInterval = 5 * 60
    /// A launched block launches again only if it moved later than this past the fired occurrence.
    public static let refireGap: TimeInterval = 30 * 60
    /// Ledger entries for occurrences older than this are dropped.
    public static let ledgerKeep: TimeInterval = 2 * 86400

    /// Block id → start of the occurrence that was launched.
    public typealias Ledger = [UUID: Date]

    /// The focus session running now, if any.
    public struct Ongoing: Equatable, Sendable {
        public var blockId: UUID?
        public var taskId: UUID?
        public init(blockId: UUID?, taskId: UUID?) { self.blockId = blockId; self.taskId = taskId }
    }

    public struct Launch: Equatable, Sendable {
        public var blockId: UUID
        public var items: [LaunchItem]
        /// Start the block's focus session (paused). False when a session is already running.
        public var startFocus: Bool
    }

    // MARK: Items

    /// True when the block's task (if any) still wants its files opened.
    public static func taskAllows(_ task: TaskItem?) -> Bool {
        guard let task else { return true }
        return task.deletedAt == nil && task.completedAt == nil && task.status != .done && task.skippedFor == nil
    }

    /// The block's own items, then its task's, without repeats (same link or file twice opens once).
    public static func items(for block: Block, task: TaskItem?) -> [LaunchItem] {
        let own = block.openAtStart ?? []
        let shared = taskAllows(task) ? (task?.openAtStart ?? []) : []
        return dedupe(own + shared)
    }

    public static func dedupe(_ items: [LaunchItem]) -> [LaunchItem] {
        var seen = Set<String>(), out: [LaunchItem] = []
        for item in items {
            let key = dedupeKey(item.url)
            let idKey = "id:\(item.id.uuidString)"
            guard !seen.contains(idKey), key.isEmpty || !seen.contains(key) else { continue }
            seen.insert(idKey)
            if !key.isEmpty { seen.insert(key) }
            out.append(item)
        }
        return out
    }

    /// Identity of a launch URL: exact, except the scheme and host, which are case-insensitive. Path, query,
    /// fragment, user info and port keep their case, so distinct pages, tokens and files stay distinct.
    public static func dedupeKey(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var c = URLComponents(string: text), c.scheme != nil else { return text }
        c.scheme = c.scheme?.lowercased()
        if let host = c.percentEncodedHost { c.percentEncodedHost = host.lowercased() }
        return c.string ?? text
    }

    // MARK: Timing

    /// The block itself may launch (ignores time).
    public static func isLaunchable(_ block: Block, task: TaskItem?) -> Bool {
        block.deletedAt == nil && block.completedAt == nil && block.end > block.start && taskAllows(task)
            && (!items(for: block, task: task).isEmpty || (task != nil && [.routine, .task, .focus].contains(block.kind)))
    }

    /// Running now with enough time left to be worth opening.
    public static func isRunningFresh(_ block: Block, now: Date) -> Bool {
        guard block.start <= now, now < block.end else { return false }
        let needed = min(minRemaining, block.duration / 2)
        return block.end.timeIntervalSince(now) >= needed
    }

    public static func hasFired(_ block: Block, ledger: Ledger) -> Bool {
        guard let fired = ledger[block.id] else { return false }
        return block.start < fired.addingTimeInterval(refireGap)
    }

    public static func record(_ block: Block, in ledger: inout Ledger) {
        ledger[block.id] = block.start
    }

    public static func prune(_ ledger: Ledger, now: Date) -> Ledger {
        ledger.filter { $0.value > now.addingTimeInterval(-ledgerKeep) }
    }

    /// Reads the older "blockId@startSeconds" → fired-time store so an upgrade doesn't relaunch a running block.
    public static func migrateLegacy(_ legacy: [String: Double]) -> Ledger {
        var out: Ledger = [:]
        for key in legacy.keys {
            let parts = key.split(separator: "@")
            guard parts.count == 2, let id = UUID(uuidString: String(parts[0])), let secs = Double(parts[1]) else { continue }
            let start = Date(timeIntervalSince1970: secs)
            if let have = out[id], have >= start { continue }
            out[id] = start
        }
        return out
    }

    // MARK: Decisions

    /// What to launch now. Blocks are taken in start order; the first one without a running session starts focus.
    /// Blocks held back by another task's running session are left out and not recorded, so they launch later.
    public static func due(blocks: [Block], task: (UUID?) -> TaskItem?, ledger: Ledger, ongoing: Ongoing?, now: Date) -> [Launch] {
        var ongoing = ongoing
        var out: [Launch] = []
        let candidates = blocks
            .filter { isRunningFresh($0, now: now) && !hasFired($0, ledger: ledger) }
            .sorted { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }
        for block in candidates {
            let t = task(block.taskId)
            guard isLaunchable(block, task: t) else { continue }
            guard let launch = decide(block, task: t, ongoing: ongoing) else { continue }
            out.append(launch)
            if launch.startFocus { ongoing = Ongoing(blockId: block.id, taskId: block.taskId) }
        }
        return out
    }

    /// One block against the running session (nil = held back for now). Also used when focus is started by hand.
    public static func decide(_ block: Block, task: TaskItem?, ongoing: Ongoing?, wantsFocus: Bool = true) -> Launch? {
        let all = items(for: block, task: task)
        guard let ongoing else { return Launch(blockId: block.id, items: all, startFocus: wantsFocus) }
        if ongoing.blockId == block.id { return Launch(blockId: block.id, items: all, startFocus: false) }
        if let tid = block.taskId, ongoing.taskId == tid {
            return Launch(blockId: block.id, items: dedupe(block.openAtStart ?? []), startFocus: false)
        }
        return nil
    }

    /// When the next block should launch (its start), for a one-shot timer. Nil when nothing is ahead.
    public static func nextStart(blocks: [Block], task: (UUID?) -> TaskItem?, ledger: Ledger, now: Date) -> Date? {
        blocks
            .filter { $0.start > now && !hasFired($0, ledger: ledger) }
            .filter { isLaunchable($0, task: task($0.taskId)) }
            .map(\.start)
            .min()
    }
}
