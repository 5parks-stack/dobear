import Foundation
import Combine

/// Everything DoBear persists. One JSON file, atomic writes. Records carry tombstones for future sync.
public struct AppData: Codable, Sendable {
    public var schemaVersion: Int = StoreMigrations.currentSchemaVersion
    public var settings = AppSettings()
    public var seasons: [Season] = []
    public var goals: [Goal] = []
    public var milestones: [Milestone] = []
    public var tasks: [TaskItem] = []
    public var blocks: [Block] = []
    public var interruptedSessions: [FocusSession]?
    public var sessions: [FocusSession] = []
    public var reflections: [Reflection] = []
    public var screenTimeRewards: ScreenTimeRewards?
    public var aiLog: [AIRequestLogEntry] = []
    /// Per-session activity spans (local only, never synced or sent unless AI appActivity sharing allows).
    public var activity: [UUID: [ActivitySpan]] = [:]
    /// Habits (round 5b). Optional so older stores decode.
    public var habits: [Habit]?
    /// Notes attached to tasks, blocks, events, goals and sessions (round 5). Optional so older stores decode.
    public var notes: [Note]?
    /// End-of-task feedback (round 5). Optional so older stores decode.
    public var feedback: [TaskFeedback]?
    /// Custom task lists (round 7). Optional so older stores decode.
    public var taskLists: [TaskList]?
    /// Goal status changes and milestone completions (goal history). Optional so older stores decode.
    public var goalHistory: [GoalStatusEntry]?
    /// Applied rule/coach suggestions (change sets). Optional so older stores decode.
    public var appliedSuggestions: [AppliedSuggestion]?
    /// Goal kinds: scores, attempts, shipped items and check-ins (additive).
    public var goalLog: [GoalLogEntry]?
    /// Repeating protected windows (additive). Their blocks are kept in place by `ProtectedWindows.sync`.
    public var protectedRules: [ProtectedRule]?
    /// Work the planner couldn't place, or the user parked (task ids, additive). A task leaves the list once it is
    /// booked, done or deleted (`NotPlaced.items`). Nothing that doesn't fit is ever dropped silently.
    public var notPlaced: [UUID]?
    /// The last day whose missed work was reviewed (start of day, additive). The daily review covers later days.
    public var missedReviewedThrough: Date?
    /// Events whose "Any follow-ups?" was closed: event id to its end (additive, old ones are pruned). Not part of
    /// any undo step, so ⌘Z never brings the question back.
    public var followUpsClosed: [String: Date]?
    /// The time zone whole days (due dates, habit ticks, rest days) are written in (additive). See `moveDays`.
    public var dayZone: String?
    public init() {}
    /// True when nothing the user made is stored (settings alone don't count). Used by the empty-save guard.
    public var looksEmpty: Bool {
        seasons.isEmpty && goals.isEmpty && milestones.isEmpty && tasks.isEmpty && blocks.isEmpty && sessions.isEmpty
            && (interruptedSessions ?? []).isEmpty && reflections.isEmpty && (habits ?? []).isEmpty
            && (notes ?? []).isEmpty && (taskLists ?? []).isEmpty
    }
    /// Non-optional views for `DataStore.upsert(_:in:)` key paths.
    public var noteList: [Note] { get { notes ?? [] } set { notes = newValue } }
    public var feedbackList: [TaskFeedback] { get { feedback ?? [] } set { feedback = newValue } }
    public var goalLogList: [GoalLogEntry] { get { goalLog ?? [] } set { goalLog = newValue } }
}

/// Single source of truth for the UI. All mutations go through here so they are persisted and undoable.
@MainActor
public final class DataStore: ObservableObject {
    /// Every assignment (mutate, undo, erase) bumps `revision` and drops the derived caches of the collections
    /// that changed. Untouched arrays share storage with the old value, so those checks are O(1).
    @Published public private(set) var data: AppData {
        didSet { revision &+= 1; cache.invalidate(from: oldValue, to: data) }
    }
    /// Monotonic data revision. Views use it as a cheap `.animation(value:)` / `.task(id:)` key.
    public private(set) var revision: Int = 0
    private var cache = DerivedCache()
    /// Lazily built, revision-scoped derived views of `data`. Not published: rebuilding is driven by `data`.
    private struct DerivedCache {
        var goals: [Goal]?, tasks: [TaskItem]?, blocks: [Block]?, milestones: [Milestone]?
        var sessions: [FocusSession]?, reflections: [Reflection]?, habits: [Habit]?
        var notes: [Note]?, feedback: [TaskFeedback]?
        var goalById: [UUID: Goal]?, taskById: [UUID: TaskItem]?, blockById: [UUID: Block]?
        /// Live blocks sorted by start, plus the longest duration, for O(log n + k) interval queries.
        var blocksByStart: [Block]?, maxBlockDuration: TimeInterval = 0

        mutating func invalidate(from old: AppData, to new: AppData) {
            if old.goals != new.goals { goals = nil; goalById = nil }
            if old.tasks != new.tasks { tasks = nil; taskById = nil }
            if old.blocks != new.blocks { blocks = nil; blockById = nil; blocksByStart = nil; maxBlockDuration = 0 }
            if old.milestones != new.milestones { milestones = nil }
            if old.sessions != new.sessions { sessions = nil }
            if old.reflections != new.reflections { reflections = nil }
            if old.habits != new.habits { habits = nil }
            if old.notes != new.notes { notes = nil }
            if old.feedback != new.feedback { feedback = nil }
        }
    }
    /// Serial queue for JSON encoding and disk writes, so saves never stall the main thread.
    private let writer: StoreWriter
    private let ioQueue = DispatchQueue(label: "DoBear.store.io", qos: .utility)
    @Published public private(set) var pendingChangeSet: ChangeSet?
    public let fileURL: URL
    /// Undoable steps: the data just before and just after one user action. Undo reverses only the records that
    /// step changed, so later background writes (focus sessions, sync pulls, settings) are kept.
    private var undoStack: [UndoStep] = []
    private var redoStack: [UndoStep] = []
    /// True for the rest of the run-loop turn after an undoable change (see `mutate`).
    private var stepOpen = false
    private var saveWorkItem: DispatchWorkItem?
    private var immediateSaveCount = 0

    /// Set when the store could not be loaded safely. While set, nothing is written to `fileURL`.
    @Published public private(set) var safeMode: StoreSafeMode?
    /// The last save didn't reach the disk: why, in plain words. Cleared by the next save that works. The app shows it until
    /// then, retries by itself, and asks before quitting.
    @Published public private(set) var saveProblem: String?
    private var saveRetry: DispatchWorkItem?
    /// How long until a failed save is tried again.
    var saveRetryDelay: TimeInterval = 15
    /// The loaded store had user content: an empty snapshot is then never saved (except through `eraseAll`).
    private var loadedHadContent = false

