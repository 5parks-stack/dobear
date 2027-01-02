import Foundation

/// A lasting rule the owner told Coach: "economics only after 6pm", "no gym on Fridays", "don't stack two hard things".
/// The words go with every request, so the AI reads them as they were meant. When the rule also has hours or days, the
/// planner keeps to them by itself, so Replan and Plan week follow the rule with AI off.
public struct PlanRule: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var text: String
    /// What it is about: one task, one goal, or everything when both are nil.
    public var goalId: UUID?
    public var taskId: UUID?
    /// Minutes from midnight. "After 18:00" has only `from`; "before 09:00" has only `to`.
    public var from: Int?
    public var to: Int?
    /// Weekdays (1 = Sunday) the hours count on; nil = every day. Other days are not limited.
    public var days: Set<Int>?
    /// Weekdays with no time for it at all.
    public var offDays: Set<Int>?
    public init(id: UUID = UUID(), text: String, goalId: UUID? = nil, taskId: UUID? = nil, from: Int? = nil, to: Int? = nil,
                days: Set<Int>? = nil, offDays: Set<Int>? = nil) {
        self.id = id; self.text = text; self.goalId = goalId; self.taskId = taskId
        self.from = from; self.to = to; self.days = days; self.offDays = offDays
    }

    /// Enough for a real life, few enough to read.
    public static let limit = 20

    /// The planner can keep to it without AI.
    public var hasTimes: Bool { from != nil || to != nil || !(offDays ?? []).isEmpty }

    /// The newer rule takes this one's place altogether.
    public func isReplaced(by new: PlanRule) -> Bool { remaining(after: new) == nil }

    /// What still holds once `new` is saved: all of this rule, the part that doesn't clash with it, or nothing.
    /// Rules that can both hold are both kept; only hours against hours, or days that would leave none, give way.
    public func remaining(after new: PlanRule) -> PlanRule? {
        if id == new.id { return nil }
        guard goalId == new.goalId, taskId == new.taskId else { return self }
        // The same words, or the same rule with other hours or days.
        // "No study on Mondays" and "no study on Fridays" read alike but both hold.
        if text.compare(new.text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame { return nil }
        guard hasTimes, new.hasTimes else {
            return Self.wording(text) == Self.wording(new.text) && Self.namedDays(text) == Self.namedDays(new.text) ? nil : self
        }
        let sameKind = (from != nil || to != nil) && (new.from != nil || new.to != nil) && (offDays ?? []).isEmpty
        if sameKind, (days ?? Set(1...7)).isSubset(of: new.days ?? Set(1...7)), Self.wording(text) == Self.wording(new.text) { return nil }
        var out = self
        let every = Set(1...7)
        var changed = Set<Int>()
        if from != nil || to != nil, new.from != nil || new.to != nil {
            let mine = days ?? every, shared = mine.intersection(new.days ?? every)
            let sameStart = from != nil && new.from != nil, sameEnd = to != nil && new.to != nil
            let apart = max(from ?? 0, new.from ?? 0) >= min(to ?? 1440, new.to ?? 1440)
            // An overnight stretch can't be compared by its ends, so the newer one stands.
            let overnight = (from ?? 0) > (to ?? 1440) || (new.from ?? 0) > (new.to ?? 1440)
            // A narrower exception still fits the original window. Intersect them on the named days.
            let narrower = (new.from ?? from ?? 0) >= (from ?? 0) && (new.to ?? to ?? 1440) <= (to ?? 1440)
            if !shared.isEmpty, !narrower || apart || overnight || mine == shared,
               sameStart || sameEnd || apart || overnight {
                let rest = mine.subtracting(shared)
                if !rest.isEmpty {
                    out.days = rest; changed = shared
                } else {
                    if sameStart || apart || overnight { out.from = nil }
                    if sameEnd || apart || overnight { out.to = nil }
                    if out.from == nil, out.to == nil { out.days = nil }
                }
            }
        }
        if var off = offDays {
            // Hours given for a day that was off open it again; two lists that leave no day at all can't both hold.
            if let named = new.days, new.from != nil || new.to != nil, named.isSubset(of: off) { off.subtract(named); changed.formUnion(named) }
            if off.union(new.offDays ?? []).count == 7 { off = [] }
            out.offDays = off.isEmpty ? nil : off
        }
        guard out.hasTimes else { return nil }
        if !changed.isEmpty {
            let symbols = AppCalendar.current.shortWeekdaySymbols
            out.text += ", except " + [2, 3, 4, 5, 6, 7, 1].filter(changed.contains).map { symbols[$0 - 1] }.joined(separator: ", ")
        }
        return out
    }

    private static func namedDays(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter }.filter { w in
            ["mon", "tue", "wed", "thu", "fri", "sat", "sun", "weekday", "weekend"].contains { w.hasPrefix($0) }
        }.map { String($0.prefix(5)) })
    }

    /// The words without their times and days, so "only after 6pm" and "only after 7pm" read as one rule.
    private static func wording(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .replacingOccurrences(of: #"\b(\d{1,2}([:.]\d{2})?( ?[ap]\.?m\.?)?|(mon|tue(s)?|wed(nes)?|thu(rs?)?|fri|sat(ur)?|sun)(day)?s?|weekdays|weekends|and)(?![a-z0-9])"#,
                                  with: " ", options: .regularExpression)
            .split { !$0.isLetter }.joined(separator: " ")
    }

    /// The saved rules once `new` joins them.
    public static func saving(_ new: PlanRule, to saved: [PlanRule]) -> [PlanRule] {
        saved.compactMap { $0.remaining(after: new) } + [new]
    }

    /// "After 18:00 on Mon, Tue. Not on Fri": what the planner keeps to. Empty when only the AI follows it.
    public func times(calendar: Calendar = AppCalendar.current) -> String {
        func names(_ days: Set<Int>) -> String {
            if days == [2, 3, 4, 5, 6] { return "weekdays" }
            if days == [1, 7] { return "weekends" }
            return [2, 3, 4, 5, 6, 7, 1].filter(days.contains).map { calendar.shortWeekdaySymbols[$0 - 1] }.joined(separator: ", ")
        }
        var parts = [String]()
        let hours: String? = switch (from, to) {
        case let (from?, to?): TimeFormat.minuteLabel(from) + " to " + TimeFormat.minuteLabel(to)
        case let (from?, nil): "After " + TimeFormat.minuteLabel(from)
        case let (nil, to?): "Before " + TimeFormat.minuteLabel(to)
        default: nil
        }
        if let hours { parts.append(hours + (days.map { $0.count == 7 ? "" : " on " + names($0) } ?? "")) }
        if let offDays, !offDays.isEmpty { parts.append("Not on " + names(offDays)) }
        return parts.joined(separator: ". ")
    }
}

