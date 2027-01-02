import Foundation

/// A due date, a habit tick or a rest day is a calendar day, saved as that day's midnight. After a flight the same moment
/// falls on the day before (or partway through a day), so due dates slipped and habit ticks went missing. When the Mac's
/// time zone changes, whole days keep their date in the new one. Anything with a time of its own stays the same moment.
extension AppData {
    /// Moves whole days written in `from` to the same dates in `to`.
    public mutating func moveDays(from: TimeZone, to: TimeZone) {
        guard from.identifier != to.identifier else { return }
        var old = Calendar(identifier: .gregorian), new = old
        old.timeZone = from; new.timeZone = to
        func moved(_ date: Date) -> Date {
            guard old.startOfDay(for: date) == date else { return date }
            // Noon exists on every date, even where clocks skip midnight.
            var day = old.dateComponents([.era, .year, .month, .day], from: date.addingTimeInterval(6 * 3600))
            day.hour = 12
            return new.date(from: day).map(new.startOfDay) ?? date
        }
        func moved(_ date: Date?) -> Date? { date.map { moved($0) } }
        func moved(_ days: Set<Date>?) -> Set<Date>? { days.map { Set($0.map { moved($0) }) } }

        for i in seasons.indices { seasons[i].start = moved(seasons[i].start); seasons[i].end = moved(seasons[i].end) }
        for i in goals.indices {
            goals[i].startDate = moved(goals[i].startDate); goals[i].endDate = moved(goals[i].endDate)
            goals[i].resultDue = moved(goals[i].resultDue)
            if let r = goals[i].result { goals[i].result?.date = moved(r.date) }
        }
        for i in milestones.indices { milestones[i].dueDate = moved(milestones[i].dueDate) }
        for i in tasks.indices {
            let edits = tasks[i].reminderFieldEdits   // not an edit to send to Reminders
            tasks[i].dueDate = moved(tasks[i].dueDate)
            tasks[i].reminderFieldEdits = edits
            tasks[i].topThingDay = moved(tasks[i].topThingDay); tasks[i].waitingUntil = moved(tasks[i].waitingUntil)
            if var base = tasks[i].reminderSyncBase {
                base.local.dueDate = moved(base.local.dueDate); base.remote.dueDate = moved(base.remote.dueDate)
                tasks[i].reminderSyncBase = base
            }
        }
        for i in blocks.indices { blocks[i].seriesDay = moved(blocks[i].seriesDay) }
        habits = habits.map { $0.map { h in
            var h = h
            h.completions = Dictionary(h.completions.map { (moved($0.key), $0.value) }, uniquingKeysWith: max)
            h.skips = moved(h.skips) ?? []
            return h
        } }
        goalLog = goalLog.map { $0.map { e in var e = e; e.date = moved(e.date); return e } }
        protectedRules = protectedRules.map { $0.map { r in
            var r = r
            r.startDay = moved(r.startDay); r.skippedDays = moved(r.skippedDays)
            return r
        } }
        settings.planner.restDays = moved(settings.planner.restDays)
        missedReviewedThrough = moved(missedReviewedThrough)
    }

    /// Brings whole days into the Mac's time zone. True when any had to move.
    mutating func followTimeZone(_ now: TimeZone = AppCalendar.current.timeZone) -> Bool {
        guard dayZone != now.identifier else { return false }
        let old = dayZone.flatMap(TimeZone.init(identifier:))
        dayZone = now.identifier
        guard let old else { return false }   // saved before DoBear noted it: taken as this one
        moveDays(from: old, to: now)
        return true
    }
}