    public init(fileURL: URL = DataStore.defaultURL, buildTag: String? = DataStore.currentAppBuild) {
        self.fileURL = fileURL
        writer = StoreWriter(fileURL)
        let firstLaunch = !FileManager.default.fileExists(atPath: fileURL.path)
        let outcome = StoreLoader.load(from: fileURL, buildTag: buildTag)
        var fixed = outcome.data
        if firstLaunch, outcome.safeMode == nil { Defaults.newUserSettings(&fixed.settings, calendar: AppCalendar.current) }
        // Decoding bypasses Goal's number limits. Apply the same setters to older planners before counting minutes.
        for (i, goal) in outcome.data.goals.enumerated() {
            fixed.goals[i].weeklyHours = goal.weeklyHours
            fixed.goals[i].targetHours = goal.targetHours
            fixed.goals[i].targetValue = goal.targetValue
            fixed.goals[i].progressValue = goal.progressValue
            fixed.goals[i].bandMin = goal.bandMin
            fixed.goals[i].bandMax = goal.bandMax
        }
        DataStore.keepWithinReason(&fixed)
        _ = fixed.followTimeZone()
        DataStore.repairDuplicateTaskIds(&fixed)
        DataStore.repairDuplicateBlockIds(&fixed)
        DataStore.repairDuplicateIds(&fixed.goals, id: \.id)
        if fixed.habits != nil { DataStore.repairDuplicateIds(&fixed.habits!, id: \.id) }
        DataStore.syncBlockFields(for: outcome.data.tasks.filter { $0.deletedAt == nil }, in: &fixed)
        DataStore.dropOpenBlocks(of: Set(fixed.tasks.filter { $0.deletedAt != nil }.map(\.id)),
                                 goals: Set(fixed.goals.filter { $0.isDeleted }.map(\.id)), in: &fixed, now: Date())
        self.data = fixed
        writer.saved = fixed
        self.safeMode = outcome.safeMode
        self.loadedHadContent = !fixed.looksEmpty
        if let mode = outcome.safeMode {
            Log.store.error("Safe mode, saves blocked: \(mode.reason.rawValue, privacy: .public) \(mode.detail, privacy: .public)")
        } else if outcome.migrated {
            // Persist the upgraded file now (the old one is already backed up).
            saveProblem = writer.write(fixed).map(DataStore.saveProblem)
        }
    }

    /// The Mac's time zone changed while DoBear is open. Undo steps hold days in the old one, so they go.
    public func followTimeZone() {
        var next = data
        guard next.followTimeZone() else { return }
        undoStack.removeAll(); redoStack.removeAll()
        data = next
        scheduleSave()
    }

    /// A number no screen can enter (a file edited by hand, a bad import) must not crash or freeze every launch.
    static func keepWithinReason(_ d: inout AppData) {
        func within(_ n: inout Int, _ range: ClosedRange<Int>) { if !range.contains(n) { n = min(max(n, range.lowerBound), range.upperBound) } }
        func within(_ n: inout Int?, _ range: ClosedRange<Int>) { if var v = n, !range.contains(v) { within(&v, range); n = v } }
        let work = 0...60_000, day = 0...1440
        for i in d.tasks.indices {
            within(&d.tasks[i].estimateMinutes, work)
            for j in d.tasks[i].subtasks.indices { within(&d.tasks[i].subtasks[j].estimateMinutes, work) }
        }
        let month: TimeInterval = 31 * 86400
        for i in d.blocks.indices where d.blocks[i].end.timeIntervalSince(d.blocks[i].start) > month {
            d.blocks[i].end = d.blocks[i].start.addingTimeInterval(86400)
        }
        // Charts and streaks go day by day from the first date, so one in the year 1 froze the goal page.
        let first = Date(timeIntervalSince1970: 0), quarter: TimeInterval = 84 * 86400, decade: TimeInterval = 3653 * 86400
        for i in d.seasons.indices where abs(d.seasons[i].end.timeIntervalSince(d.seasons[i].start)) > decade {
            if d.seasons[i].start < first { d.seasons[i].start = d.seasons[i].end.addingTimeInterval(-quarter) }
            else { d.seasons[i].end = d.seasons[i].start.addingTimeInterval(quarter) }
        }
        for i in (d.habits ?? []).indices {
            if d.habits![i].createdAt < first { d.habits![i].createdAt = first }
            if d.habits![i].completions.keys.contains(where: { $0 < first }) { d.habits![i].completions = d.habits![i].completions.filter { $0.key >= first } }
            if d.habits![i].skips.contains(where: { $0 < first }) { d.habits![i].skips = d.habits![i].skips.filter { $0 >= first } }
        }
        var p = d.settings.planner
        func hours(_ h: inout WorkHours) { within(&h.startMinute, day); within(&h.endMinute, 0...2880) }
        hours(&p.hours)
        for key in p.weekdayHours.map({ Array($0.keys) }) ?? [] { if var h = p.weekdayHours?[key] { hours(&h); p.weekdayHours?[key] = h } }
        within(&p.deepWorkStartMinute, day); within(&p.deepWorkEndMinute, 0...2880)
        within(&p.bufferMinutes, day); within(&p.minChunkMinutes, 1...1440); within(&p.freezeHorizonMinutes, 0...10_080)
        if p != d.settings.planner { d.settings.planner = p }
    }

    /// "<short version>-<build>-<binary date>" when running from an .app bundle, else nil (tests and tools never back up per build).
    /// Info.plist versions never change between refreshes, so the executable's modification time tells builds apart.
    nonisolated public static var currentAppBuild: String? {
        guard Bundle.main.bundleURL.pathExtension == "app", let info = Bundle.main.infoDictionary else { return nil }
        let binaryDate = Bundle.main.executableURL.flatMap {
            try? FileManager.default.attributesOfItem(atPath: $0.path)[.modificationDate] as? Date
        }
        return buildTag(short: info["CFBundleShortVersionString"] as? String, build: info["CFBundleVersion"] as? String,
                        binaryDate: binaryDate)
    }
    nonisolated static func buildTag(short: String?, build: String?, binaryDate: Date?) -> String {
        let base = "\(short ?? "0")-\(build ?? "0")"
        return binaryDate.map { "\(base)-\(Int($0.timeIntervalSince1970))" } ?? base
    }

