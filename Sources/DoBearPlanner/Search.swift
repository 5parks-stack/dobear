import Foundation
import DoBearCore

// MARK: - Kinds and filters

/// What a search result is. Reminders are tasks synced with Apple Reminders.
public enum SearchKind: String, CaseIterable, Sendable, Identifiable {
    case task, reminder, block, event, goal, milestone, note, journal, feedback
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .task: "Tasks"; case .reminder: "Reminders"; case .block: "Blocks"; case .event: "Events"
        case .goal: "Goals"; case .milestone: "Milestones"; case .note: "Notes"; case .journal: "Journal"; case .feedback: "Feedback"
        }
    }
    public var singular: String {
        switch self {
        case .task: "Task"; case .reminder: "Reminder"; case .block: "Block"; case .event: "Event"; case .goal: "Goal"
        case .milestone: "Milestone"; case .note: "Note"; case .journal: "Journal"; case .feedback: "Feedback"
        }
    }
    /// The Type chips offered in the filter bar.
    public static let chips: [SearchKind] = [.task, .event, .block, .reminder, .note, .journal, .feedback]
}

/// A date range used by the Due and Scheduled filters.
public enum DateRange: Hashable, Sendable {
    case overdue, today, tomorrow, thisWeek, nextWeek, none
    case day(Date)
    /// On or before the end of this day.
    case onOrBefore(Date)
    /// After the end of this day.
    case after(Date)
    case between(Date, Date)

    public static let presets: [DateRange] = [.overdue, .today, .tomorrow, .thisWeek, .nextWeek, .none]

    public var token: String {
        switch self {
        case .overdue: "overdue"; case .today: "today"; case .tomorrow: "tomorrow"
        case .thisWeek: "this-week"; case .nextWeek: "next-week"; case .none: "none"
        case .day(let d): Self.iso(d)
        case .onOrBefore(let d): Self.iso(d)
        case .after(let d): Self.iso(d)
        case .between(let a, let b): Self.iso(a) + ".." + Self.iso(b)
        }
    }
    public var label: String {
        switch self {
        case .overdue: "Overdue"; case .today: "Today"; case .tomorrow: "Tomorrow"; case .thisWeek: "This week"
        case .nextWeek: "Next week"; case .none: "No date"
        case .day(let d): TimeFormat.day(d)
        case .onOrBefore(let d): "By " + TimeFormat.weekdayDate(d)
        case .after(let d): "After " + TimeFormat.weekdayDate(d)
        case .between(let a, let b): TimeFormat.dateRange(a, b)
        }
    }
    static func iso(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
        return f.string(from: d)
    }

    public func contains(_ date: Date?, now: Date, calendar: Calendar) -> Bool {
        let today = calendar.startOfDay(for: now)
        func dayEnd(_ d: Date) -> Date { calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: d))! }
        guard let date else { return self == .none }
        switch self {
        case .none: return false
        case .overdue: return date < today
        case .today: return calendar.isDate(date, inSameDayAs: today)
        case .tomorrow: return calendar.isDate(date, inSameDayAs: calendar.date(byAdding: .day, value: 1, to: today)!)
        case .thisWeek: return calendar.dateInterval(of: .weekOfYear, for: today)!.includes(date)
        case .nextWeek:
            return calendar.dateInterval(of: .weekOfYear, for: calendar.date(byAdding: .day, value: 7, to: today)!)!.includes(date)
        case .day(let d): return calendar.isDate(date, inSameDayAs: d)
        case .onOrBefore(let d): return date < dayEnd(d)
        case .after(let d): return date >= dayEnd(d)
        case .between(let a, let b): return date >= calendar.startOfDay(for: a) && date < dayEnd(b)
        }
    }
}

public enum StatusFilter: String, CaseIterable, Sendable { case open, done, scheduled, unscheduled, overdue, pinned }

/// Everything a query can narrow by. Every field is optional; empty means "any".
public struct SearchFilter: Hashable, Sendable {
    public var kinds: Set<SearchKind> = []
    /// Goal slugs or title prefixes, e.g. "writing" from `goal:writing`.
    public var goalTerms: [String] = []
    public var due: DateRange?
    public var scheduled: DateRange?
    public var statuses: Set<StatusFilter> = []
    public var hasReminder: Bool?
    public var hasNotes: Bool?
    public var minMinutes: Int?
    public var maxMinutes: Int?
    public var tags: [String] = []
    public var energy: EnergyTag?
    public var mood: Int?
    public var template: String?
    /// Free words that must all appear.
    public var text: String = ""
    public init() {}
    public var isEmpty: Bool { self == SearchFilter() }
}

