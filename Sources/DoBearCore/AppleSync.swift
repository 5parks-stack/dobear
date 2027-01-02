import Foundation

// Pure, testable pieces of the Apple Calendar / Reminders / Notes integrations.
// The EventKit and AppleScript implementations live in DoBearIntegrations; the app wires them.

/// A confirmation is tied to the actual candidates, so an approval cannot authorize newly discovered deletes.
public struct SyncDeletionReview: Sendable {
    public private(set) var pending: Set<String> = []
    private var approved: Set<String> = []
    private var skipped: Set<String> = []

    public init() {}

    public mutating func resolve(allow: Bool) {
        if allow { approved = pending }
        else { skipped.formUnion(pending) }
        pending = []
    }

    public mutating func allowed(_ candidates: Set<String>, linkedCount: Int) -> Set<String> {
        skipped.formIntersection(candidates)
        let remaining = candidates.subtracting(skipped)
        defer { approved = [] }
        if !remaining.isEmpty, remaining != approved,
           (candidates.count > max(3, linkedCount / 10) || !remaining.isDisjoint(with: pending) || !approved.isEmpty) {
            pending = remaining
            Log.sync.notice("Holding \(remaining.count) sync deletions for confirmation")
            return []
        }
        pending = []
        return remaining
    }
}

enum ReminderField: String, Codable, Sendable {
    case title, notes, dueDate, completedAt
}

public struct ReminderSyncBase: Codable, Hashable, Sendable {
    struct Fields: Codable, Hashable, Sendable {
        let title: String
        let notes: String
        var dueDate: Date?
        let completedAt: Date?

        init(_ task: TaskItem) {
            title = task.title
            notes = task.notes
            dueDate = task.dueDate
            completedAt = task.completedAt
        }
    }

    var local: Fields
    var remote: Fields

    public init(local: TaskItem, remote: TaskItem) {
        self.local = Fields(local)
        self.remote = Fields(remote)
    }
}

public enum ReminderMerge {
    public struct Remote: Sendable {
        public let task: TaskItem
        public let owner: UUID?

        public init(task: TaskItem, owner: UUID? = nil) {
            self.task = task
            self.owner = owner
        }
    }

    public struct Plan: Sendable {
        public var tasks: [TaskItem]
        public var writes: [Int] = []
        public var deletes: Set<String> = []
        public var review: SyncDeletionReview
    }

    /// EventKit exposes an item modification date and a completion date, but no field-level
    /// edit dates or date for reopening. Use the item modification date where that's all we have.
    static func merge(_ local: TaskItem, with remote: TaskItem) -> TaskItem {
        var merged = local
        let base = local.reminderSyncBase
        var edits = local.reminderEditTimes

        func choose<T: Equatable>(_ field: ReminderField, _ lhs: T, _ rhs: T,
                                 _ path: KeyPath<ReminderSyncBase.Fields, T>,
                                 localTime: Date? = nil, remoteTime: Date? = nil) -> T {
            guard lhs != rhs else { return lhs }
            let localChanged = base.map { lhs != $0.local[keyPath: path] } ?? true
            let remoteChanged = base.map { rhs != $0.remote[keyPath: path] } ?? true
            let pull = remoteChanged && (!localChanged ||
                (remoteTime ?? remote.updatedAt) >= (localTime ?? edits[field] ?? local.updatedAt))
            if pull { edits[field] = nil }
            return pull ? rhs : lhs
        }

        merged.title = choose(.title, local.title, remote.title, \.title)
        merged.notes = choose(.notes, local.notes, remote.notes, \.notes)
        merged.dueDate = choose(.dueDate, local.dueDate, remote.dueDate, \.dueDate)
        merged.completedAt = choose(.completedAt, local.completedAt, remote.completedAt, \.completedAt,
                                    localTime: local.reminderEditTimes[.completedAt] ?? local.completedAt,
                                    remoteTime: remote.completedAt)
        if merged.isDone && merged.status == .waiting { merged.status = .done }
        if !merged.isDone && merged.status == .done { merged.status = .open }
        merged.reminderEditTimes = edits
        merged.reminderId = remote.reminderId
        merged.deletedAt = nil
        if ReminderSyncBase.Fields(merged) != ReminderSyncBase.Fields(local) || local.isDeleted {
            merged.updatedAt = max(local.updatedAt, remote.updatedAt)
        }
        return merged
    }

