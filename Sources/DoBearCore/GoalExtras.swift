import Foundation

// Goal icons, goal history and applied-suggestion history (additive; older stores decode).

// MARK: - Goal icons

/// Curated SF Symbols for goals, and a default symbol from the title when the user hasn't picked one.
public enum GoalSymbols {
    /// The picker grid: study, work, health, money, creative, life.
    public static let curated: [String] = [
        // Study
        "book.closed", "books.vertical", "graduationcap", "function", "globe", "flask", "pencil",
        // Work
        "briefcase", "laptopcomputer", "chevron.left.forwardslash.chevron.right", "envelope", "doc.text",
        "calendar", "person.2", "megaphone",
        // Health
        "dumbbell", "figure.run", "figure.walk", "bicycle", "figure.pool.swim", "figure.yoga", "heart",
        "bed.double", "fork.knife", "leaf",
        // Money
        "dollarsign.circle", "chart.line.uptrend.xyaxis", "chart.pie", "banknote", "creditcard", "building.columns",
        // Creative
        "paintbrush", "music.note", "guitars", "camera", "video", "mic",
        // Life
        "house", "airplane", "mountain.2", "flag", "star", "target",
    ]
    public static let fallback = "target"

    /// Keyword rules, first match wins. A keyword of 4+ letters matches a word prefix ("studying" → "study").
    static let rules: [(keywords: [String], symbol: String)] = [
        (["math", "maths", "calculus", "algebra", "statistics", "stats", "physics"], "function"),
        (["spanish", "french", "german", "japanese", "chinese", "italian", "language", "languages", "travel", "world", "global"], "globe"),
        (["invest", "investing", "stocks", "portfolio", "grow", "growth", "revenue", "sales"], "chart.line.uptrend.xyaxis"),
        (["money", "save", "saving", "savings", "budget", "finance", "debt", "income", "salary"], "dollarsign.circle"),
        (["marathon", "run", "running", "5k", "10k", "jog"], "figure.run"),
        (["gym", "lift", "lifting", "strength", "fitness", "workout", "muscle", "train", "training"], "dumbbell"),
        (["bike", "cycling", "cycle", "ride"], "bicycle"),
        (["swim", "swimming"], "figure.pool.swim"),
        (["yoga", "stretch", "mobility"], "figure.yoga"),
        (["sleep", "rest"], "bed.double"),
        (["cook", "cooking", "diet", "nutrition", "meal", "meals", "eat", "eating"], "fork.knife"),
        (["health", "healthy", "weight", "heart"], "heart"),
        (["meditate", "meditation", "mindful", "mindfulness", "psychology", "brain", "focus", "think", "memory"], "book.closed"),
        (["write", "writing", "novel", "blog", "essay", "thesis", "journal", "dissertation"], "pencil"),
        (["read", "reading", "books"], "books.vertical"),
        (["exam", "exams", "study", "course", "class", "learn", "learning", "school", "university", "uni", "revise", "revision", "test", "gcse", "sat"], "book.closed"),
        (["degree", "graduate", "graduation", "college", "phd"], "graduationcap"),
        (["research", "science", "chemistry", "biology", "lab"], "flask"),
        (["code", "coding", "program", "programming", "software", "app", "website", "swift", "python"], "chevron.left.forwardslash.chevron.right"),
        (["email", "inbox", "outreach", "newsletter"], "envelope"),
        (["work", "job", "career", "business", "startup", "client", "clients", "promotion", "launch", "ship"], "briefcase"),
        (["network", "networking", "friends", "family", "social", "relationship", "people"], "person.2"),
        (["paint", "painting", "draw", "drawing", "art", "design", "sketch", "illustration"], "paintbrush"),
        (["guitar"], "guitars"),
        (["music", "piano", "song", "songs", "sing", "singing", "compose"], "music.note"),
        (["photo", "photos", "photography"], "camera"),
        (["video", "videos", "youtube", "film", "films"], "video"),
        (["podcast", "speak", "speaking", "talk"], "mic"),
        (["home", "house", "clean", "declutter", "move"], "house"),
        (["hike", "hiking", "climb", "climbing", "outdoors"], "mountain.2"),
        (["trip", "flight", "abroad"], "airplane"),
    ]

