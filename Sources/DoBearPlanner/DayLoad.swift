import Foundation
import DoBearCore

/// One day's work hours in minutes. Every minute is in exactly one part, so the parts always add up:
///
///     work hours = taken (meetings, holds, meals) + open
///     open       = done + planned + passed + free
///
/// Overlaps count once: taken time wins, then done, then planned. `passed` is open time that went by with nothing in it,
/// so `free` is always time that can still be used. Today, the calendar's day bars, the menu bar, the Top Thing
/// suggestion and the Coach all read these figures.
public struct DayLoad: Equatable, Sendable {
    public private(set) var open = 0, done = 0, planned = 0, passed = 0
    public var free: Int { open - done - planned - passed }
    /// No work hours that day (a weekend, a rest day): there is no free time to count, so screens say "Day off".
    public private(set) var isDayOff = true
    /// Room for a suggestion: the free time left, or no limit on a day off and once the work day has ended.
    public var roomForWork: Int { isDayOff || ended ? 24 * 60 : free }
    private var ended = false
    /// The free time itself, in order; `free` is its total.
    public private(set) var gaps: [DateInterval] = []

    /// `work` is the day's work window (nil on a day off, which has no free time); `events` and `meals` are the busy time
    /// inside it. `now` splits today into passed and free; leave it out to count the whole day.
    public init(work: DateInterval?, blocks: [Block], events: [ExternalEvent], meals: [DateInterval] = [], now: Date? = nil) {
        guard let work, work.duration > 0 else { return }
        isDayOff = false
        ended = now.map { $0 >= work.end } ?? false
        func spans(_ list: [DateInterval]) -> [DateInterval] { Figures.union(list.filter { $0.duration > 0 }.compactMap { $0.intersection(with: work) }) }
        func span(_ b: Block) -> DateInterval { DateInterval(start: b.start, end: max(b.start, b.end)) }
        func outside(_ list: [DateInterval], _ cover: [DateInterval]) -> [DateInterval] { list.flatMap { Figures.pieces(of: $0, outside: cover) }.filter { $0.duration > 0 } }
        func minutes(_ list: [DateInterval]) -> Int { Int((list.reduce(0) { $0 + $1.duration } / 60).rounded()) }
        let live = blocks.filter { !$0.isDeleted }
        // Holds are taken time, like meetings, not planned work.
        let taken = spans(live.filter { $0.kind == .hold }.map(span) + meals
            + events.filter { $0.occupiesTime && $0.end > $0.start }.map { DateInterval(start: $0.start, end: $0.end) })
        let finished = outside(spans(live.filter { $0.kind != .hold && $0.completedAt != nil }.map(span)), taken)
        var cover = Figures.union(taken + finished)
        let booked = outside(spans(live.filter { $0.kind != .hold && $0.completedAt == nil }.map(span)), cover)
        cover = Figures.union(cover + booked)
        let rest = Figures.pieces(of: work, outside: cover)
        gaps = rest.compactMap { gap in
            guard let now, now > gap.start else { return gap }
            return now < gap.end ? DateInterval(start: now, end: gap.end) : nil
        }.filter { $0.duration > 0 }
        // The last part takes what is left, so rounding never breaks the sum.
        open = max(0, minutes([work]) - minutes(taken))
        done = min(open, minutes(finished))
        planned = min(open - done, minutes(booked))
        let left = min(open - done - planned, minutes(gaps))
        passed = now == nil ? 0 : open - done - planned - left
    }

    /// The day `day` under these settings: the one way every screen and the Coach work out free time.
    public init(day: Date, now: Date?, preferences: PlannerPreferences, blocks: [Block], events: [ExternalEvent], calendar: Calendar) {
        let start = calendar.startOfDay(for: day)
        let window = preferences.hours(on: start, calendar: calendar).window(on: start, calendar: calendar)
        let busy = events.compactMap(preferences.planningEvent)
        self.init(work: preferences.isWorking(start, calendar: calendar) ? window : nil, blocks: blocks, events: busy,
                  meals: preferences.protectedMeals(in: window, calendar: calendar, events: events, blocks: blocks).map(\.1), now: now)
    }
}