/// One recognised token (`due:tomorrow`, `#deep`) with a short chip label.
public struct SearchToken: Hashable, Sendable {
    public let raw: String
    public let label: String
}

// MARK: - Query parsing

public enum SearchQuery {
    /// Parses natural tokens (`due:tomorrow`, `due<fri`, `on:mon`, `goal:writing`, `#tag`, `is:done`, `is:overdue`,
    /// `has:note`, `type:event`, `energy:draining`, `mood:4`, `template:morning`, `dur<30`) and leaves the rest as text.
    public static func parse(_ query: String, now: Date, calendar: Calendar = AppCalendar.current) -> (filter: SearchFilter, tokens: [SearchToken]) {
        var f = SearchFilter()
        var tokens: [SearchToken] = []
        var words: [String] = []
        for raw in query.split(whereSeparator: \.isWhitespace).map(String.init) {
            let w = raw.lowercased()
            if let label = apply(w, to: &f, now: now, calendar: calendar) {
                tokens.append(SearchToken(raw: raw, label: label))
            } else {
                words.append(raw)
            }
        }
        f.text = words.joined(separator: " ")
        return (f, tokens)
    }

    /// True when a single word is a recognised token.
    public static func isToken(_ word: String, now: Date, calendar: Calendar = AppCalendar.current) -> Bool {
        var f = SearchFilter()
        return apply(word.lowercased(), to: &f, now: now, calendar: calendar) != nil
    }

    private static func apply(_ w: String, to f: inout SearchFilter, now: Date, calendar: Calendar) -> String? {
        if w.hasPrefix("#"), w.count > 1 {
            let tag = String(w.dropFirst())
            f.tags.append(tag)
            return "#" + tag
        }
        func split(_ prefix: String, _ ops: [String]) -> (String, String)? {
            guard w.hasPrefix(prefix) else { return nil }
            let rest = w.dropFirst(prefix.count)
            for op in ops where rest.hasPrefix(op) {
                let value = String(rest.dropFirst(op.count))
                return value.isEmpty ? nil : (op, value)
            }
            return nil
        }
        for key in ["due", "on", "scheduled", "sched"] {
            guard let (op, value) = split(key, [":", "<=", "<", ">=", ">"]) else { continue }
            guard let range = range(value, op: op, now: now, calendar: calendar) else { return nil }
            if key == "due" { f.due = range } else { f.scheduled = range }
            return (key == "due" ? "Due " : "On ") + range.label.lowercasedFirst
        }
        if let (_, v) = split("goal", [":"]) {
            f.goalTerms.append(v)
            return "Goal: " + v
        }
        if let (_, v) = split("is", [":"]) {
            let map: [String: StatusFilter] = ["open": .open, "todo": .open, "done": .done, "complete": .done, "completed": .done,
                                               "scheduled": .scheduled, "unscheduled": .unscheduled, "overdue": .overdue, "pinned": .pinned]
            guard let s = map[v] else { return nil }
            f.statuses.insert(s)
            return s.rawValue.capitalized
        }
        if let (_, v) = split("has", [":"]) {
            switch v {
            case "note", "notes": f.hasNotes = true; return "Has notes"
            case "reminder", "reminders": f.hasReminder = true; return "Has reminder"
            default: return nil
            }
        }
        if let (_, v) = split("type", [":"]) ?? split("in", [":"]) {
            let singular = v.hasSuffix("s") && v != "s" ? String(v.dropLast()) : v
            let aliases: [String: SearchKind] = ["meeting": .event, "calendar": .event, "entry": .journal, "entrie": .journal, "todo": .task]
            guard let kind = SearchKind(rawValue: singular) ?? aliases[singular] else { return nil }
            f.kinds.insert(kind)
            return kind.singular
        }
        if let (_, v) = split("energy", [":"]) {
            guard let e = EnergyTag(rawValue: v) else { return nil }
            f.energy = e
            return e.rawValue.capitalized
        }
        if let (_, v) = split("mood", [":"]) {
            guard let m = Int(v), (1...5).contains(m) else { return nil }
            f.mood = m
            return "Mood \(m)"
        }
        if let (_, v) = split("template", [":"]) {
            guard JournalTemplate(rawValue: v) != nil else { return nil }
            f.template = v
            return v.capitalized
        }
        if let (op, v) = split("dur", [":", "<=", "<", ">=", ">"]) ?? split("duration", [":", "<=", "<", ">=", ">"]) {
            guard let minutes = Self.minutes(v) else { return nil }
            switch op {
            case "<", "<=": f.maxMinutes = minutes; return "≤ " + TimeFormat.duration(minutes: minutes)
            case ">", ">=": f.minMinutes = minutes; return "≥ " + TimeFormat.duration(minutes: minutes)
            default: f.minMinutes = minutes; f.maxMinutes = minutes; return TimeFormat.duration(minutes: minutes)
            }
        }
        return nil
    }