    /// The symbol to show for a goal: the picked one, else one from the title, else "target".
    public static func symbol(for goal: Goal) -> String {
        if let s = goal.symbol?.trimmingCharacters(in: .whitespaces), !s.isEmpty { return s }
        let fromTitle = symbol(forTitle: goal.title)
        return fromTitle == fallback ? goal.goalKind.symbol : fromTitle
    }

    /// A sensible default from the title's keywords, else "target".
    public static func symbol(forTitle title: String) -> String {
        let words = title.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard !words.isEmpty else { return fallback }
        for rule in rules {
            for word in words {
                if rule.keywords.contains(where: { k in word == k || (k.count >= 4 && word.hasPrefix(k)) }) { return rule.symbol }
            }
        }
        return fallback
    }
}

// MARK: - Goal history

/// A goal's state in its history: a trajectory status, done, or a milestone completion.
public enum GoalHistoryStatus: String, Codable, Sendable, CaseIterable {
    case notStarted, ahead, onPace = "onTrack", behind, atRisk, done, milestone // legacy-name
    public var label: String {
        switch self {
        case .notStarted: "Not started"
        case .ahead: "Ahead"
        case .onPace: "On track"
        case .behind: "Behind"
        case .atRisk: "At risk"
        case .done: "Done"
        case .milestone: "Milestone"
        }
    }
    /// Higher is better; nil for states that aren't on the scale.
    var rank: Int? {
        switch self {
        case .atRisk: 0
        case .behind: 1
        case .onPace: 2
        case .ahead: 3
        case .done: 4
        case .notStarted, .milestone: nil
        }
    }
    public init(_ status: GoalStatus, isDone: Bool) {
        if isDone { self = .done; return }
        switch status {
        case .ahead: self = .ahead
        case .onPace: self = .onPace
        case .behind: self = .behind
        case .offTrack: self = .atRisk
        case .notStarted: self = .notStarted
        }
    }
}

/// One line in a goal's history: "12 Nov · At risk · Slipped to At risk: 2 of 6 milestones done, 4 days left".
public struct GoalStatusEntry: Record {
    public var id: UUID
    public var goalId: UUID
    public var date: Date
    public var status: GoalHistoryStatus
    public var note: String
    /// Set for milestone completions.
    public var milestoneId: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), goalId: UUID, date: Date, status: GoalHistoryStatus, note: String,
                milestoneId: UUID? = nil, now: Date = Date()) {
        self.id = id; self.goalId = goalId; self.date = date; self.status = status; self.note = note
        self.milestoneId = milestoneId; self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }
}

/// Records goal status changes (deduped: only when the status differs from the goal's last recorded status)
/// and milestone completions (once per milestone).
public enum GoalHistory {
    /// What a goal looks like right now. `detail` is the one-line progress, e.g. "2 of 6 milestones done, 4 days left".
    public struct Observation: Sendable, Equatable {
        public var goalId: UUID
        public var status: GoalHistoryStatus
        public var detail: String
        public init(goalId: UUID, status: GoalHistoryStatus, detail: String) {
            self.goalId = goalId; self.status = status; self.detail = detail
        }
    }

    /// The goal's last recorded status (milestone entries ignored).
    public static func lastStatus(goal: UUID, in history: [GoalStatusEntry]) -> GoalStatusEntry? {
        history.filter { !$0.isDeleted && $0.goalId == goal && $0.status != .milestone }
            .max { ($0.date, $0.createdAt) < ($1.date, $1.createdAt) }
    }

    /// New status entries for observations whose status differs from the goal's last recorded one.
    public static func statusEntries(_ observations: [Observation], existing: [GoalStatusEntry], now: Date) -> [GoalStatusEntry] {
        var out: [GoalStatusEntry] = []
        for o in observations {
            let previous = lastStatus(goal: o.goalId, in: existing + out)?.status
            guard previous != o.status else { continue }
            out.append(GoalStatusEntry(goalId: o.goalId, date: now, status: o.status,
                                       note: note(from: previous, to: o.status, detail: o.detail), now: now))
        }
        return out
    }

    /// "Slipped to At risk: …", "Up to On track: …", "Goal done", or "On track: …" for the first entry.
    public static func note(from previous: GoalHistoryStatus?, to status: GoalHistoryStatus, detail: String) -> String {
        if status == .done { return "Goal done" }
        let tail = detail.isEmpty ? "" : ": " + detail
        guard let previous, let a = previous.rank, let b = status.rank else { return status.label + tail }
        if b < a { return "Slipped to " + status.label + tail }
        if b > a { return "Up to " + status.label + tail }
        return status.label + tail
    }