    /// Reminders rounds what it's given (whole seconds), so a difference left by the last write is not a change.
    static func needsWrite(_ task: TaskItem, over remote: TaskItem) -> Bool {
        let fields = ReminderSyncBase.Fields(task), incoming = ReminderSyncBase.Fields(remote)
        return fields != incoming && !(fields == task.reminderSyncBase?.local && incoming == task.reminderSyncBase?.remote)
    }

    /// Apply results from a fetch that began before the user finished editing the local record.
    public static func applying(_ synced: TaskItem, to current: TaskItem, since original: TaskItem) -> TaskItem {
        if current == original { return synced }
        guard !current.isPrivate, !synced.isDeleted,
              current.deletedAt == original.deletedAt, current.reminderId == original.reminderId,
              let base = synced.reminderSyncBase else { return current }

        var updated = current
        var edits = current.reminderEditTimes
        func apply<Value: Equatable>(_ field: ReminderField, _ path: WritableKeyPath<TaskItem, Value>) {
            guard current[keyPath: path] == original[keyPath: path],
                  edits[field] == original.reminderEditTimes[field] else { return }
            updated[keyPath: path] = synced[keyPath: path]
            edits[field] = synced.reminderEditTimes[field]
        }
        apply(.title, \.title)
        apply(.notes, \.notes)
        apply(.dueDate, \.dueDate)
        apply(.completedAt, \.completedAt)
        if updated.isDone && updated.status == .waiting { updated.status = .done }
        if !updated.isDone && updated.status == .done { updated.status = .open }
        updated.reminderId = synced.reminderId
        updated.reminderEditTimes = edits
        let originalParts = Dictionary(original.subtasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let syncedParts = Dictionary(synced.subtasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        updated.subtasks = current.subtasks.map { part in
            guard part == originalParts[part.id], let synced = syncedParts[part.id] else { return part }
            return synced
        }
        updated.reminderSyncBase = base
        updated.updatedAt = max(current.updatedAt, synced.updatedAt)
        return updated
    }

    /// Builds a pass before any external writes. Missing items known to be in another list are kept.
    public static func plan(local: [TaskItem], now: Date, review: SyncDeletionReview = .init(),
                            writable: Bool = true, existsOutsideList: (String) -> Bool = { _ in false },
                            fetch: () throws -> [Remote]) throws -> Plan {
        let remote: [Remote]
        do { remote = try fetch() }
        catch {
            Log.sync.error("Reminders fetch failed. Deletions suppressed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        if remote.isEmpty && local.contains(where: { !$0.isDeleted && $0.reminderId != nil }) {
            // A write here could mask an incomplete fetch on the next pass.
            Log.sync.warning("Reminders returned an empty list with linked tasks. Deletions suppressed.")
            return Plan(tasks: local, review: review)
        }

        let byID = Dictionary(remote.compactMap { item in item.task.reminderId.map { ($0, item.task) } },
                              uniquingKeysWith: { first, _ in first })
        // Copying a reminder also copies its URL. A live link on either side takes priority.
        let linked = Set(local.compactMap(\.reminderId))
        var byOwner: [UUID: String] = [:]
        for item in remote {
            guard let owner = item.owner, let id = item.task.reminderId, !linked.contains(id) else { continue }
            if byOwner[owner] == nil { byOwner[owner] = id }
        }
        for task in local where task.reminderId.flatMap({ byID[$0] }) != nil { byOwner[task.id] = nil }
        let linkedCount = Set(local.compactMap { task in
            let id = byOwner[task.id] ?? task.reminderId
            return task.isDeleted ? id.flatMap { byID[$0] == nil ? nil : $0 } : id
        }).count
        var plan = Plan(tasks: local, review: review)
        var consumed = Set<String>()
        var candidates = Set<String>()
        var tombstones: [String: Int] = [:]

        for i in local.indices {
            let task = local[i]
            let recovered = byOwner[task.id]
            // Consume both identifiers if EventKit changed the identifier of an owned reminder.
            if let recovered { consumed.insert(recovered) }
            if let old = task.reminderId { consumed.insert(old) }
            guard !task.isPrivate else { continue }
            guard let id = task.reminderId.flatMap({ byID[$0] == nil ? nil : $0 }) ?? recovered ?? task.reminderId else {
                if writable && !task.isDeleted { plan.writes.append(i) }
                continue
            }
            guard let match = byID[id] else {
                if !task.isDeleted, !existsOutsideList(id) {
                    let key = "local:\(task.id):\(id)"
                    candidates.insert(key)
                    tombstones[key] = i
                }
                continue
            }
            if let deleted = task.deletedAt, deleted >= match.updatedAt {
                if writable { candidates.insert("remote:\(id)") }
                continue
            }
            var merged = merge(task, with: match)
            if needsWrite(merged, over: match) {
                // A read-only pass hasn't saved the local fields. Keep the last successful baseline.
                if writable { plan.writes.append(i) }
            } else {
                merged.reminderSyncBase = ReminderSyncBase(local: merged, remote: match)
            }
            plan.tasks[i] = merged
        }
        for key in plan.review.allowed(candidates, linkedCount: linkedCount) {
            if let i = tombstones[key] {
                plan.tasks[i].deletedAt = now
                plan.tasks[i].updatedAt = now
            } else {
                plan.deletes.insert(String(key.dropFirst("remote:".count)))
            }
        }
        for item in remote {
            let task = item.task
            guard let id = task.reminderId, consumed.insert(id).inserted else { continue }
            var imported = task
            imported.reminderSyncBase = ReminderSyncBase(local: task, remote: task)
            plan.tasks.append(imported)
        }
        return plan
    }
}

// MARK: - Apple Notes

/// A note in the Notes.app "DoBear" folder. `text` is the body converted to Markdown-ish text (first line = title).
public struct AppleNote: Hashable, Sendable {
    public var id: String
    public var text: String
    public var modifiedAt: Date
    /// Locked with a password: Notes gives no text for it, so it is left alone until it is unlocked.
    public var locked: Bool
    public init(id: String, text: String, modifiedAt: Date, locked: Bool = false) {
        self.id = id; self.text = text; self.modifiedAt = modifiedAt; self.locked = locked
    }
}

/// Apple Notes via Apple events (Notes.app has no EventKit-style API). Every call blocks; call off the main thread.
public protocol AppleNotesService: AnyObject, Sendable {
    /// Automation permission for Notes. `ask` shows the system prompt if it was never answered.
    func automationAccess(ask: Bool) -> AccessState
    /// Every note in the "DoBear" folder (created if missing).
    func fetchNotes() throws -> [AppleNote]
    func createNote(text: String) throws -> AppleNote
    func updateNote(id: String, text: String) throws -> AppleNote
    func deleteNote(id: String) throws
}

public extension RemindersService {
    func sync(tasks: [TaskItem], listId: String?, review: SyncDeletionReview) async throws
        -> (tasks: [TaskItem], review: SyncDeletionReview)
    {
        (try await sync(tasks: tasks, listId: listId), review)
    }

    func onChange(_ handler: @escaping @Sendable () -> Void) {}
}

public extension CalendarService {
    func mirrorTimes(eventIds: [String]) -> [String: MirrorTime] { [:] }
}

/// Where a block's event now is in Calendar, and when it was last changed there.
public struct MirrorTime: Sendable {
    public let span: DateInterval
    public let modified: Date?
    public init(_ span: DateInterval, modified: Date? = nil) { self.span = span; self.modified = modified }
}

public enum NotesMerge {
    public struct Plan: Equatable {
        /// Local notes after the merge (full list, tombstones kept).
        public var notes: [Note]
        /// Local notes to create in Apple Notes.
        public var creates: [UUID] = []
        /// Local notes whose text replaces the linked Apple note.
        public var updates: [UUID] = []
        /// Apple note ids to delete.
        public var deletes: [String] = []
    }

    /// Text normalised for comparison: Notes round-trips trailing spaces and blank lines loosely.
    public static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            // Notes styles the title line as a heading; the title is the same with or without it.
            .replacingOccurrences(of: #"^#+\s*"#, with: "", options: .regularExpression)
    }

    /// Two-way merge. Each side changed if its modification date is after the note's last sync (`appleNoteSyncedAt`);
    /// when both changed, the later modification wins. Deletes are tombstones on both sides.
    public static func plan(local: [Note], remote: [AppleNote], now: Date) -> Plan {
        let tolerance: TimeInterval = 1
        var notes = local
        var plan = Plan(notes: [])
        let remoteById = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var linked = Set(local.compactMap(\.appleNoteId))
        // Notes made there whose link never came back: Notes answered too late, or DoBear was quit during the sync.
        var unclaimed = Dictionary(grouping: local.contains { $0.appleNoteId == nil && !$0.isDeleted }
            ? remote.filter { !linked.contains($0.id) && !$0.locked } : [], by: { normalized($0.text) })
        for i in notes.indices {
            let note = notes[i]
            guard let appleId = note.appleNoteId else {
                let words = normalized(note.text)
                if !note.isDeleted, !words.isEmpty,
                   let apple = unclaimed[words]?.popLast() ?? unclaimed[normalized(NotesText.markdown(fromHTML: NotesText.html(fromMarkdown: note.text)))]?.popLast() {
                    linked.insert(apple.id)
                    notes[i].appleNoteId = apple.id
                    notes[i].appleNoteSyncedAt = max(note.updatedAt, apple.modifiedAt)
                    continue
                }
                if !note.isDeleted, !normalized(note.text).isEmpty { plan.creates.append(note.id) }
                continue
            }
            let base = note.appleNoteSyncedAt ?? .distantPast
            let localChanged = note.updatedAt > base
            guard let apple = remoteById[appleId] else {
                // Deleted in Apple Notes.
                if note.isDeleted { continue }
                if localChanged {
                    // Edited here after the last sync: the edit wins, so recreate it.
                    notes[i].appleNoteId = nil
                    notes[i].appleNoteSyncedAt = nil
                    plan.creates.append(note.id)
                } else {
                    notes[i].deletedAt = now
                    notes[i].updatedAt = now
                    notes[i].appleNoteSyncedAt = now
                }
                continue
            }
            if apple.locked { continue }
            let remoteChanged = apple.modifiedAt > base.addingTimeInterval(tolerance)
            let same = normalized(apple.text) == normalized(note.text)
            if note.isDeleted {
                let deleted = note.deletedAt ?? note.updatedAt
                if remoteChanged && apple.modifiedAt > deleted && !same {
                    // Edited in Notes after the delete here: bring it back.
                    notes[i].deletedAt = nil
                    notes[i].text = apple.text
                    notes[i].updatedAt = apple.modifiedAt
                    notes[i].appleNoteSyncedAt = apple.modifiedAt
                } else {
                    plan.deletes.append(appleId)
                }
                continue
            }
            if same {
                if localChanged || remoteChanged { notes[i].appleNoteSyncedAt = max(note.updatedAt, apple.modifiedAt) }
                continue
            }
            // Words here are never replaced by nothing.
            if normalized(apple.text).isEmpty && !localChanged { continue }
            let pull: Bool
            switch (localChanged, remoteChanged) {
            case (true, true) where normalized(apple.text).isEmpty: pull = false
            // Same time means the words here came from Notes, so a difference is only in how they were read.
            case (false, false): pull = apple.modifiedAt >= note.updatedAt
            case (true, false): pull = false
            case (false, true): pull = true
            case (true, true): pull = apple.modifiedAt > note.updatedAt
            }
            if pull {
                notes[i].text = apple.text
                notes[i].updatedAt = apple.modifiedAt
                notes[i].appleNoteSyncedAt = apple.modifiedAt
            } else {
                plan.updates.append(note.id)
            }
        }
        // New in Apple Notes. One it lists twice is still one note.
        for apple in remote where !linked.contains(apple.id) && !apple.locked && !normalized(apple.text).isEmpty {
            linked.insert(apple.id)
            var note = Note(text: apple.text, now: apple.modifiedAt)
            note.appleNoteId = apple.id
            note.appleNoteSyncedAt = apple.modifiedAt
            notes.append(note)
        }
        plan.notes = notes
        return plan
    }
}

/// Notes.app stores HTML bodies. These convert to and from DoBear's Markdown subset.
public enum NotesText {
    public static func markdown(fromHTML html: String) -> String {
        var s = html
        let rules: [(String, String)] = [
            // Notes ends every block with a line break of its own, on top of the one the tag stands for.
            (#"(?i)(</(?:div|p|h\d|li|ul|ol|tr|table)>|<(?:ul|ol)[^>]*>)\s*\n\s*"#, "$1"),
            // It hands headings back as bold text in a set size.
            (#"(?i)<b>(?:<font[^>]*>)?<span style="font-size: 24px">(.*?)</span>(?:</font>)?</b>"#, "<h1>$1</h1>"),
            (#"(?i)<b>(?:<font[^>]*>)?<span style="font-size: 18px">(.*?)</span>(?:</font>)?</b>"#, "<h2>$1</h2>"),
            (#"(?i)(</h\d>)(?:<br\s*/?>)?</div>"#, "$1"),
            (#"(?i)<br\s*/?>\s*</div>"#, "</div>"),
            (#"(?i)<br\s*/?>"#, "\n"),
            (#"(?i)<h1[^>]*>"#, "# "), (#"(?i)<h2[^>]*>"#, "## "), (#"(?i)<h3[^>]*>"#, "### "),
            (#"(?i)<li[^>]*>"#, "- "),
            (#"(?i)<(b|strong)(\s[^>]*)?>|</(b|strong)>"#, "**"),
            (#"(?i)<(i|em)(\s[^>]*)?>|</(i|em)>"#, "*"),
            (#"(?i)</(div|p|h\d|li|tr)>"#, "\n"),
            (#"<[^>]+>"#, ""),
        ]
        for (pattern, replacement) in rules {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return plain(s).replacingOccurrences(of: "**\n**", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Decodes each entity once. Newer versions of Notes leave out the semicolon ("&ampc" for "&c"), and then any semicolon is the person's own.
    private static func plain(_ s: String) -> String {
        let entity = "&(nbsp|lt|gt|quot|apos|#39|amp)"
        let bare = s.range(of: entity + "(?!;)", options: .regularExpression) != nil
        guard let regex = try? NSRegularExpression(pattern: bare ? entity : entity + ";") else { return s }
        let chars = ["nbsp": " ", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "#39": "'", "amp": "&"]
        let text = s as NSString
        var out = "", end = 0
        for match in regex.matches(in: s, range: NSRange(location: 0, length: text.length)) {
            out += text.substring(with: NSRange(location: end, length: match.range.location - end))
            out += chars[text.substring(with: match.range(at: 1))] ?? ""
            end = NSMaxRange(match.range)
        }
        return out + text.substring(from: end)
    }

    public static func html(fromMarkdown text: String) -> String {
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        func inline(_ s: String) -> String {
            escape(s).replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<b>$1</b>", options: .regularExpression)
        }
        return text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().map { index, raw in
            let line = String(raw)
            if line.trimmingCharacters(in: .whitespaces).isEmpty { return "<div><br></div>" }
            if line.hasPrefix("### ") { return "<div><h3>\(inline(String(line.dropFirst(4))))</h3></div>" }
            if line.hasPrefix("## ") { return "<div><h2>\(inline(String(line.dropFirst(3))))</h2></div>" }
            if line.hasPrefix("# ") { return "<div><h1>\(inline(String(line.dropFirst(2))))</h1></div>" }
            return "<div>\(inline(line))</div>"
        }.joined()
    }
}

/// One Notes sync against the service. Item errors don't stop the run; the first is reported.
extension NotesMerge {
  public static func run(service: AppleNotesService, local: [Note], now: Date) throws -> ([Note], String?) {
    let result = try run(service: service, local: local, now: now, review: .init())
    return (result.notes, result.error)
  }

  public static func run(service: AppleNotesService, local: [Note], now: Date, review: SyncDeletionReview) throws
      -> (notes: [Note], error: String?, review: SyncDeletionReview)
  {
    let remote: [AppleNote]
    do { remote = try service.fetchNotes() }
    catch {
      Log.sync.error("Notes fetch failed: \(error.localizedDescription, privacy: .public)")
      throw error
    }
    let remoteIDs = Set(remote.map(\.id))
    let linkedCount = Set(local.compactMap { note in
        note.appleNoteId.flatMap { note.isDeleted && !remoteIDs.contains($0) ? nil : $0 }
    }).count
    let emptyWithLinks = remote.isEmpty && local.contains { !$0.isDeleted && $0.appleNoteId != nil }
    if emptyWithLinks {
      // A write here could make the next fetch look healthy while old links are still missing.
      Log.sync.warning("Notes returned an empty folder with linked notes. Deletions suppressed.")
      return (local, nil, review)
    }
    var plan = NotesMerge.plan(local: local, remote: remote, now: now)
    let localDeletes = local.indices.filter { !local[$0].isDeleted && plan.notes[$0].isDeleted }
    let localKeys = localDeletes.map { "local:\(local[$0].id)" }
    let remoteKeys = plan.deletes.map { "remote:\($0)" }
    var review = review
    let allowed = review.allowed(Set(localKeys + remoteKeys), linkedCount: linkedCount)
    for (index, key) in zip(localDeletes, localKeys) where !allowed.contains(key) { plan.notes[index] = local[index] }
    plan.deletes.removeAll { !allowed.contains("remote:\($0)") }
    var notes = plan.notes
    var firstError: String?
    func record(_ error: Error) {
      Log.sync.error("Notes sync write failed: \(error.localizedDescription, privacy: .public)")
      firstError = firstError ?? error.localizedDescription
    }
    func index(_ id: UUID) -> Int? { notes.firstIndex { $0.id == id } }
    for id in plan.creates {
      guard let i = index(id) else { continue }
      do {
        let apple = try service.createNote(text: notes[i].text)
        notes[i].appleNoteId = apple.id
        notes[i].appleNoteSyncedAt = max(notes[i].updatedAt, apple.modifiedAt)
      } catch { record(error) }
    }
    for id in plan.updates {
      guard let i = index(id), let appleId = notes[i].appleNoteId else { continue }
      do {
        let apple = try service.updateNote(id: appleId, text: notes[i].text)
        notes[i].appleNoteSyncedAt = max(notes[i].updatedAt, apple.modifiedAt)
      } catch { record(error) }
    }
    for appleId in plan.deletes {
      do { try service.deleteNote(id: appleId) } catch { record(error) }
    }
    return (notes, firstError, review)
  }
}

// MARK: - Calendar mirror

public enum BlockMirror {
    /// Blocks that need writing (new or changed, ignoring the stored event id) and event ids to delete.
    public static func changes(from old: [Block], to new: [Block]) -> (upserts: [Block], deletes: [String]) {
        func key(_ b: Block) -> Block { var b = b; b.calendarEventId = nil; b.updatedAt = .distantPast; return b }
        let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let current = Set(new.map(\.id))
        var upserts: [Block] = [], deletes: [String] = []
        for b in new {
            let previous = before[b.id]
            if b.isDeleted {
                if let id = b.calendarEventId ?? previous?.calendarEventId { deletes.append(id) }
            } else if previous.map({ key($0) != key(b) || $0.isDeleted }) ?? true {
                upserts.append(b)
            }
        }
        for b in old where !current.contains(b.id) && !b.isDeleted { if let id = b.calendarEventId { deletes.append(id) } }
        return (upserts, deletes)
    }

    /// Writes `changes` through `service`. Returns new event ids by block, the blocks not written and any error messages.
    public static func apply(_ diff: (upserts: [Block], deletes: [String]), service: CalendarService, calendarId: String,
                             linkedCount: Int = 0, review: SyncDeletionReview = .init())
        -> (eventIds: [UUID: String], unwritten: Set<UUID>, deleted: Set<String>, errors: [String], review: SyncDeletionReview)
    {
        var review = review
        let allowed = review.allowed(Set(diff.deletes), linkedCount: linkedCount)
        var ids: [UUID: String] = [:], errors: [String] = []
        var deleted = Set<String>(), unwritten = Set<UUID>()
        func record(_ error: Error) {
            Log.sync.error("Calendar mirror write failed: \(error.localizedDescription, privacy: .public)")
            errors.append(error.localizedDescription)
        }
        for id in allowed.sorted() {
            do {
                try service.deleteMirror(eventId: id)
                deleted.insert(id)
            } catch { record(error) }
        }
        for b in diff.upserts {
            do {
                let id = try service.upsertMirror(of: b, calendarId: calendarId)
                if id != b.calendarEventId { ids[b.id] = id }
            } catch {
                unwritten.insert(b.id)
                record(error)
            }
        }
        return (ids, unwritten, deleted, errors, review)
    }

    private static func differs(_ b: Block, _ t: DateInterval) -> Bool {
        abs(t.start.timeIntervalSince(b.start)) >= 1 || abs(t.end.timeIntervalSince(b.end)) >= 1
    }

    /// Blocks changed after their event last was, so the event's time is the old one.
    public static func ahead(_ blocks: [Block], times: [String: MirrorTime]) -> Set<UUID> {
        Set(blocks.filter { b in
            guard !b.isDeleted, let t = b.calendarEventId.flatMap({ times[$0] }), let modified = t.modified else { return false }
            return differs(b, t.span) && b.updatedAt > modified
        }.map(\.id))
    }

    /// Blocks whose mirror event was moved or resized in Calendar.app, with the new times.
    public static func pulled(_ blocks: [Block], times: [String: MirrorTime], now: Date) -> [Block] {
        blocks.compactMap { b in
            guard !b.isDeleted, let id = b.calendarEventId, let t = times[id]?.span, t.duration > 0, differs(b, t) else { return nil }
            var moved = b
            moved.start = t.start
            moved.end = t.end
            moved.updatedAt = now
            return moved
        }
    }
}

// MARK: - Demo data

public enum DemoCleanup {
    public struct Result {
        public var data: AppData
        public var removed: Int
        public var restored: Int
    }

    public static var backupURL: URL {
        DataStore.defaultURL.deletingLastPathComponent().appendingPathComponent("store.backup-before-demo.json")
    }

    public static func loadBackup(_ url: URL = backupURL) -> AppData? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? DataStore.decoder.decode(AppData.self, from: data)
    }

    /// Demo items are every live record that isn't in the pre-demo backup. They are tombstoned (so the
    /// Reminders and Calendar mirrors are removed on the next sync), and backup records that went missing are restored.
    /// Tasks linked to a reminder the backup also had are kept: that reminder is the owner's own.
    public static func clear(current: AppData, backup: AppData, now: Date) -> Result {
        var data = current
        var removed = 0, restored = 0
        func run<T: Record>(_ path: WritableKeyPath<AppData, [T]>, keep: (T) -> Bool = { _ in false }) {
            let backupIds = Set(backup[keyPath: path].map(\.id))
            for i in data[keyPath: path].indices {
                let item = data[keyPath: path][i]
                guard !item.isDeleted, !backupIds.contains(item.id), !keep(item) else { continue }
                data[keyPath: path][i].deletedAt = now
                data[keyPath: path][i].updatedAt = now
                removed += 1
            }
        }
        let backupReminders = Set(backup.tasks.compactMap(\.reminderId))
        run(\.seasons); run(\.goals); run(\.milestones); run(\.blocks); run(\.sessions); run(\.reflections)
        run(\.tasks) { $0.reminderId.map(backupReminders.contains) ?? false }
        run(\.noteList); run(\.feedbackList)
        if data.habits != nil { run(\.habitList) }
        if data.taskLists != nil { run(\.taskListList) }
        let deadSessions = Set(data.sessions.filter(\.isDeleted).map(\.id))
        for id in deadSessions { data.activity[id] = nil }
        // Restore backup records the demo seed replaced.
        func restore<T: Record>(_ path: WritableKeyPath<AppData, [T]>, skip: (T) -> Bool = { _ in false }) {
            let ids = Set(data[keyPath: path].map(\.id))
            for item in backup[keyPath: path] where !ids.contains(item.id) && !item.isDeleted && !skip(item) {
                data[keyPath: path].append(item)
                restored += 1
            }
        }
        let liveReminders = Set(data.tasks.filter { !$0.isDeleted }.compactMap(\.reminderId))
        restore(\.seasons); restore(\.goals); restore(\.milestones); restore(\.blocks); restore(\.sessions); restore(\.reflections)
        restore(\.tasks) { $0.reminderId.map(liveReminders.contains) ?? false }
        restore(\.noteList)
        return Result(data: data, removed: removed, restored: restored)
    }
}

extension AppData {
    var habitList: [Habit] { get { habits ?? [] } set { habits = newValue } }
    var taskListList: [TaskList] { get { taskLists ?? [] } set { taskLists = newValue } }
}