    static func minutes(_ v: String) -> Int? {
        if let n = Int(v) { return n }
        if v.hasSuffix("m"), let n = Int(v.dropLast()) { return n }
        if v.hasSuffix("min"), let n = Int(v.dropLast(3)) { return n }
        if v.hasSuffix("h"), let n = Double(v.dropLast().replacingOccurrences(of: ",", with: ".")) {
            return Int(exactly: (n * 60).rounded(.towardZero))
        }
        return nil
    }

    /// `today`, `tomorrow`, `this-week`, `next-week`, `overdue`, `none`, a weekday (`fri`, `next-mon`), `nov-30`,
    /// `2026-11-30` or a custom range `2026-11-30..2026-12-04`.
    static func range(_ value: String, op: String, now: Date, calendar: Calendar) -> DateRange? {
        let named: [String: DateRange] = ["overdue": .overdue, "today": .today, "tomorrow": .tomorrow, "tmrw": .tomorrow,
                                          "week": .thisWeek, "this-week": .thisWeek, "thisweek": .thisWeek,
                                          "next-week": .nextWeek, "nextweek": .nextWeek, "none": .none, "no-date": .none, "nodate": .none]
        if op == ":", let r = named[value] { return r }
        if op == ":", value.contains("..") {
            let parts = value.components(separatedBy: "..")
            guard parts.count == 2, let a = day(parts[0], now: now, calendar: calendar), let b = day(parts[1], now: now, calendar: calendar) else { return nil }
            return .between(min(a, b), max(a, b))
        }
        guard let d = day(value, now: now, calendar: calendar) else { return nil }
        switch op {
        case "<", "<=": return .onOrBefore(op == "<" ? calendar.date(byAdding: .day, value: -1, to: d)! : d)
        case ">", ">=": return .after(op == ">=" ? calendar.date(byAdding: .day, value: -1, to: d)! : d)
        default: return .day(d)
        }
    }

    /// One day from a word, reusing `QuickCaptureParser` (weekdays, "next mon", "nov 30", ISO dates).
    static func day(_ value: String, now: Date, calendar: Calendar) -> Date? {
        if value == "today" { return calendar.startOfDay(for: now) }
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.calendar = Calendar(identifier: .gregorian); f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd"
        if let d = f.date(from: value) { return d }
        let phrase = value.replacingOccurrences(of: "-", with: " ")
        let parsed = QuickCaptureParser.parse(phrase, now: now, calendar: calendar, upcoming: false)
        guard let date = parsed.date, parsed.title.isEmpty else { return nil }
        return calendar.startOfDay(for: date)
    }
}

extension String {
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}

// MARK: - Index

/// One searchable thing, flattened from the store and the calendar.
public struct SearchItem: Identifiable, Hashable, Sendable {
    public var id: String
    public var kind: SearchKind
    public var refId: UUID?
    public var eventId: String?
    public var title: String
    public var body: String
    public var goalId: UUID?
    public var due: Date?
    /// Block or event start, or the day of a journal entry / note.
    public var scheduled: Date?
    public var createdAt: Date
    public var done: Bool
    public var isScheduled: Bool
    public var hasReminder: Bool
    public var hasNotes: Bool
    public var minutes: Int?
    public var tags: [String]
    public var energy: EnergyTag?
    public var mood: Int?
    public var template: String?
    public var pinned: Bool
    /// Made by a habit: shown in Habits and as its block, never in the task lists.
    public var fromHabit: Bool
    /// When the task's booked time has all gone by; past that, unticked, the booking was missed.
    public var missedAfter: Date?
    public init(id: String, kind: SearchKind, refId: UUID? = nil, eventId: String? = nil, title: String, body: String = "",
                goalId: UUID? = nil, due: Date? = nil, scheduled: Date? = nil, createdAt: Date, done: Bool = false,
                isScheduled: Bool = false, hasReminder: Bool = false, hasNotes: Bool = false, minutes: Int? = nil,
                tags: [String] = [], energy: EnergyTag? = nil, mood: Int? = nil, template: String? = nil, pinned: Bool = false, fromHabit: Bool = false) {
        self.id = id; self.kind = kind; self.refId = refId; self.eventId = eventId; self.title = title; self.body = body
        self.goalId = goalId; self.due = due; self.scheduled = scheduled; self.createdAt = createdAt; self.done = done
        self.isScheduled = isScheduled; self.hasReminder = hasReminder; self.hasNotes = hasNotes; self.minutes = minutes
        self.tags = tags; self.energy = energy; self.mood = mood; self.template = template; self.pinned = pinned; self.fromHabit = fromHabit
    }
}

