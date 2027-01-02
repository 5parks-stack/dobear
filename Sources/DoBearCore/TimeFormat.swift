import Foundation

/// Every clock time shown in the app. Follows Settings › General › Time format (System, 12-hour or 24-hour);
/// System uses the Mac's own setting and region. AM/PM symbols come from the locale.
public enum TimeFormat {
    public enum Style: Int, CaseIterable, Sendable {
        case system = 0, twelve = 1, twentyFour = 2
        public var label: String {
            switch self {
            case .system: "System"
            case .twelve: "12-hour"
            case .twentyFour: "24-hour"
            }
        }
    }
    /// UserDefaults key for the chosen style.
    public static let key = "timeFormat"

    public static var style: Style { styleOverride ?? Style(rawValue: UserDefaults.standard.integer(forKey: key)) ?? Defaults.timeFormat }
    /// Fixes the style in this process without touching the saved setting (tests).
    public static var styleOverride: Style?
    /// "Now" for Today/Tomorrow and for leaving out this year. The app's clock keeps it in step; nil means the real time.
    public static var nowOverride: Date?

    /// Makes every system date formatter in the app (notifications, menus, `formatted(...)`) follow the choice too,
    /// using the ICU overrides macOS itself reads. System removes them. Call at launch and when the setting changes.
    public static func apply() {
        let d = UserDefaults.standard
        d.removeObject(forKey: "AppleICUForce24HourTime")
        d.removeObject(forKey: "AppleICUForce12HourTime")
        switch style {
        case .system: break
        case .twelve: d.set(true, forKey: "AppleICUForce12HourTime")
        case .twentyFour: d.set(true, forKey: "AppleICUForce24HourTime")
        }
    }