    nonisolated public static var defaultURL: URL {
        let base = ProductMigration.directory
        Log.attempt("create store folder", Log.store) { try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true) }
        return base.appendingPathComponent("store.json")
    }

    nonisolated static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e }()
    nonisolated static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }()

    // MARK: Live views (tombstones filtered)
    public var settings: AppSettings { data.settings }
    public var currentSeason: Season? {
        let now = Date()
        let live = data.seasons.filter { !$0.isDeleted }
        return live.first { $0.start <= now && now <= $0.end } ?? live.max { $0.start < $1.start }
    }
    public var goals: [Goal] { cached(\.goals) { data.goals.filter { !$0.isDeleted && !$0.archived } } }
    public var tasks: [TaskItem] { cached(\.tasks) { data.tasks.filter { !$0.isDeleted } } }
    public var blocks: [Block] { cached(\.blocks) { data.blocks.filter { !$0.isDeleted } } }
    public var milestones: [Milestone] { cached(\.milestones) { data.milestones.filter { !$0.isDeleted } } }
    public var sessions: [FocusSession] { cached(\.sessions) { data.sessions.filter { !$0.isDeleted } } }
    public var reflections: [Reflection] { cached(\.reflections) { data.reflections.filter { !$0.isDeleted } } }
    public var habits: [Habit] { cached(\.habits) { (data.habits ?? []).filter { !$0.isDeleted && !$0.archived }.sorted { ($0.order, $0.createdAt) < ($1.order, $1.createdAt) } } }
    public func upsertHabit(_ habit: Habit) {
        mutate { d in
            var h = habit; h.updatedAt = Date()
            var list = d.habits ?? []
            if let i = list.firstIndex(where: { $0.id == h.id }) { list[i] = h } else { list.append(h) }
            d.habits = list
        }
    }
    public var notes: [Note] { cached(\.notes) { data.noteList.filter { !$0.isDeleted } } }
    public var feedback: [TaskFeedback] { cached(\.feedback) { data.feedbackList.filter { !$0.isDeleted } } }
    /// Folder for journal attachments, next to the store file.
    public var attachmentsURL: URL { fileURL.deletingLastPathComponent().appendingPathComponent("Attachments", isDirectory: true) }
    /// Looks up any goal (including deleted/archived, as before) in O(1).
    public func goal(_ id: UUID?) -> Goal? {
        guard let id else { return nil }
        return cached(\.goalById) { DataStore.index(data.goals) }[id]
    }
    /// Looks up any task (including deleted, as before) in O(1).
    public func task(_ id: UUID?) -> TaskItem? {
        guard let id else { return nil }
        return cached(\.taskById) { DataStore.index(data.tasks) }[id]
    }
    /// Display title for something linked to a task (focus session, feedback): the task's current name wins over a copied title.
    public func liveTitle(taskId: UUID?, fallback: String) -> String {
        guard let t = task(taskId), !t.isDeleted else { return fallback }
        return t.title
    }
    /// Looks up a live block in O(1).
    public func block(_ id: UUID?) -> Block? {
        guard let id else { return nil }
        return cached(\.blockById) { DataStore.index(blocks) }[id]
    }
    /// Live blocks overlapping `interval`, in start order. O(log n + k) via a start-sorted cache.
    public func blocks(in interval: DateInterval) -> [Block] {
        let sorted = blocksByStart
        let earliest = interval.start.addingTimeInterval(-cache.maxBlockDuration)
        var lo = 0, hi = sorted.count
        while lo < hi { let mid = (lo + hi) / 2; if sorted[mid].start < earliest { lo = mid + 1 } else { hi = mid } }
        var out: [Block] = []
        var i = lo
        while i < sorted.count, sorted[i].start < interval.end {
            if sorted[i].end > interval.start { out.append(sorted[i]) }
            i += 1
        }
        return out
    }
    private var blocksByStart: [Block] {
        if let b = cache.blocksByStart { return b }
        let sorted = blocks.sorted { $0.start < $1.start }
        cache.maxBlockDuration = sorted.reduce(0) { max($0, $1.end.timeIntervalSince($1.start)) }
        cache.blocksByStart = sorted
        return sorted
    }
    private func cached<V>(_ key: WritableKeyPath<DerivedCache, V?>, _ build: () -> V) -> V {
        if let v = cache[keyPath: key] { return v }
        let v = build()
        cache[keyPath: key] = v
        return v
    }
    /// First occurrence wins, matching the old `first(where:)` lookups.
    private static func index<T: Identifiable>(_ items: [T]) -> [T.ID: T] {
        var out: [T.ID: T] = [:]
        out.reserveCapacity(items.count)
        for item in items where out[item.id] == nil { out[item.id] = item }
        return out
    }

    /// Each user change as (before, after): undoable edits and their same-turn follow-ups. Background writes (sync,
    /// logs) and undo/redo are not sent. The app reads completions from this to play feedback in one place.
    public let userChanges = PassthroughSubject<(before: AppData, after: AppData), Never>()
    /// The old planner's sync state must not follow it into the new one.
    public let didErase = PassthroughSubject<Void, Never>()

    // MARK: Mutation
    /// Apply a mutation; snapshots for undo and schedules a debounced save.
    public func mutate(undoable: Bool = true, _ body: (inout AppData) -> Void) {
        mutate(undoable: undoable, confirmation: nil, body)
    }

    func mutate(undoable: Bool, confirmation: HoldConfirmation?, _ body: (inout AppData) -> Void) {
        let before = data
        var next = data
        body(&next)
        // Untouched arrays still share storage with `data`, so these comparisons are O(1) for edits elsewhere.
        if next.tasks.count > data.tasks.count { DataStore.keepOrder(ofNew: data.tasks, in: &next) }
        if next.tasks != data.tasks { DataStore.propagateTaskChanges(from: data.tasks, in: &next) }
        if next.goals != data.goals {
            let deleted = Set(next.goals.filter { $0.isDeleted }.map(\.id))
                .subtracting(data.goals.filter { $0.isDeleted }.map(\.id))
            DataStore.dropOpenBlocks(of: [], goals: deleted, in: &next, now: Date())
        }
        if next.blocks != data.blocks {
            var previous = AlignedLookup(data.blocks)
            let planner = next.settings.planner
            let calendar = AppCalendar.current
            let today = planner.anchorDay(containing: Date(), calendar: calendar)
            for i in next.blocks.indices {
                let block = next.blocks[i]
                guard let old = previous.find(block.id, at: i), block.start > old.start, !old.isDeleted, !block.isDeleted,
                      old.completedAt == nil, block.completedAt == nil, block.kind == .task,
                      old.taskId != nil, old.taskId == block.taskId else { continue }
                let previousDay = planner.anchorDay(containing: old.start, calendar: calendar)
                let newDay = planner.anchorDay(containing: block.start, calendar: calendar)
                guard previousDay <= today, newDay > previousDay else { continue }
                next.blocks[i].carryCount = (old.carryCount ?? 0) + 1
            }
        }
        data = next
        if undoable, !UndoStep.same(before, next) {
            undoStack.append(UndoStep(before: before, after: next, confirmation: confirmation))
            if undoStack.count > 50 { undoStack.removeFirst() }
            redoStack.removeAll()
            stepOpen = true
            DispatchQueue.main.async { [weak self] in self?.stepOpen = false }
        } else if !undoable, stepOpen, let last = undoStack.last {
            // Follow-up writes of the same user action (same run-loop turn, e.g. a block tick that then completes
            // its task and credits time) belong to that action's undo step.
            undoStack[undoStack.count - 1] = UndoStep(before: last.before, after: next, confirmation: last.confirmation)
        }
        if undoable || stepOpen, !UndoStep.same(before, next) { userChanges.send((before, next)) }
        scheduleSave()
    }
    /// Tasks added together (setup, Coach, a pasted list) are steps in order, but saved dates only keep whole seconds.
    /// Each gets a second of its own, counting back, so "oldest first" still means "first step first" after a restart.
    static func keepOrder(ofNew old: [TaskItem], in d: inout AppData) {
        let known = Set(old.map(\.id))
        var next: (second: Double, given: Double)?
        for i in d.tasks.indices.reversed() where !known.contains(d.tasks[i].id) {
            let second = d.tasks[i].createdAt.timeIntervalSinceReferenceDate.rounded(.down)
            // A later group may already have taken this second while counting back.
            if let n = next, second <= n.second, second >= n.given {
                d.tasks[i].createdAt = Date(timeIntervalSinceReferenceDate: n.given - 1)
                next = (second, n.given - 1)
            } else { next = (second, second) }
        }
    }

    /// One source of truth: whatever path edited a task (inspector, coach edit, Reminders pull, bulk edit),
    /// its linked blocks follow its title/goal/area, its done state, and its deletion.
    static func propagateTaskChanges(from beforeTasks: [TaskItem], in d: inout AppData) {
        let now = Date()
        var before = AlignedLookup(beforeTasks)
        var doneChanged: [TaskItem] = []
        var partsOnly = Set<UUID>()
        var edited: [TaskItem] = []
        var clearedAreas: [UUID: UUID] = [:]
        for i in d.tasks.indices {
            let old = before.find(d.tasks[i].id, at: i)
            if old != d.tasks[i] { TaskParts.reconcile(&d.tasks[i], before: old, now: now) }
            if d.tasks[i].isDone && old?.isDone != true && d.tasks[i].blockingRule?.period == .untilDone {
                d.tasks[i].blockingRule = nil
            }
            let t = d.tasks[i]
            if old == t { continue }
            if t.deletedAt != nil {
                guard old?.deletedAt == nil else { continue }
                dropOpenBlocks(of: [t.id], in: &d, now: now, deletion: t.deletedAt)
                continue
            }
            // Undo of a delete brings back the blocks that went with the task.
            if let gone = old?.deletedAt {
                for i in d.blocks.indices where d.blocks[i].taskId == t.id
                    && d.blocks[i].deletedAt == gone {
                    d.blocks[i].deletedAt = nil; d.blocks[i].updatedAt = now
                }
            }
            // Clear a copied area when the task returns to inheriting its goal's area.
            if let oldArea = old?.areaId, t.areaId == nil {
                clearedAreas[t.id] = oldArea
            }
            edited.append(t)
            if let old, old.title != t.title, d.notes != nil {
                for i in d.noteList.indices where d.noteList[i].taskId == t.id && d.noteList[i].deletedAt == nil
                    && d.noteList[i].eventId == nil {   // a note about an event keeps the event's title
                    d.noteList[i].subjectTitle = t.title; d.noteList[i].updatedAt = now
                }
            }
            if let old, old.isDone != t.isDone || old.subtasks != t.subtasks {
                doneChanged.append(t)
                if old.isDone == t.isDone { partsOnly.insert(t.id) }
            }
        }
        syncBlockFields(for: edited, in: &d, clearedAreas: clearedAreas)
        guard !doneChanged.isEmpty else { return }
        // Editing the parts of a task leaves its finished whole-task blocks ticked: only blocks for a part follow.
        let follow = d.blocks.filter { b in b.subtaskId != nil || !(b.taskId.map(partsOnly.contains) ?? false) }
        for b in TaskRules.syncedBlocks(for: doneChanged, blocks: follow, now: now) {
            if let i = d.blocks.firstIndex(where: { $0.id == b.id }) { d.blocks[i] = b }
        }
    }
    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    /// Reverses the last undoable step: only the records it changed go back; everything else stays as it is now.
    @discardableResult public func undo() -> String? {
        guard var step = undoStack.last else { return nil }
        do { try step.confirmation?.remove() } catch { return error.localizedDescription }
        undoStack.removeLast()
        stepOpen = false
        // Focus that has ended stays ended: its timer is gone, so an undone deletion must not leave it running.
        let ended = Dictionary(data.sessions.compactMap { s in s.end.map { (s.id, $0) } }, uniquingKeysWith: { a, _ in a })
        data = step.revert(data)
        for i in data.sessions.indices where data.sessions[i].end == nil { data.sessions[i].end = ended[data.sessions[i].id] }
        redoStack.append(step)
        scheduleSave()
        return nil
    }
    @discardableResult public func redo() -> String? {
        guard var step = redoStack.last else { return nil }
        do { try step.confirmation?.recreate() } catch { return error.localizedDescription }
        redoStack.removeLast()
        stepOpen = false
        data = step.reapply(data)
        undoStack.append(step)
        scheduleSave()
        return nil
    }

    public func updateSettings(_ body: (inout AppSettings) -> Void) {
        var next = data.settings
        body(&next)
        guard next != data.settings else { return }   // no-op writes must not re-publish (avoids SwiftUI update loops)
        mutate(undoable: false) { $0.settings = next }
    }

    public func upsert<T: Record>(_ item: T, in keyPath: WritableKeyPath<AppData, [T]>) {
        mutate { d in
            var item = item; item.updatedAt = Date()
            if let i = d[keyPath: keyPath].firstIndex(where: { $0.id == item.id }) { d[keyPath: keyPath][i] = item }
            else { d[keyPath: keyPath].append(item) }
        }
    }
    /// A deleted task takes its open blocks with it: upcoming ones, and missed ones nobody worked on, which nothing could
    /// move or finish any more. Done blocks and past ones with a minute or more of focus stay as history.
    package nonisolated static func dropOpenBlocks(of tasks: Set<UUID>, goals: Set<UUID> = [], in d: inout AppData, now: Date, deletion: Date? = nil) {
        guard !tasks.isEmpty || !goals.isEmpty else { return }
        let worked = Set(d.sessions.filter { !$0.isDeleted && ($0.end == nil || TimeCredit.workSeconds($0) >= 60) }.compactMap(\.blockId))
        for i in d.blocks.indices where d.blocks[i].deletedAt == nil && d.blocks[i].completedAt == nil
            && (d.blocks[i].end > now || !worked.contains(d.blocks[i].id)) {
            let block = d.blocks[i]
            // A surviving task still owns its time. Only standalone goal work loses its owner.
            guard block.taskId.map(tasks.contains) ?? (block.kind == .task && block.goalId.map(goals.contains) == true) else { continue }
            d.blocks[i].deletedAt = deletion ?? now; d.blocks[i].updatedAt = now
        }
    }
    /// Load-time repair: before 1.0.3 a block deleted and planned again at the same time left two under one id, so
    /// moving or deleting the new one could reach the old one. The deleted copy goes; a second live one gets its own id.
    static func repairDuplicateBlockIds(_ d: inout AppData) {
        var seen = Set<UUID>()
        guard d.blocks.contains(where: { !seen.insert($0.id).inserted }) else { return }
        let live = Set(d.blocks.filter { !$0.isDeleted }.map(\.id))
        seen = []
        d.blocks = d.blocks.compactMap { b in
            if b.isDeleted, live.contains(b.id) { return nil }
            guard !seen.insert(b.id).inserted else { return b }
            guard !b.isDeleted else { return nil }
            var own = b
            own.id = UUID()
            return own
        }
    }
    /// Load-time repair: two goals or habits under one id in a damaged file. The live one keeps it, so its work still
    /// points at it; a deleted copy goes and a second live one gets its own id.
    static func repairDuplicateIds<T: Record>(_ items: inout [T], id: WritableKeyPath<T, UUID>) {
        var seen = Set<UUID>()
        guard items.contains(where: { !seen.insert($0.id).inserted }) else { return }
        let live = Set(items.filter { $0.deletedAt == nil }.map(\.id))
        seen = []
        items = items.compactMap { item -> T? in
            if item.deletedAt != nil, live.contains(item.id) { return nil }
            guard !seen.insert(item.id).inserted else { return item }
            guard item.deletedAt == nil else { return nil }
            var own = item
            own[keyPath: id] = UUID()
            return own
        }
    }
    /// Load-time repair: tasks that share an id keep one (live, then completed, then first) under that id, so blocks
    /// still point at it; the others get fresh UUIDs. Returns how many tasks were re-identified.
    @discardableResult
    static func repairDuplicateTaskIds(_ d: inout AppData) -> Int {
        var groups: [UUID: [Int]] = [:]
        for (i, t) in d.tasks.enumerated() { groups[t.id, default: []].append(i) }
        var changed = 0
        for (_, idx) in groups where idx.count > 1 {
            func rank(_ i: Int) -> Int { (d.tasks[i].deletedAt == nil ? 0 : 2) + (d.tasks[i].completedAt != nil ? 0 : 1) }
            let keep = idx.min { (rank($0), $0) < (rank($1), $1) }!
            for i in idx where i != keep { d.tasks[i].id = UUID(); d.tasks[i].updatedAt = Date(); changed += 1 }
        }
        return changed
    }
    /// Calendar blocks show their task's name, goal and area: an edited task updates its blocks.
    /// One pass over the blocks for any number of tasks (launch repairs every task; a 20k-task store would
    /// otherwise scan every block once per task).
    static func syncBlockFields(for tasks: [TaskItem], in d: inout AppData, clearedAreas: [UUID: UUID] = [:]) {
        guard !tasks.isEmpty else { return }
        var byId: [UUID: TaskItem] = [:]
        byId.reserveCapacity(tasks.count)
        for t in tasks { byId[t.id] = t }   // a later duplicate wins, as when tasks were synced one by one
        let now = Date()
        for i in d.blocks.indices where d.blocks[i].deletedAt == nil {
            guard let taskId = d.blocks[i].taskId, let task = byId[taskId] else { continue }
            var b = d.blocks[i]
            if let part = task.subtasks.first(where: { $0.id == b.subtaskId }) {
                b.title = TaskParts.title(task, part: part)
            } else if b.subtaskId == nil {
                b.title = task.title
            }
            b.goalId = task.goalId
            if task.areaId != nil || clearedAreas[taskId] == b.areaId { b.areaId = task.areaId }
            if b != d.blocks[i] { b.updatedAt = now; d.blocks[i] = b }
        }
    }
    public func delete<T: Record>(_ id: UUID, in keyPath: WritableKeyPath<AppData, [T]>) {
        mutate { d in
            if let i = d[keyPath: keyPath].firstIndex(where: { $0.id == id }) {
                d[keyPath: keyPath][i].deletedAt = Date(); d[keyPath: keyPath][i].updatedAt = Date()
            }
        }
    }

    // MARK: Change sets
    /// Finds another time for a waiting change whose slot a newer plan took. Set by the app.
    public var retime: ((ChangeOp, ChangeSet) -> ChangeOp?)?

    /// `new` joined to `old`, a plan still waiting for review.
    public func combined(_ old: ChangeSet, with new: ChangeSet, whole: Bool = false) -> ChangeSet {
        var (all, clashes) = upToDate(old).adding(new, whole: whole)
        for op in clashes {
            guard let i = all.ops.firstIndex(where: { $0.id == op.id }), let better = retime?(op, all) else { continue }
            all.ops[i] = better
        }
        return all
    }

    /// Gives waiting bookings whose time has passed the next free time.
    public func refreshPending() {
        guard let old = pendingChangeSet else { return }
        let now = upToDate(old)
        if now != old { propose(now.isEmpty ? nil : now, replacing: true) }
    }

    /// A waiting plan with the next free time for each booking whose own time has passed, and for later steps those
    /// would now overtake; without a booking when there is no time for it.
    private func upToDate(_ old: ChangeSet) -> ChangeSet {
        var old = old
        let now = TimeFormat.nowOverride ?? Date()
        let steps = Dictionary(data.tasks.map { ($0.id, $0.dependsOn ?? []) }, uniquingKeysWith: { a, _ in a })
        let order = old.ops.filter { $0.kind != .remove && $0.after != nil && (old.source != .user || $0.suggested == true) }
            .sorted { $0.after!.start < $1.after!.start }
        guard order.contains(where: { $0.after!.start < now }) else { return old }
        var ends: [UUID: Date] = [:], dropped: Set<UUID> = []
        for op in order {
            guard var block = op.after, let i = old.ops.firstIndex(where: { $0.id == op.id }) else { continue }
            let before = block.taskId.flatMap { steps[$0] } ?? []
            let earliest = max(now, before.compactMap { ends[$0] }.max() ?? now)
            var kept: Block? = block
            if !dropped.isDisjoint(with: before) { kept = nil } else if block.start < earliest {
                var asked = op
                let length = block.end.timeIntervalSince(block.start)
                block.start = earliest
                block.end = earliest.addingTimeInterval(length)
                asked.after = block
                let better = op.linkedSplit == nil ? retime?(asked, old) : nil
                kept = better?.after.flatMap { $0.start >= earliest ? $0 : nil }
                if var better, kept != nil {
                    better.reason = "Its first time has passed."
                    proposalBasis[op.id] = nil
                    old.ops[i] = better
                }
            }
            if let kept {
                if let id = kept.taskId { ends[id] = max(ends[id] ?? kept.end, kept.end) }
            } else {
                if let id = block.taskId { dropped.insert(id) }
                old.ops.removeAll { $0.id == op.id || (op.linkedSplit != nil && $0.linkedSplit == op.linkedSplit) }
            }
        }
        return old
    }

    /// What held for each waiting block when it was proposed (not saved: waiting changes aren't either).
    public private(set) var proposalBasis: [UUID: ProposalBasis] = [:]

    private var onCard: Set<UUID> = []
    /// Remembers what held when a plan appeared as a card, before it goes up for review.
    public func offer(_ card: ChangeSet) {
        let after = card.applied(to: data.blocks.filter { !$0.isDeleted })
        for op in card.ops {
            guard let block = op.after, !onCard.contains(op.id) || proposalBasis[op.id] == nil else { continue }
            proposalBasis[op.id] = ProposalBasis(block, data: data, blocks: after)
            onCard.insert(op.id)
        }
    }

    /// Puts changes up for review. Changes already waiting stay: the new ones join them (`ChangeSet.adding`).
    /// `replacing` is for an edited copy of the waiting set itself; nil discards what is waiting.
    public func propose(_ cs: ChangeSet?, whole: Bool = false, replacing: Bool = false) {
        var cs = cs
        // A newly proposed op is judged from now; an edited copy of the waiting set keeps what it had.
        let incoming = replacing ? nil : cs
        if let new = cs, !replacing, let old = pendingChangeSet, old.id != new.id {
            cs = new.isEmpty ? upToDate(old) : combined(old, with: new, whole: whole)
        }
        // Q5: work a plan couldn't place joins the Not placed list, whichever screen asked for the plan.
        if let ids = cs?.notPlaced, !ids.isEmpty {
            let current = data.notPlaced ?? []
            let added = ids.filter { !current.contains($0) }
            if !added.isEmpty { mutate(undoable: false) { $0.notPlaced = current + added } }
        }
        pendingChangeSet = (cs?.isEmpty ?? true) ? nil : cs.map { BlockLength.enforce($0, tasks: data.tasks) }
        guard let waiting = pendingChangeSet else { return }
        let after = waiting.applied(to: data.blocks.filter { !$0.isDeleted })
        func blocks(_ set: ChangeSet) -> [(UUID, Block)] {
            set.ops.compactMap { op in op.after.map { (op.id, $0) } }
                + (set.edits ?? []).compactMap { e in e.block.map { (e.id, $0) } }
        }
        // A card in the chat was judged when it appeared, so a booking made by hand since then still counts.
        let fresh = Set(incoming.map { blocks($0).map(\.0) } ?? []).subtracting(onCard)
        onCard.subtract(incoming.map { blocks($0).map(\.0) } ?? [])
        for (id, block) in blocks(waiting) where fresh.contains(id) || proposalBasis[id] == nil {
            proposalBasis[id] = ProposalBasis(block, data: data, blocks: after)
        }
    }
    /// Applies a change set to blocks (single undo step). Returns blocks that need calendar mirroring.
    @discardableResult
    /// `finish` runs inside the same undo step, after the changes (the milestone and goal cascade).
    public func apply(_ cs: ChangeSet, only opIds: Set<UUID>? = nil, finish: ((inout AppData) -> Void)? = nil) -> [Block] {
        var touched: [Block] = []
        // Backstop: rule and coach ops never change a block's length (BlockLength).
        let cs = BlockLength.enforce(cs, tasks: data.tasks)
        mutate { d in
            for op in cs.ops where opIds == nil || opIds!.contains(op.id) {
                guard ChangeSetAcceptance.stillMatchesTask(op, source: cs.source, data: d) else { continue }
                var op = op
                if let old = proposalBasis[op.id]?.originalTitle, let block = op.after, block.title == old,
                   let task = d.tasks.first(where: { $0.id == block.taskId }), task.title != old {
                    op.after?.title = task.title
                }
                switch op.kind {
                case .add:
                    if var b = op.after {
                        b.updatedAt = Date()
                        // The planner names a block after its task and time, so a plan made again can name one already here.
                        if let i = d.blocks.firstIndex(where: { $0.id == b.id }) {
                            if d.blocks[i].isDeleted {
                                b.calendarEventId = d.blocks[i].calendarEventId
                                d.blocks[i] = b; touched.append(b)
                                continue
                            }
                            b.id = UUID()
                        }
                        d.blocks.append(b); touched.append(b)
                    }
                case .move, .edit:
                    if let after = op.after, let i = d.blocks.firstIndex(where: { $0.id == after.id }) {
                        var b = after; b.updatedAt = Date(); b.calendarEventId = d.blocks[i].calendarEventId
                        if op.kind == .move && d.blocks[i].start != after.start { b.moveCount = (d.blocks[i].moveCount ?? 0) + 1 }
                        d.blocks[i] = b; touched.append(b)
                    }
                case .remove:
                    if let before = op.before, let i = d.blocks.firstIndex(where: { $0.id == before.id }) {
                        d.blocks[i].deletedAt = Date(); d.blocks[i].updatedAt = Date(); touched.append(d.blocks[i])
                    }
                }
            }
            for edit in cs.edits ?? [] where opIds == nil || opIds!.contains(edit.id) {
                touched += edit.apply(to: &d)
            }
            finish?(&d)
            if let day = cs.restDay {
                d.settings.planner.restDays = (d.settings.planner.restDays ?? []).union([day])
                if cs.skipRestHabits == true, var list = d.habits {
                    for i in list.indices where !list[i].isDeleted && !list[i].archived && list[i].completions[day] == nil {
                        list[i].skips.insert(day)
                        list[i].updatedAt = Date()
                    }
                    d.habits = list
                }
            }
            // Accepted suggestion history: rule and coach change sets only (not the user's own drags).
            if cs.source != .user, let entry = AppliedSuggestion.make(from: cs, only: opIds, now: Date()) {
                AppliedSuggestion.append(entry, to: &d)
            }
        }
        if pendingChangeSet?.id == cs.id { pendingChangeSet = nil }
        return touched
    }

    // MARK: Persistence
    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveInBackground() }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }
    /// Debounced path: snapshot on main (copy-on-write, O(1)), encode and write on `ioQueue`.
    private func saveInBackground() {
        let snapshot = data, writer = writer
        guard canSave(snapshot) else { return }
        let count = immediateSaveCount
        ioQueue.async { [weak self] in
            let error = writer.write(snapshot)
            DispatchQueue.main.async {
                // A synchronous save can overtake this reply while it waits on main.
                guard let self, self.immediateSaveCount == count else { return }
                self.saved(error)
            }
        }
    }
    private func saved(_ error: Error?) {
        saveRetry?.cancel(); saveRetry = nil
        let problem = error.map(DataStore.saveProblem)
        if saveProblem != problem { saveProblem = problem }
        guard error != nil else { return }
        let retry = DispatchWorkItem { [weak self] in self?.saveInBackground() }
        saveRetry = retry
        DispatchQueue.main.asyncAfter(deadline: .now() + saveRetryDelay, execute: retry)
    }
    nonisolated static func saveProblem(_ error: Error) -> String {
        let e = error as NSError, under = e.userInfo[NSUnderlyingErrorKey] as? NSError
        if e.domain == NSCocoaErrorDomain && e.code == NSFileWriteFileExistsError {
            return "DoBear can’t save, because another copy of it changed your planner"
        }
        let full = (e.domain == NSCocoaErrorDomain && e.code == NSFileWriteOutOfSpaceError)
            || [e, under].contains { $0?.domain == NSPOSIXErrorDomain && [Int(ENOSPC), Int(EDQUOT)].contains($0?.code) }
        return full ? "Your Mac is out of space, so DoBear can’t save" : "DoBear can’t save your changes"
    }
    /// Synchronous save (erase, quit). Runs on the same serial queue so it lands after any queued background save.
    public func saveNow() {
        saveWorkItem?.cancel()
        let snapshot = data, writer = writer
        guard canSave(snapshot) else { return }
        immediateSaveCount &+= 1
        saved(ioQueue.sync { writer.write(snapshot) })
    }
    /// Save guards: safe mode blocks every write; an empty snapshot never replaces a store that had content.
    private func canSave(_ snapshot: AppData) -> Bool {
        if let mode = safeMode {
            Log.store.error("Save blocked (safe mode: \(mode.reason.rawValue, privacy: .public))")
            return false
        }
        if loadedHadContent && snapshot.looksEmpty {
            Log.store.fault("Save blocked: snapshot is empty but the loaded store had content")
            return false
        }
        return true
    }
    /// Blocks until queued background writes have finished (tests, app termination).
    public func flushPendingSaves() { saveWorkItem?.perform(); saveWorkItem = nil; ioQueue.sync {} }
    /// Export everything as JSON (Settings → Export).
    public func exportJSON() throws -> Data { try DataStore.encoder.encode(data) }
    /// Deletes all local data (Settings → Delete everything).
    /// The one path allowed to write an empty store. In safe mode it first keeps a copy of the file it replaces.
    public func eraseAll() {
        if safeMode != nil, FileManager.default.fileExists(atPath: fileURL.path) {
            guard StoreLoader.copyAside(fileURL, prefix: "store.erased") != nil else {
                Log.store.error("Erase refused: could not keep a copy of the blocked store")
                return
            }
        }
        data = AppData(); _ = data.followTimeZone(); undoStack.removeAll(); redoStack.removeAll()
        safeMode = nil; loadedHadContent = false
        didErase.send()
        saveNow()
    }
}