public enum SearchSort: String, CaseIterable, Sendable, Identifiable {
    case relevance, due, created, duration, goal
    public var id: String { rawValue }
    public var title: String { rawValue.capitalized }
}

public enum SearchIndex {
    /// Flattens tasks, blocks, events, goals, milestones, notes, journal entries and feedback.
    /// Private calendar events are indexed as "Busy" with no title text.
    public static func build(data: AppData, events: [ExternalEvent], privateCalendarIds: Set<String> = []) -> [SearchItem] {
        var out: [SearchItem] = []
        let notes = data.noteList.filter { !$0.isDeleted }
        let blocks = data.blocks.filter { !$0.isDeleted }
        let noted = Set(notes.flatMap(\.links).compactMap { ref -> UUID? in if case .task(let id) = ref { return id }; return nil })
        // Grouped once: filtering every block per task was O(tasks × blocks) and stalled each edit on large stores.
        let taskById = Dictionary(data.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let blockById = Dictionary(blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ends = TaskRules.missed(blocks: blocks, sessions: data.sessions, now: .distantFuture).mapValues(\.end)
        let blocksByTask = Dictionary(grouping: blocks.filter { $0.taskId != nil }) { $0.taskId! }
        for t in data.tasks where !t.isDeleted {
            let own = blocksByTask[t.id] ?? []
            let next = own.filter { $0.completedAt == nil }.map(\.start).min() ?? own.map(\.start).max()
            out.append(SearchItem(
                id: "task:" + t.id.uuidString, kind: t.reminderId == nil ? .task : .reminder, refId: t.id, title: t.title,
                body: t.notes + " " + t.subtasks.map(\.title).joined(separator: " "), goalId: t.goalId, due: t.dueDate,
                scheduled: next, createdAt: t.createdAt, done: t.isDone, isScheduled: own.contains { $0.completedAt == nil },
                hasReminder: t.reminderId != nil, hasNotes: !t.notes.isEmpty || noted.contains(t.id), minutes: t.estimateMinutes,
                tags: t.tags, energy: t.energy, fromHabit: t.habitId != nil))
            out[out.count - 1].missedAfter = ends[t.id]
        }
        let blockNoted = Set(notes.flatMap(\.links).compactMap { ref -> UUID? in if case .block(let id) = ref { return id }; return nil })
        for b in blocks where !b.kind.isReservation {
            let task = b.taskId.flatMap { taskById[$0] }
            out.append(SearchItem(
                id: "block:" + b.id.uuidString, kind: .block, refId: b.id, title: b.title, goalId: b.goalId ?? task?.goalId,
                due: task?.dueDate, scheduled: b.start, createdAt: b.createdAt, done: b.completedAt != nil, isScheduled: true,
                hasReminder: task?.reminderId != nil, hasNotes: blockNoted.contains(b.id) || !(task?.notes.isEmpty ?? true),
                minutes: b.minutes, tags: task?.tags ?? [], energy: task?.energy))
        }
        let eventNoted = Set(notes.compactMap(\.eventId))
        for e in events where !e.isAllDay {
            let hidden = e.isPrivate || privateCalendarIds.contains(e.calendarId)
            out.append(SearchItem(
                id: "event:" + e.id, kind: .event, eventId: e.id, title: hidden ? "Busy" : e.title,
                body: hidden ? "" : [e.calendarTitle, e.location ?? ""].joined(separator: " "), scheduled: e.start, createdAt: e.start,
                isScheduled: true, hasNotes: eventNoted.contains(e.id),
                minutes: Int(e.end.timeIntervalSince(e.start) / 60)))
        }
        for g in data.goals where !g.isDeleted && !g.archived {
            out.append(SearchItem(id: "goal:" + g.id.uuidString, kind: .goal, refId: g.id, title: g.title, body: g.notes,
                                  goalId: g.id, createdAt: g.createdAt, hasNotes: !g.notes.isEmpty))
        }
        let liveGoals = Set(data.goals.lazy.filter { !$0.isDeleted }.map(\.id))
        let milestones = data.milestones.filter { !$0.isDeleted && liveGoals.contains($0.goalId) }
        for m in milestones {
            out.append(SearchItem(id: "milestone:" + m.id.uuidString, kind: .milestone, refId: m.id, title: m.title, goalId: m.goalId,
                                  due: m.dueDate, createdAt: m.createdAt, done: m.isDone, pinned: m.isPinned))
        }
        var titles: [NoteItemRef: String] = [:]
        for g in data.goals where !g.isDeleted { titles[.goal(g.id)] = g.title }
        for m in milestones { titles[.milestone(m.id)] = m.title }
        for h in data.habits ?? [] where !h.isDeleted { titles[.habit(h.id)] = h.title }
        for t in data.tasks where !t.isDeleted { titles[.task(t.id)] = t.title }
        for b in blocks { titles[.block(b.id)] = b.title }
        for event in events where !event.isPrivate && !privateCalendarIds.contains(event.calendarId) {
            titles[.event(event.id)] = event.title
        }
        for n in notes {
            let linked = n.links.compactMap { titles[$0] }.joined(separator: " ")
            let goal = n.goalId ?? n.taskId.flatMap { taskById[$0] }?.goalId ?? n.blockId.flatMap { blockById[$0] }?.goalId
            out.append(SearchItem(id: "note:" + n.id.uuidString, kind: .note, refId: n.id, eventId: n.eventId, title: n.headline,
                                  body: [n.text, linked, n.subjectTitle ?? ""].joined(separator: " "), goalId: goal, scheduled: n.createdAt,
                                  createdAt: n.createdAt, hasNotes: true, tags: hashtags(n.text), pinned: n.pinned))
        }
        for r in data.reflections where !r.isDeleted {
            let answers = (r.answers ?? [:]).sorted { $0.key < $1.key }.map(\.value).filter { !$0.isEmpty }.joined(separator: " · ")
            let text = [r.text, answers].filter { !$0.isEmpty }.joined(separator: " · ")
            let title = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            out.append(SearchItem(
                id: "journal:" + r.id.uuidString, kind: .journal, refId: r.id, eventId: r.eventId, title: title.isEmpty ? "Entry" : title,
                body: text + " " + (r.emotions ?? []).joined(separator: " "),
                goalId: r.goalId ?? r.taskId.flatMap { taskById[$0] }?.goalId, scheduled: r.date, createdAt: r.createdAt,
                hasNotes: true, tags: (r.tags ?? []) + hashtags(r.text), mood: r.mood,
                template: r.template ?? (r.kind == .weekly ? JournalTemplate.weekly.rawValue : nil)))
        }
        for fb in data.feedbackList where !fb.isDeleted {
            out.append(SearchItem(
                id: "feedback:" + fb.id.uuidString, kind: .feedback, refId: fb.id, title: fb.title,
                body: [FeedbackRecall.ratingText(fb.rating), fb.note, fb.tags.joined(separator: " ")].joined(separator: " "),
                goalId: fb.goalId, scheduled: fb.date, createdAt: fb.createdAt, done: true, tags: fb.tags))
        }
        return out
    }

    static func hashtags(_ text: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: #"(?<![\p{L}\p{N}&])#([\p{L}][\p{L}\p{N}_-]*)"#) else { return [] }
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)).lowercased() }
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
    static func slug(_ s: String) -> String { fold(s).split { !$0.isLetter && !$0.isNumber }.joined(separator: "-") }