    /// One entry per completed milestone ("Unit 3 done"), dated when it was completed. Never duplicated.
    public static func milestoneEntries(_ milestones: [Milestone], existing: [GoalStatusEntry], now: Date) -> [GoalStatusEntry] {
        let recorded = Set(existing.compactMap(\.milestoneId))
        return milestones.filter { !$0.isDeleted && $0.isDone && !recorded.contains($0.id) }.map { m in
            GoalStatusEntry(goalId: m.goalId, date: m.doneDate ?? m.updatedAt, status: .milestone, note: m.title + " done", milestoneId: m.id, now: now)
        }
    }

    /// Appends new status and milestone entries to `d.goalHistory`. Returns how many were added.
    @discardableResult
    public static func record(_ observations: [Observation], into d: inout AppData, now: Date) -> Int {
        let before = d.goalHistory ?? []
        // Unticked or undone again: "done" lines that aren't true any more go. A goal reopened after a day keeps its history.
        let open = Set(d.milestones.filter { !$0.isDone }.map(\.id))
        let undone = Set(observations.filter { $0.status != .done }.compactMap { o -> UUID? in
            guard let last = lastStatus(goal: o.goalId, in: before), last.status == .done, now.timeIntervalSince(last.date) < 86_400 else { return nil }
            return last.id
        })
        let existing = before.filter { !($0.milestoneId.map(open.contains) ?? false) && !undone.contains($0.id) }
        if existing.count != before.count { d.goalHistory = existing }
        let goalIds = Set(d.goals.filter { !$0.isDeleted }.map(\.id))
        let added = statusEntries(observations.filter { goalIds.contains($0.goalId) }, existing: existing, now: now)
            + milestoneEntries(d.milestones.filter { goalIds.contains($0.goalId) }, existing: existing, now: now)
        guard !added.isEmpty else { return 0 }
        d.goalHistory = existing + added
        return added.count
    }

    /// Newest first, for one goal.
    public static func entries(goal: UUID, in history: [GoalStatusEntry]) -> [GoalStatusEntry] {
        history.filter { !$0.isDeleted && $0.goalId == goal }.sorted { ($0.date, $0.createdAt) > ($1.date, $1.createdAt) }
    }

    /// "video" reads "videos". A unit typed as a plural ("nights") or a short one ("km") stays as it is.
    static func plural(_ unit: String) -> String { unit.count <= 3 || unit.last?.isLetter != true || unit.lowercased().hasSuffix("s") ? unit : unit + "s" }

    /// "2 of 6 milestones done, 4 days left" / "3 of 12 videos, 1 day left" / "14 h of 40 h".
    public static func detail(goal: Goal, milestones: [Milestone], progress: Double, totalHours: Double, daysLeft: Int?) -> String {
        var head: String
        switch goal.measure {
        case .milestones:
            let marks = milestones.filter { !$0.isDeleted && $0.goalId == goal.id }
            head = marks.isEmpty ? Percent.text(progress) + " done"
                : "\(marks.filter(\.isDone).count) of \(marks.count) milestones done"
        case .count:
            let target = goal.targetValue ?? 0
            head = "\(Amount.text(goal.progressValue)) of \(Amount.text(target))" + (goal.unit.map { " " + (target == 1 ? $0 : plural($0)) } ?? " done")
        case .hours:
            head = "\(TimeFormat.duration(hours: totalHours)) of \(TimeFormat.duration(hours: goal.targetHours ?? 0))"
        }
        if let daysLeft, daysLeft >= 0 { head += ", \(daysLeft) day\(daysLeft == 1 ? "" : "s") left" }
        return head
    }

    /// Days from `today` to the end of the goal's window (its own end inside the season, or the season's).
    public static func daysLeft(goal: Goal, season: Season?, today: Date, calendar: Calendar = AppCalendar.current) -> Int? {
        let ends = [goal.endDate, season?.end].compactMap { $0 }
        guard let end = ends.min() else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: calendar.startOfDay(for: end)).day
    }

}

// MARK: - Applied suggestions