extension PlannerPreferences {
    /// The rules with times for one piece of work. The closest one wins: its task's, then its goal's, then everything's.
    func timeRules(goalId: UUID?, taskId: UUID?) -> [PlanRule] {
        guard let all = savedRules?.filter(\.hasTimes), !all.isEmpty else { return [] }
        if let taskId {
            let own = all.filter { $0.taskId == taskId }
            if !own.isEmpty { return own }
        }
        if let goalId {
            let own = all.filter { $0.taskId == nil && $0.goalId == goalId }
            if !own.isEmpty { return own }
        }
        return all.filter { $0.taskId == nil && $0.goalId == nil }
    }

    /// Rules about the goal or everything, behind the ones that are closest to the work.
    private func widerRules(than closest: [PlanRule], goalId: UUID?) -> [PlanRule] {
        let used = Set(closest.map(\.id))
        return (savedRules ?? []).filter { $0.hasTimes && $0.taskId == nil && ($0.goalId == nil || $0.goalId == goalId) && !used.contains($0.id) }
    }

    /// These preferences with the hours the owner's rules leave for one piece of work; nil when no rule is about it.
    /// Hours a rule names count even outside work hours: "only after 6pm" is an evening, not nothing.
    public func following(goalId: UUID? = nil, taskId: UUID? = nil) -> PlannerPreferences? {
        let rules = timeRules(goalId: goalId, taskId: taskId)
        guard !rules.isEmpty else { return nil }
        let wider = widerRules(than: rules, goalId: goalId)
        var out = self
        out.savedRules = nil
        var week = [Int: WorkHours]()
        for day in 1...7 {
            var open = weekdayHours?[day] ?? hours, limited = false, clash = false
            for r in rules {
                if r.offDays?.contains(day) == true { out.workDays.remove(day); continue }
                guard r.from != nil || r.to != nil, r.days?.contains(day) ?? true else { continue }
                // A day off the owner named is meant.
                if r.days?.contains(day) == true { out.workDays.insert(day) }
                let next = Self.window(r, usual: open)
                guard limited, !next.isOvernight, !open.isOvernight else { open = next; limited = true; continue }
                let both = (max(open.startMinute, next.startMinute), min(open.endMinute, next.endMinute))
                if both.0 < both.1 { open = WorkHours(startMinute: both.0, endMinute: both.1) } else { out.workDays.remove(day) }
            }
            // An off day beats hours given by another rule, and so do hours that leave no time between them.
            if clash || rules.contains(where: { $0.offDays?.contains(day) == true }) { out.workDays.remove(day) }
            // Broader rules still hold wherever the closer ones say nothing else: "nothing on Sundays" also covers a goal
            // that has evenings of its own. Where both can't hold, the closer one wins.
            let named = rules.contains { $0.days?.contains(day) == true }
            for r in wider {
                if r.offDays?.contains(day) == true, !named { out.workDays.remove(day) }
                guard r.from != nil || r.to != nil, r.days?.contains(day) ?? true, !open.isOvernight, (r.from ?? 0) <= (r.to ?? 1440) else { continue }
                let both = (max(open.startMinute, r.from ?? 0), min(open.endMinute, r.to ?? 1440))
                if both.0 + 60 <= both.1 { open = WorkHours(startMinute: both.0, endMinute: both.1) }
            }
            week[day] = open
        }
        out.weekdayHours = week
        return out
    }

    /// An open end keeps the usual end of the day when that leaves two hours, else runs to 23:00; an open start likewise.
    private static func window(_ r: PlanRule, usual: WorkHours) -> WorkHours {
        switch (r.from, r.to) {
        case let (from?, to?): return WorkHours(startMinute: from, endMinute: to)
        case let (from?, nil):
            if usual.effectiveEndMinute >= from + 120 { return WorkHours(startMinute: from, endMinute: usual.endMinute) }
            return WorkHours(startMinute: from, endMinute: min(1440, max(from + 120, 23 * 60)))
        case let (nil, to?):
            let start = usual.startMinute + 60 <= to ? usual.startMinute : max(0, min(to - 60, max(to - 180, 5 * 60)))
            return WorkHours(startMinute: start, endMinute: to)
        default: return usual
        }
    }
}