    /// Items matching the filter, best first.
    public static func run(_ items: [SearchItem], filter f: SearchFilter, goals: [Goal], now: Date, calendar: Calendar = AppCalendar.current,
                           sort: SearchSort = .relevance, clock: Date? = nil) -> [SearchItem] {
        // Just after midnight `now` can still be the evening before; a booking is missed by the real time.
        let clock = clock ?? now
        let goalIds: Set<UUID>? = f.goalTerms.isEmpty ? nil : Set(goals.filter { g in
            let s = slug(g.title)
            return f.goalTerms.contains { term in let t = slug(term); return s == t || s.hasPrefix(t) || s.contains(t) }
        }.map(\.id))
        let words = f.text.split(whereSeparator: \.isWhitespace).map { fold(String($0)) }
        let today = calendar.startOfDay(for: now)
        var scored: [(SearchItem, Int)] = []
        for item in items {
            if !f.kinds.isEmpty {
                let ok = f.kinds.contains(item.kind) || (f.kinds.contains(.task) && item.kind == .reminder)
                    || (f.kinds.contains(.reminder) && item.hasReminder && item.kind == .task)
                if !ok { continue }
            }
            if let goalIds, !(item.goalId.map(goalIds.contains) ?? false) { continue }
            if let due = f.due {
                guard [.task, .reminder, .block, .milestone].contains(item.kind) else { continue }
                if due == .overdue { if item.done || !(item.due.map { $0 < today } ?? false) { continue } }
                else if !due.contains(item.due, now: now, calendar: calendar) { continue }
            }
            if let on = f.scheduled {
                if on == .overdue {
                    if item.done || !(item.scheduled.map { $0 < today } ?? false) { continue }
                } else if !on.contains(item.scheduled, now: now, calendar: calendar) { continue }
            }
            var statusOK = true
            for s in f.statuses {
                switch s {
                case .open: statusOK = statusOK && !item.done && [.task, .reminder, .block, .milestone].contains(item.kind)
                case .done: statusOK = statusOK && item.done && item.kind != .feedback
                case .scheduled: statusOK = statusOK && item.isScheduled && [.task, .reminder].contains(item.kind)
                case .unscheduled: statusOK = statusOK && !item.isScheduled && !item.done && [.task, .reminder].contains(item.kind)
                case .overdue:
                    statusOK = statusOK && !item.done && ((item.due.map { $0 < today } ?? false) || (item.missedAfter.map { $0 <= clock } ?? false)) && [.task, .reminder, .milestone].contains(item.kind)
                case .pinned: statusOK = statusOK && item.pinned
                }
            }
            if !statusOK { continue }
            if let r = f.hasReminder, item.hasReminder != r { continue }
            if let n = f.hasNotes {
                if item.hasNotes != n || [.note, .journal, .feedback].contains(item.kind) { continue }
            }
            if let lo = f.minMinutes, (item.minutes ?? -1) < lo { continue }
            if let hi = f.maxMinutes, (item.minutes ?? Int.max) > hi { continue }
            if !f.tags.isEmpty {
                let have = Set(item.tags.map { fold($0) })
                if !f.tags.allSatisfy({ have.contains(fold($0)) }) { continue }
            }
            if let e = f.energy, item.energy != e { continue }
            if let m = f.mood, item.mood != m { continue }
            if let t = f.template, item.template != t { continue }
            var score = 0
            if !words.isEmpty {
                let title = fold(item.title), body = fold(item.body)
                var all = true
                for w in words {
                    if title.hasPrefix(w) { score += 6 }
                    else if title.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(w) }) { score += 4 }
                    else if title.contains(w) { score += 3 }
                    else if body.contains(w) { score += 1 }
                    else { all = false; break }
                }
                if !all { continue }
            }
            if !item.done { score += 1 }
            if item.pinned { score += 1 }
            scored.append((item, score))
        }
        func near(_ item: SearchItem) -> Double { abs((item.scheduled ?? item.due ?? item.createdAt).timeIntervalSince(now)) }
        let goalOrder = Dictionary(uniqueKeysWithValues: goals.enumerated().map { ($1.id, $0) })
        switch sort {
        case .relevance:
            scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : near($0.0) < near($1.0) }
        case .due:
            scored.sort { ($0.0.due ?? .distantFuture, $0.0.title) < ($1.0.due ?? .distantFuture, $1.0.title) }
        case .created:
            scored.sort { $0.0.createdAt > $1.0.createdAt }
        case .duration:
            scored.sort { ($0.0.minutes ?? Int.max, $0.0.title) < ($1.0.minutes ?? Int.max, $1.0.title) }
        case .goal:
            scored.sort {
                (goalOrder[$0.0.goalId ?? UUID()] ?? Int.max, $0.0.title) < (goalOrder[$1.0.goalId ?? UUID()] ?? Int.max, $1.0.title)
            }
        }
        return scored.map(\.0)
    }

    /// Convenience: parse and run in one go.
    public static func search(_ query: String, items: [SearchItem], goals: [Goal], now: Date, calendar: Calendar = AppCalendar.current,
                              sort: SearchSort = .relevance, clock: Date? = nil) -> [SearchItem] {
        run(items, filter: SearchQuery.parse(query, now: now, calendar: calendar).filter, goals: goals, now: now, calendar: calendar, sort: sort, clock: clock)
    }

    /// The tasks a task list shows for `query`: Tasks, its smart lists and their sidebar counts all use this.
    /// Open and finished tasks both come back, because the list shows finished ones in its Completed section.
    public static func taskList(_ query: String, items: [SearchItem], goals: [Goal], now: Date, calendar: Calendar = AppCalendar.current,
                                sort: SearchSort = .relevance, clock: Date? = nil) -> [SearchItem] {
        let filters = query.split(separator: " ").filter { $0 != "is:open" && $0 != "is:done" }.joined(separator: " ")
        return search("type:task " + filters, items: items, goals: goals, now: now, calendar: calendar, sort: sort, clock: clock).filter { !$0.fromHabit }
    }
}