/// A rule or coach suggestion (change set) the user accepted. Shown as a pale green "Applied" card.
public struct AppliedSuggestion: Record {
    public var id: UUID
    public var title: String
    /// One line: the change set's summary, or its counts ("2 moved · 1 added").
    public var detail: String
    public var date: Date
    /// The one goal the change touched, if exactly one.
    public var goalId: UUID?
    public var changeSetId: UUID?
    /// Plans that joined `changeSetId` while it waited for review (additive, optional).
    public var includes: [UUID]?
    /// The changes that went through, by id (additive; nil in older records, which kept all or didn't say).
    public var kept: [UUID]?
    public var source: ChangeSource?
    public var createdAt: Date
    public var updatedAt: Date
    public var deletedAt: Date?
    public init(id: UUID = UUID(), title: String, detail: String, date: Date, goalId: UUID? = nil,
                changeSetId: UUID? = nil, source: ChangeSource? = nil, now: Date = Date()) {
        self.id = id; self.title = title; self.detail = detail; self.date = date; self.goalId = goalId
        self.changeSetId = changeSetId; self.source = source; self.createdAt = now; self.updatedAt = now; self.deletedAt = nil
    }

    /// Kept at most; the oldest drop off.
    public static let limit = 200

    /// The record for applying `cs` (or only `opIds` of it); nil when nothing would be applied.
    public static func make(from cs: ChangeSet, only opIds: Set<UUID>? = nil, now: Date) -> AppliedSuggestion? {
        let ops = cs.ops.filter { opIds?.contains($0.id) ?? true }
        let edits = (cs.edits ?? []).filter { opIds?.contains($0.id) ?? true }
        guard !ops.isEmpty || !edits.isEmpty || cs.restDay != nil else { return nil }
        let summary = cs.summary.split(whereSeparator: \.isNewline).first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        var detail = summary
        if detail.isEmpty {
            let added = ops.filter { $0.kind == .add }.count
            let moved = ops.filter { $0.kind == .move || $0.kind == .edit }.count
            let removed = ops.filter { $0.kind == .remove }.count
            var parts: [String] = []
            if moved > 0 { parts.append("\(moved) moved") }
            if added > 0 { parts.append("\(added) added") }
            if removed > 0 { parts.append("\(removed) removed") }
            if !edits.isEmpty { parts.append("\(edits.count) edit\(edits.count == 1 ? "" : "s")") }
            if cs.restDay != nil { parts.append("Rest day") }
            detail = parts.joined(separator: " · ")
        }
        let goals = Set(ops.flatMap { [$0.before?.goalId, $0.after?.goalId] }.compactMap { $0 } + edits.compactMap(\.goalId))
        let title = cs.title.trimmingCharacters(in: .whitespaces)
        var entry = AppliedSuggestion(title: title.isEmpty ? "Plan change" : title, detail: detail, date: now,
                                      goalId: goals.count == 1 ? goals.first : nil, changeSetId: cs.id, source: cs.source, now: now)
        entry.includes = cs.includes
        entry.kept = ops.map(\.id) + edits.map(\.id)
        return entry
    }

    /// Appends, skipping a repeat of the same change set, and keeps the newest `limit`.
    public static func append(_ entry: AppliedSuggestion, to d: inout AppData) {
        var list = d.appliedSuggestions ?? []
        if let id = entry.changeSetId, let i = list.firstIndex(where: { $0.changeSetId == id && !$0.isDeleted }) {
            // Partial applies of the same set update the one record.
            list[i].kept = list[i].kept.map { $0 + (entry.kept ?? []).filter { !list[i].kept!.contains($0) } }
            list[i].detail = entry.detail; list[i].date = entry.date; list[i].updatedAt = entry.updatedAt
            if list[i].goalId != entry.goalId { list[i].goalId = nil }
        } else {
            list.append(entry)
        }
        if list.count > limit { list.removeFirst(list.count - limit) }
        d.appliedSuggestions = list
    }

    /// Newest first; optionally only those linked to `goal`.
    public static func recent(_ list: [AppliedSuggestion], limit: Int = 3, goal: UUID? = nil) -> [AppliedSuggestion] {
        Array(list.filter { !$0.isDeleted && (goal == nil || $0.goalId == goal) }.sorted { $0.date > $1.date }.prefix(limit))
    }
}