    /// True when times read 14:00 rather than 2:00 PM.
    public static var uses24Hour: Bool {
        switch style {
        case .twelve: return false
        case .twentyFour: return true
        case .system:
            let pattern = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: .autoupdatingCurrent) ?? "h a"
            return !pattern.contains("h") && !pattern.contains("K")
        }
    }

    private static var am: String { Locale.autoupdatingCurrent.calendar.amSymbol }
    private static var pm: String { Locale.autoupdatingCurrent.calendar.pmSymbol }

    /// Hour (0...23) and minute of `date` in the current calendar.
    private static func parts(_ date: Date, in calendar: Calendar = AppCalendar.current) -> (Int, Int) {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return (c.hour ?? 0, c.minute ?? 0)
    }

    /// The app's duration wording for minutes shown to people: "45 min", "6 h", "6 h 5 min".
    public static func duration(minutes: Int) -> String {
        let m = max(0, minutes)
        if m < 60 { return "\(m) min" }
        return m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min"
    }

    /// The same wording for an amount held in hours: 1.5 is "1 h 30 min", nothing is "0 h".
    public static func duration(hours: Double) -> String {
        guard hours.isFinite else { return "0 h" }
        let minutes = Int((max(0, hours) * 60).rounded())
        return minutes == 0 ? "0 h" : duration(minutes: minutes)
    }

    /// Keeps "3 h 40 min" on one line where text wraps.
    public static func unbroken(_ text: String) -> String {
        text.replacingOccurrences(of: #"(\d) (h|min)\b"#, with: "$1\u{00A0}$2", options: .regularExpression)
            .replacingOccurrences(of: #"h (\d+\u{00A0}min)"#, with: "h\u{00A0}$1", options: .regularExpression)
    }

    /// Progress against a plan: "2 h of 4 h", or "2 h done, 1 h more than planned" once the plan is passed.
    public static func progress(doneHours: Double, plannedHours: Double) -> String {
        let done = Int((max(0, doneHours) * 60).rounded()), planned = Int((max(0, plannedHours) * 60).rounded())
        guard done > planned else { return "\(duration(hours: doneHours)) of \(duration(hours: plannedHours))" }
        return "\(duration(minutes: done)) done · \(duration(minutes: done - planned)) more than planned"
    }

    // MARK: Dates: day first, no comma, and the year only when it isn't this year.

    private static func style(_ s: Date.FormatStyle, _ calendar: Calendar) -> Date.FormatStyle {
        var s = s
        s.calendar = calendar
        s.timeZone = calendar.timeZone
        // A bare calendar has a nameless locale, whose "Friday" is "Fri": app copy is English, so use that.
        if let locale = calendar.locale { s.locale = locale.identifier.isEmpty ? Locale(identifier: "en_GB") : locale }
        return s
    }
    private static func part(_ date: Date, _ s: Date.FormatStyle, _ calendar: Calendar) -> String { date.formatted(style(s, calendar)) }
    private static func yearSuffix(_ date: Date, _ now: Date?, _ calendar: Calendar) -> String {
        let year = calendar.component(.year, from: date)
        return year == calendar.component(.year, from: now ?? nowOverride ?? Date()) ? "" : " \(year)"
    }

    /// "Wed" or "Wednesday".
    public static func weekday(_ date: Date, wide: Bool = false, calendar: Calendar = AppCalendar.current) -> String {
        part(date, .dateTime.weekday(wide ? .wide : .abbreviated), calendar)
    }

    /// "23 Dec", or "23 Dec 2025" in another year.
    public static func date(_ date: Date, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        "\(calendar.component(.day, from: date)) " + part(date, .dateTime.month(.abbreviated), calendar) + yearSuffix(date, now, calendar)
    }

    /// "23 December", or with the year when asked (letters and seasons).
    public static func longDate(_ date: Date, year: Bool = false, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        "\(calendar.component(.day, from: date)) " + part(date, .dateTime.month(.wide), calendar)
            + (year ? " \(calendar.component(.year, from: date))" : yearSuffix(date, now, calendar))
    }

    /// "Wed 23 Dec", always with the date.
    public static func weekdayDate(_ date: Date, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        weekday(date, calendar: calendar) + " " + self.date(date, now: now, calendar: calendar)
    }

    /// "Wednesday 23 December", for page headings.
    public static func longDay(_ date: Date, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        weekday(date, wide: true, calendar: calendar) + " " + longDate(date, now: now, calendar: calendar)
    }

    /// "Today", "Tomorrow", "Yesterday" or "Wed 23 Dec".
    public static func day(_ date: Date, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        relativeDay(date, now: now, calendar: calendar) ?? weekdayDate(date, now: now, calendar: calendar)
    }

    /// "Today 15:00", "Wed 15:00" in the coming week, or "Wed 23 Dec 15:00".
    public static func dayTime(_ date: Date, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        nearDay(date, now: now, calendar: calendar) + " " + time(date, calendar: calendar)
    }

    /// The same inside a sentence: "today at 15:00", "Wed at 15:00".
    public static func dayAtTime(_ date: Date, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        (relativeDay(date, now: now, calendar: calendar)?.lowercased() ?? nearDay(date, now: now, calendar: calendar))
            + " at " + time(date, calendar: calendar)
    }

    /// "14–20 Dec" or "28 Dec – 3 Jan 2027". `end` is the last day shown.
    public static func dateRange(_ start: Date, _ end: Date, now: Date? = nil, calendar: Calendar = AppCalendar.current) -> String {
        calendar.isDate(start, equalTo: end, toGranularity: .month)
            ? "\(calendar.component(.day, from: start))–" + date(end, now: now, calendar: calendar)
            : date(start, now: now, calendar: calendar) + " – " + date(end, now: now, calendar: calendar)
    }

    private static func daysAway(_ date: Date, _ now: Date?, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: now ?? nowOverride ?? Date()), to: calendar.startOfDay(for: date)).day ?? 0
    }
    private static func relativeDay(_ date: Date, now: Date?, calendar: Calendar) -> String? {
        switch daysAway(date, now, calendar) {
        case 0: "Today"
        case 1: "Tomorrow"
        case -1: "Yesterday"
        default: nil
        }
    }
    private static func nearDay(_ date: Date, now: Date?, calendar: Calendar) -> String {
        relativeDay(date, now: now, calendar: calendar)
            ?? ((2...6).contains(daysAway(date, now, calendar)) ? weekday(date, calendar: calendar) : weekdayDate(date, now: now, calendar: calendar))
    }

    /// "2:30 PM" or "14:30".
    public static func time(_ date: Date, calendar: Calendar = AppCalendar.current) -> String {
        let (h, m) = parts(date, in: calendar)
        return clock(hour: h, minute: m, meridiem: true)
    }

    /// "2:30–3:00 PM", "11:30 AM – 12:30 PM" or "14:30–15:00".
    public static func range(_ start: Date, _ end: Date, calendar: Calendar = AppCalendar.current) -> String {
        let (h1, m1) = parts(start, in: calendar), (h2, m2) = parts(end, in: calendar)
        if uses24Hour { return clock(hour: h1, minute: m1, meridiem: false) + "–" + clock(hour: h2, minute: m2, meridiem: false) }
        let sameHalf = (h1 < 12) == (h2 < 12)
        return clock(hour: h1, minute: m1, meridiem: !sameHalf) + (sameHalf ? "–" : " – ") + clock(hour: h2, minute: m2, meridiem: true)
    }

    /// Tight tiles: "9–10:30" (12-hour, whole hours drop ":00") or "9–10:30" / "14–15:30" (24-hour).
    public static func compact(_ start: Date, _ end: Date) -> String {
        func t(_ d: Date) -> String {
            let (h, m) = parts(d)
            let hour = uses24Hour ? h : (h % 12 == 0 ? 12 : h % 12)
            return m == 0 ? "\(hour)" : String(format: "%d:%02d", hour, m)
        }
        return t(start) + "–" + t(end)
    }

    /// Hour-grid label: "Noon", "3 PM", "12 AM" or "15:00", "00:00". `hour` may run past 23 (next day).
    public static func hourLabel(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        if uses24Hour { return String(format: "%02d:00", h) }
        if h == 12 { return "Noon" }
        return "\(h % 12 == 0 ? 12 : h % 12) \(h < 12 ? am : pm)"
    }

    /// Short axis label: "9 AM", "3 PM" or "09", "15".
    public static func shortHour(_ hour: Int) -> String {
        let h = ((hour % 24) + 24) % 24
        if uses24Hour { return String(format: "%02d", h) }
        return "\(h % 12 == 0 ? 12 : h % 12) \(h < 12 ? am : pm)"
    }

    /// Whole hours as a range: "09:00–11:00" or "9:00–11:00 AM".
    public static func hourRange(_ start: Int, _ end: Int) -> String {
        let a = ((start % 24) + 24) % 24, b = ((end % 24) + 24) % 24
        if uses24Hour { return clock(hour: a, minute: 0, meridiem: false) + "–" + clock(hour: b, minute: 0, meridiem: false) }
        let sameHalf = (a < 12) == (b < 12)
        return clock(hour: a, minute: 0, meridiem: !sameHalf) + (sameHalf ? "–" : " – ") + clock(hour: b, minute: 0, meridiem: true)
    }

    /// A minute of the day (0..<1440): "2:00 AM" or "02:00".
    public static func minuteLabel(_ minute: Int) -> String {
        let m = ((minute % 1440) + 1440) % 1440
        return clock(hour: m / 60, minute: m % 60, meridiem: true)
    }

    private static func clock(hour h: Int, minute m: Int, meridiem: Bool) -> String {
        if uses24Hour { return String(format: "%02d:%02d", h, m) }
        let base = String(format: "%d:%02d", h % 12 == 0 ? 12 : h % 12, m)
        return meridiem ? base + " " + (h < 12 ? am : pm) : base
    }
}