// MARK: - Feedback recall (deterministic, the user's own notes)

public enum TitleKey {
    private static let stop: Set<String> = ["a", "an", "the", "and", "of", "for", "to", "my", "on", "in"]
    private static let markers: Set<String> = ["ep", "episode", "part", "pt", "ch", "chapter", "no", "vol", "v", "week", "wk", "day"]
    /// Lowercase, diacritics folded, punctuation and numbers dropped ("Edit episode 2" == "edit ep. 3" == "edit").
    public static func make(_ title: String) -> String {
        let folded = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var kept: [String] = []
        for w in words {
            if w.contains(where: \.isNumber) {
                if let last = kept.last, markers.contains(last) { kept.removeLast() }
                continue
            }
            kept.append(w)
        }
        let meaningful = kept.filter { !stop.contains($0) }
        return (meaningful.isEmpty ? kept : meaningful).joined(separator: " ")
    }
    public static func matches(_ a: String, _ b: String) -> Bool {
        let ka = make(a), kb = make(b)
        return !ka.isEmpty && ka == kb
    }
}

public enum FeedbackRecall {
    /// Same title key first, then the same goal; newest first within each.
    public static func history(title: String, goalId: UUID?, in feedback: [TaskFeedback], includeGoal: Bool = true) -> [TaskFeedback] {
        let key = TitleKey.make(title)
        let live = feedback.filter { !$0.isDeleted }
        let same = live.filter { !key.isEmpty && ($0.titleKey == key || TitleKey.make($0.title) == key) }.sorted { $0.date > $1.date }
        guard includeGoal, let goalId else { return same }
        let ids = Set(same.map(\.id))
        let goal = live.filter { $0.goalId == goalId && !ids.contains($0.id) }.sorted { $0.date > $1.date }
        return same + goal
    }
    public static func lastTime(title: String, goalId: UUID?, in feedback: [TaskFeedback]) -> TaskFeedback? {
        history(title: title, goalId: goalId, in: feedback).first
    }
    /// What "Last time" shows: feedback, or a note left on a focus session that was never rated.
    public struct Recall: Sendable, Equatable {
        public let text: String
        public let rating: FeedbackRating?
        public let date: Date
    }
    /// The same title first, then the same goal; the newest of each.
    public static func recall(title: String, goalId: UUID?, feedback: [TaskFeedback], sessions: [FocusSession]) -> Recall? {
        let key = TitleKey.make(title)
        func clean(_ s: String?) -> String { (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let live = feedback.filter { !$0.isDeleted }
        let notes = Dictionary(sessions.filter { !$0.isDeleted && !clean($0.note).isEmpty }.map { ($0.id, clean($0.note)) }, uniquingKeysWith: { a, _ in a })
        let rated = Set(live.compactMap(\.sessionId))
        var found = [(key: String, goal: UUID?, recall: Recall)]()
        for f in live {
            var g = f
            if let note = f.sessionId.flatMap({ notes[$0] }), note != clean(f.note) { g.note = clean(f.note).isEmpty ? note : note + " · " + clean(f.note) }
            found.append((TitleKey.make(f.title), f.goalId, Recall(text: line(g), rating: f.rating, date: f.date)))
        }
        for s in sessions where !rated.contains(s.id) {
            if let note = notes[s.id] { found.append((TitleKey.make(s.title), s.goalId, Recall(text: note, rating: nil, date: s.end ?? s.start))) }
        }
        let same = found.filter { !key.isEmpty && $0.key == key }
        let pool = same.isEmpty ? found.filter { goalId != nil && $0.goal == goalId } : same
        return pool.max { $0.recall.date < $1.recall.date }?.recall
    }
    public static func ratingText(_ r: FeedbackRating) -> String {
        switch r { case .workedWell: "worked well"; case .okay: "okay"; case .didntWork: "didn’t work" }
    }
    /// "Did it before lunch, phone in other room: worked well"
    public static func line(_ f: TaskFeedback) -> String {
        let note = f.note.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = note.isEmpty ? f.tags.joined(separator: ", ") : note
        return lead.isEmpty ? ratingText(f.rating).prefix(1).uppercased() + ratingText(f.rating).dropFirst() : lead + ": " + ratingText(f.rating)
    }
}

// MARK: - Journal helpers

public enum OnThisDay {
    public enum Span: String, CaseIterable, Sendable {
        case week, month, season
        public var title: String {
            switch self { case .week: "A week ago"; case .month: "A month ago"; case .season: "A season ago" }
        }
    }
    /// The day `span` ago. A season is three months.
    public static func day(_ span: Span, today: Date, calendar: Calendar = AppCalendar.current) -> Date {
        let d = calendar.startOfDay(for: today)
        switch span {
        case .week: return calendar.date(byAdding: .day, value: -7, to: d)!
        case .month: return calendar.date(byAdding: .month, value: -1, to: d)!
        case .season: return calendar.date(byAdding: .month, value: -3, to: d)!
        }
    }
    /// Items that fall on each lookback day, newest span first; spans with nothing are left out.
    public static func match<T>(_ items: [T], date: (T) -> Date, today: Date, calendar: Calendar = AppCalendar.current) -> [(span: Span, items: [T])] {
        Span.allCases.compactMap { span in
            let day = day(span, today: today, calendar: calendar)
            let hits = items.filter { calendar.isDate(date($0), inSameDayAs: day) }
            return hits.isEmpty ? nil : (span, hits)
        }
    }
}

public enum JournalStreak {
    /// Consecutive days with an entry, ending today (or yesterday, so an unwritten today never reads as a broken streak).
    public static func current(_ dates: [Date], today: Date, calendar: Calendar = AppCalendar.current) -> Int {
        let days = Set(dates.map { calendar.startOfDay(for: $0) })
        var cursor = calendar.startOfDay(for: today)
        if !days.contains(cursor) { cursor = calendar.startOfDay(for: cursor.addingTimeInterval(-1)) }
        var n = 0
        while days.contains(cursor) {
            n += 1
            cursor = calendar.startOfDay(for: cursor.addingTimeInterval(-1))
        }
        return n
    }
    /// Longest run ever.
    public static func best(_ dates: [Date], calendar: Calendar = AppCalendar.current) -> Int {
        let days = Set(dates.map { calendar.startOfDay(for: $0) }).sorted()
        var best = 0, run = 0
        var prev: Date?
        for d in days {
            if let p = prev, calendar.dateInterval(of: .day, for: p)?.end == d { run += 1 } else { run = 1 }
            best = max(best, run)
            prev = d
        }
        return best
    }
}

/// A fixed bank of short prompts. Rotates by day; never learns.
public enum JournalPrompts {
    public static let bank: [String] = [
        "What moved forward today?",
        "What would make tomorrow easier?",
        "What did you say no to?",
        "Which task took longer than it should have?",
        "What drained you today?",
        "One thing you’d do differently.",
        "Where did you lose focus?",
        "What can you drop this week?",
        "What are you waiting on?",
        "What did you finish?",
        "Which meeting could have been a note?",
        "What did your calendar get wrong?",
        "What’s a decision you keep postponing?",
        "Which goal got your time today?",
        "What’s the one thing for tomorrow?",
    ]
    /// Prompt for a day, deterministic. `offset` cycles to the next prompt ("another").
    public static func prompt(for date: Date, offset: Int = 0, calendar: Calendar = AppCalendar.current) -> String {
        let day = calendar.ordinality(of: .day, in: .era, for: date) ?? 0
        return bank[((day + offset) % bank.count + bank.count) % bank.count]
    }
}
