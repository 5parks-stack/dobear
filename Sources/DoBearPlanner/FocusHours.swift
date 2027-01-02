import Foundation
import DoBearCore

public enum FocusHours {
    /// Half-hour bins on the user's work clock. Count at least 15 active minutes per
    /// qualifying day and avoid counting the same work as both a session and a tick.
    public static func learned(preferences p: PlannerPreferences, sessions: [FocusSession],
                               blocks: [Block], tasks: [TaskItem], now: Date, calendar cal: Calendar) -> WorkHours? {
        let length = p.hours.effectiveEndMinute - p.hours.startMinute
        guard p.focusMode == .automatic, (120...1440).contains(length) else { return nil }
        let tags = Dictionary(tasks.compactMap { t in t.energy.map { (t.id, $0) } }, uniquingKeysWith: { first, _ in first })
        var days = [Date: [Double]](), minutes = [Date: Double](), linked = Set<UUID>()
        func record(_ start: Date, _ end: Date, _ task: UUID?, score: Int? = nil, paused: Double = 0) {
            guard start < end, end <= now else { return }
            let active = 1 - max(0, paused) / end.timeIntervalSince(start)
            guard active > 0 else { return }
            let tag = task.flatMap { tags[$0] }
            let weight = score.map { 0.5 + Double(max(0, min(100, $0))) / 100 }
                ?? (1 + 0.25 * (tag.map(EnergyReport.score) ?? 0))
            var day = cal.startOfDay(for: start)
            let parts = cal.dateComponents([.hour, .minute], from: start)
            var minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            if minute < p.hours.spillMinutes {
                minute += 1440
                day = cal.date(byAdding: .day, value: -1, to: day)!
            }
            guard p.isWorking(day, calendar: cal) else { return }
            let offset = minute - p.hours.startMinute
            let stop = min(Double(length), Double(offset) + end.timeIntervalSince(start) / 60)
            var cursor = Double(max(0, offset))
            guard cursor < stop else { return }
            var bins = days[day] ?? Array(repeating: 0.0, count: (length + 29) / 30)
            while cursor < stop {
                let index = Int(cursor) / 30
                let next = min(stop, Double((index + 1) * 30))
                bins[index] += (next - cursor) * active * weight
                minutes[day, default: 0] += (next - cursor) * active
                cursor = next
            }
            days[day] = bins
        }
        for s in sessions where !s.isDeleted && s.credited != true {
            guard let end = s.end, end <= now, end.timeIntervalSince(s.start) > s.pausedSeconds else { continue }
            record(s.start, end, s.taskId, score: s.score?.score, paused: s.pausedSeconds)
            if let id = s.blockId { linked.insert(id) }
        }
        for b in blocks where !b.isDeleted && !b.kind.isReservation && !linked.contains(b.id) {
            guard let tick = b.completedAt, tick <= now else { continue }
            record(b.start, b.end, b.taskId)
        }
        let evidence = minutes.filter { $0.value >= 15 }
        guard evidence.count >= 14 else { return nil }
        var totals = Array(repeating: 0.0, count: length / 30)
        for day in evidence.keys.sorted() {
            let bins = days[day]!
            for i in totals.indices { totals[i] += min(45, bins[i]) }
        }
        // Reward coverage with diminishing returns so sparse tails don't always win four hours.
        var best = 0.0, firstBin = 0.0, result: WorkHours?
        for width in 4...min(8, totals.count) {
            for i in 0...(totals.count - width) {
                let score = totals[i..<(i + width)].reduce(0, +) / sqrt(Double(width))
                guard score > best || (score == best && totals[i] > firstBin) else { continue }
                firstBin = totals[i]
                best = score
                let start = p.hours.startMinute + i * 30
                result = WorkHours(startMinute: start % 1440, endMinute: (start + width * 30) % 1440)
            }
        }
        return result
    }
}
