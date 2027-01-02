import Foundation

/// Owner rule: when the planner or the coach schedules or moves an existing task, the block keeps its length
/// (move) or spans the task's full remaining estimate (new block). It is never squeezed to fit a gap.
/// Only the owner's explicit instruction ("make it 30 min") may resize.
public enum BlockLength {
    /// Minutes a new block for `task` must span: the routine length, else the remaining estimate.
    public static func required(for task: TaskItem) -> Int {
        task.routine?.minutes ?? TaskRules.remainingMinutes(task)
    }

    /// Durations the owner named explicitly, in minutes: "30 min", "45m", "1h", "1.5 hours", "2 hrs", "half an hour".
    public static func explicitMinutes(in text: String) -> Set<Int> {
        var lower = text.lowercased()
        // "two more hours" reads like "2 more hours".
        for (word, digit) in ["one", "two", "three", "four", "five", "six", "seven", "eight"].enumerated().map({ ($1, $0 + 1) }) {
            lower = lower.replacingOccurrences(of: #"\b\#(word)(?=\s+((more|extra|additional)\s+)?(hours?|hrs?)\b)"#, with: "\(digit)", options: .regularExpression)
        }
        var out = Set<Int>()
        // "1h30", "1 hour 30 min".
        if let both = try? NSRegularExpression(pattern: #"\b(\d{1,2})\s*(?:hours?|hrs?|h)\s*(?:and\s+)?([0-5]?\d)(?:\s*(?:minutes?|mins?|m))?\b(?!\s*(?:hours?|hrs?|h|am|pm|:|%))"#) {
            let ns = lower as NSString
            for m in both.matches(in: lower, range: NSRange(location: 0, length: ns.length)) {
                guard let h = Int(ns.substring(with: m.range(at: 1))), let n = Int(ns.substring(with: m.range(at: 2))) else { continue }
                if (1...1440).contains(h * 60 + n) { out.insert(h * 60 + n) }
            }
        }
        let pattern = #"(\d+(?:\.\d+)?)\s*(?:(?:more|extra|additional)\s+)?(minutes?|mins?|m|hours?|hrs?|h)\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return out }
        let ns = lower as NSString
        for m in regex.matches(in: lower, range: NSRange(location: 0, length: ns.length)) {
            guard let value = Double(ns.substring(with: m.range(at: 1))) else { continue }
            let unit = ns.substring(with: m.range(at: 2))
            let minutes = unit.hasPrefix("h") ? value * 60 : value
            if minutes >= 1 && minutes <= 1440 { out.insert(Int(minutes.rounded())) }
        }
        if lower.contains("half an hour") || lower.contains("half hour") { out.insert(30) }
        if lower.contains("an hour") && !lower.contains("half an hour") { out.insert(60) }
        if lower.range(of: #"\b(another|(an )?extra|one more) hour\b"#, options: .regularExpression) != nil { out.insert(60) }
        if lower.contains("hour and a half") { out.insert(90) }
        return out
    }

    /// Backstop for rule and coach change sets (user sets pass through unchanged): a moved block keeps its
    /// length, and a new block for an existing task spans the task's full length, unless the op carries
    /// `resizeAllowed` (the owner asked for that length).
    public static func enforce(_ cs: ChangeSet, tasks: [TaskItem]) -> ChangeSet {
        guard cs.source != .user else { return cs }
        let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = cs
        out.ops = cs.ops.map { op in
            guard op.resizeAllowed != true, var after = op.after else { return op }
            var op = op
            switch op.kind {
            case .move, .edit:
                guard let before = op.before, before.end > before.start else { return op }
                after.end = after.start.addingTimeInterval(before.duration)
            case .add:
                guard !after.kind.isReservation, let id = after.taskId, let task = byId[id] else { return op }
                let part = task.subtasks.first { $0.id == after.subtaskId }
                let need = Double(part?.estimateMinutes ?? required(for: task)) * 60
                guard need > 0, after.duration < need else { return op }
                after.end = after.start.addingTimeInterval(need)
            case .remove:
                return op
            }
            op.after = after
            return op
        }
        return out
    }
}