/// Finds a record's previous version: by position first (edits rarely reorder), falling back to an id index
/// built only on the first mismatch (where the first occurrence of an id wins).
struct AlignedLookup<T: Identifiable> where T.ID == UUID {
    private let items: [T]
    private var index: [UUID: T]?
    init(_ items: [T]) { self.items = items }
    mutating func find(_ id: UUID, at position: Int) -> T? {
        if position < items.count, items[position].id == id { return items[position] }
        if index == nil {
            var built: [UUID: T] = [:]
            built.reserveCapacity(items.count)
            for item in items where built[item.id] == nil { built[item.id] = item }
            index = built
        }
        return index?[id]
    }
}


/// One undoable user action, kept as the data before and after it. Reverting is per record (by id), so changes
/// made after the step to other records, or to the same collections by background work, survive.
struct UndoStep {
    let before: AppData
    let after: AppData
    var confirmation: HoldConfirmation? = nil

    static func same(_ a: AppData, _ b: AppData) -> Bool {
        a.settings == b.settings && a.seasons == b.seasons && a.goals == b.goals && a.milestones == b.milestones
            && a.tasks == b.tasks && a.blocks == b.blocks && a.sessions == b.sessions && a.reflections == b.reflections
            && a.habits == b.habits && a.notes == b.notes && a.feedback == b.feedback && a.taskLists == b.taskLists
            && a.goalHistory == b.goalHistory && a.appliedSuggestions == b.appliedSuggestions && a.goalLog == b.goalLog
            && a.protectedRules == b.protectedRules
    }

