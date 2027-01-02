import Foundation

extension TimeCredit {
    /// Focus time in a period, in hours: the one figure behind every "Focus" total.
    /// - Counts: finished sessions really run, by their work time (`workSeconds`). A session that crosses the edge of the
    ///   period counts by the share inside it. Where two sessions overlap, the overlap counts once.
    /// - Leaves out: pauses, Pomodoro breaks, deleted sessions, and time credited by ticking (`credited`).
    /// - `now` also counts a session still running, up to that moment.
    public static func focusHours(_ sessions: [FocusSession], in period: DateInterval? = nil, now: Date? = nil) -> Double {
        var seconds = 0.0
        forEachFocusSpan(sessions, in: period, now: now) { _, from, to, work, duration in
            seconds += work * to.timeIntervalSince(from) / duration
        }
        return seconds / 3600
    }

    /// Report each uncovered interval with work and duration for the original, unclipped session.
    package static func forEachFocusSpan(_ sessions: [FocusSession], in period: DateInterval? = nil, now: Date? = nil,
                                         _ visit: (FocusSession, Date, Date, Double, Double) -> Void) {
        var covered = Date.distantPast
        for s in sessions.sorted(by: { ($0.start, $0.end ?? .distantFuture, $0.id.uuidString) < ($1.start, $1.end ?? .distantFuture, $1.id.uuidString) }) {
            let work = workSeconds(s, now: now)
            guard work > 0, let end = s.end ?? now else { continue }
            let from = max(s.start, covered, period?.start ?? .distantPast), to = min(end, period?.end ?? .distantFuture)
            covered = max(covered, end)
            if to > from { visit(s, from, to, work, end.timeIntervalSince(s.start)) }
        }
    }
}
