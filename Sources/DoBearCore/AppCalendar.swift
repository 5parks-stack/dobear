import Foundation

/// The one calendar every screen and rule uses: the system's time zone and locale, with the week start chosen in
/// Settings › General. `Calendar.current` is not used anywhere else (scripts/lint.sh checks), so a Sunday-start
/// or overnight-hours user sees the same weeks and the same "today" on every screen.
public enum AppCalendar {
    /// Settings key for the week start (1 = Sunday; anything else = Monday).
    public static let weekStartKey = "sundayStart"

    public static var current: Calendar {
        var c = counting(Calendar.autoupdatingCurrent)   // lint:ok the one place the system calendar is read
        c.firstWeekday = UserDefaults.standard.integer(forKey: weekStartKey) == 1 ? 1 : 2
        return c
    }

    /// A Mac may count years and months another way (Buddhist, Japanese, Hijri). DoBear's months, years and saved days
    /// are the ordinary ones everywhere, so a due date written on such a Mac is the same day in every other app.
    static func counting(_ system: Calendar) -> Calendar {
        guard system.identifier != .gregorian else { return system }
        var c = Calendar(identifier: .gregorian)
        c.locale = system.locale
        c.timeZone = system.timeZone
        return c
    }

    /// The planner settings "today" follows. The app's store keeps this current.
    public static var preferences = PlannerPreferences()

    /// Today's date as the planner sees it: with After midnight on, 01:00 still belongs to yesterday's work day.
    public static func today(now: Date = Date()) -> Date {
        preferences.anchorDay(containing: now, calendar: current)
    }
}

public extension FormatStyle where Self == Date.FormatStyle {
    /// `.dateTime` in DoBear's own calendar, so a heading names the month its days belong to.
    static var appDate: Date.FormatStyle {
        var s = Date.FormatStyle.dateTime
        s.calendar = AppCalendar.current
        return s
    }
}