    func revert(_ current: AppData) -> AppData { Self.apply(current, from: after, to: before) }
    func reapply(_ current: AppData) -> AppData { Self.apply(current, from: before, to: after) }

    /// Moves every record that differs between `from` and `to` to its `to` state in `current`.
    /// The reward card, AI log and activity spans are never part of an undo step.
    private static func apply(_ current: AppData, from: AppData, to: AppData) -> AppData {
        var d = current
        if from.settings != to.settings {
            // A kept plan can change rest days and saved rules. Later Settings edits, including
            // privacy choices, are not undo steps and must survive both undo and redo.
            if current.settings == from.settings {
                d.settings = to.settings
                d.settings.doBearCalendarId = current.settings.doBearCalendarId   // never the person's edit
            } else {
                let old = from.settings.planner, new = to.settings.planner
                if old.restDays != new.restDays {
                    let removed = (old.restDays ?? []).subtracting(new.restDays ?? [])
                    let added = (new.restDays ?? []).subtracting(old.restDays ?? [])
                    let days = (d.settings.planner.restDays ?? []).subtracting(removed).union(added)
                    d.settings.planner.restDays = days.isEmpty && new.restDays == nil ? nil : days
                }
                if old.savedRules != new.savedRules && d.settings.planner.savedRules == old.savedRules {
                    d.settings.planner.savedRules = new.savedRules
                }
            }
        }
        d.seasons = merge(d.seasons, from.seasons, to.seasons)
        d.goals = merge(d.goals, from.goals, to.goals)
        d.milestones = merge(d.milestones, from.milestones, to.milestones)
        // A later sync can link the same record. Keep its identity if this edit did not change it.
        d.tasks = merge(d.tasks, from.tasks, to.tasks) { live, source, target in
            if source.reminderId == target.reminderId && source.reminderSyncBase == target.reminderSyncBase {
                // As with an in-flight fetch, keep later pulls on fields this step left alone.
                if live.reminderSyncBase != source.reminderSyncBase {
                    target = ReminderMerge.applying(live, to: target, since: source)
                }
                target.reminderId = live.reminderId
                target.reminderSyncBase = live.reminderSyncBase
            }
        }
        d.blocks = merge(d.blocks, from.blocks, to.blocks) { live, source, target in
            // The event already written stays the block's own, even when its link was saved within the undone step.
            target.calendarEventId = source.calendarEventId == target.calendarEventId ? live.calendarEventId : live.calendarEventId ?? target.calendarEventId
            // For a block in Apple Calendar a time put back is a new edit, or the event's old time would win when Calendar was out of reach.
            if target.calendarEventId != nil, live.start != target.start || live.end != target.end { target.updatedAt = Date() }
        }
        d.sessions = merge(d.sessions, from.sessions, to.sessions)
        d.reflections = merge(d.reflections, from.reflections, to.reflections)
        d.habits = mergeOptional(d.habits, from.habits, to.habits)
        d.notes = mergeOptional(d.notes, from.notes, to.notes) { live, source, target in
            guard source.appleNoteId == target.appleNoteId, live.appleNoteId != nil else { return }
            target.appleNoteId = live.appleNoteId
            target.appleNoteSyncedAt = live.appleNoteSyncedAt
            if source.text != target.text || source.deletedAt != target.deletedAt {
                target.updatedAt = Date()  // Undo is a new edit to the linked note.
            } else {
                target.text = live.text
                target.updatedAt = live.updatedAt
            }
        }
        d.feedback = mergeOptional(d.feedback, from.feedback, to.feedback)
        d.taskLists = mergeOptional(d.taskLists, from.taskLists, to.taskLists)
        d.goalHistory = mergeOptional(d.goalHistory, from.goalHistory, to.goalHistory)
        d.appliedSuggestions = mergeOptional(d.appliedSuggestions, from.appliedSuggestions, to.appliedSuggestions)
        d.goalLog = mergeOptional(d.goalLog, from.goalLog, to.goalLog)
        d.protectedRules = mergeOptional(d.protectedRules, from.protectedRules, to.protectedRules)
        return d
    }

    private static func mergeOptional<T: Record>(_ current: [T]?, _ from: [T]?, _ to: [T]?,
                                                 reconcile: ((T, T, inout T) -> Void)? = nil) -> [T]? {
        if from == to { return current }
        let merged = merge(current ?? [], from ?? [], to ?? [], reconcile: reconcile)
        return merged.isEmpty && (current == nil || to == nil) ? nil : merged
    }

    static func merge<T: Record>(_ current: [T], _ from: [T], _ to: [T],
                                 reconcile: ((T, T, inout T) -> Void)? = nil) -> [T] {
        if from == to { return current }   // shared storage makes this O(1) for untouched collections
        var fromById: [UUID: T] = [:], toById: [UUID: T] = [:]
        for r in from where fromById[r.id] == nil { fromById[r.id] = r }
        for r in to where toById[r.id] == nil { toById[r.id] = r }
        var changed = Set<UUID>()
        for (id, r) in fromById where toById[id] != r { changed.insert(id) }
        for id in toById.keys where fromById[id] == nil { changed.insert(id) }
        if changed.isEmpty { return current }
        var out: [T] = []
        out.reserveCapacity(current.count)
        var seen = Set<UUID>()
        for r in current {
            guard changed.contains(r.id) else { out.append(r); continue }
            if !seen.insert(r.id).inserted { continue }
            if var target = toById[r.id] {
                if let source = fromById[r.id] { reconcile?(r, source, &target) }
                out.append(target)
            }
        }
        // Records the step removed (or that were removed since) come back in their `to` order.
        for r in to where changed.contains(r.id) && !seen.contains(r.id) { out.append(r); seen.insert(r.id) }
        return out
    }
}

/// One per open planner. Only used during loading and on that store's serial save queue.
/// Coordinate the check and replacement across copies so a stale save takes the existing
/// save failure path. The user can still export the unsaved copy.
private final class StoreWriter: @unchecked Sendable {
    private struct Version: Equatable {
        let file: NSNumber?
        let modified: Date?
        init(_ url: URL) {
            let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
            file = attributes?[.systemFileNumber] as? NSNumber
            modified = attributes?[.modificationDate] as? Date
        }
    }

    private let url: URL
    private var expected: Version
    /// What the file held when this copy last read or wrote it.
    var saved: AppData?

    init(_ url: URL) {
        self.url = url
        expected = Version(url)
    }

    func write(_ snapshot: AppData) -> Error? {
        do {
            let bytes = try DataStore.encoder.encode(snapshot)
            // Lock the containing directory, since atomic replacement changes the file itself.
            // Never wait on another process during Quit. A busy lock uses the normal save retry.
            let folder = url.deletingLastPathComponent().path
            let lock = Darwin.open(folder, O_RDONLY | O_DIRECTORY | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
            // Some drives have no locks. Saving matters more than the lock, and the check below still runs.
            if lock < 0 && errno == EWOULDBLOCK { throw POSIXError(.EWOULDBLOCK) }
            defer { if lock >= 0 { Darwin.close(lock) } }
            let found = Version(url)
            // A missing file holds nothing newer, so it is written again.
            if found != expected && found.file != nil {
                // Nothing changed here since the last save: leave the newer file alone, with nothing to lose.
                if let saved, try DataStore.encoder.encode(saved) == bytes { return nil }
                throw CocoaError(.fileWriteFileExists)
            }
            try bytes.write(to: url, options: .atomic)
            expected = Version(url)
            saved = snapshot
            return nil
        } catch {
            Log.store.error("Save to \(self.url.path, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            return error
        }
    }
}
