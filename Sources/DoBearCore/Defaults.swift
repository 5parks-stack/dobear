import Foundation

/// What a brand-new user starts with, in one reviewed place. Nothing here is anyone's personal setup: each value is a
/// neutral starting point that the user can change in Settings or during setup.
public enum Defaults {
    public static let showFocusScore = false
    public static let morningBriefing = false
    public static let reminderWording = ReminderWording.off
    public static let meals = [MealBreak(title: "Lunch", minute: 780, minutes: 45), MealBreak(title: "Dinner", minute: 1200, minutes: 45)]
    public static let freezeMinutes = 0
    public static let appointmentPadding = 10
    public static let alertsPerDay = 9
    /// The calendar DoBear creates for blocks when the user hasn't picked one (Settings › Calendars › Write blocks to).
    /// Blocks never go into a personal or shared calendar unless the user chooses it.
    public static let calendarName = "DoBear"

    public static let focusStart = 9 * 60
    public static let focusEnd = 12 * 60
    public static let focusMode = FocusHoursMode.automatic
    public static let workStyle = WorkStyle.mix
    public static let energyAware = true
    public static let planningAnswered = false
    /// Learned focus hours are off (owner decision Q13): the planner uses only the focus hours the user sets.
    /// `FocusHours.learned` is kept for later; no planning path reads it while this is false.
    public static let learnFocusHours = false
    /// Learned durations are off (owner decision Q10): estimates never change by themselves and no estimate
    /// suggestions are shown. `EstimateHistory` is kept for later; nothing calls it while this is false.
    public static let learnEstimates = false
    /// Tasks stay whole unless the user agrees to split one, or turns on "Split long tasks automatically" (Q9).
    public static let splitLongTasks = false
    /// Parts of a split task: at least this long (minutes), at most `maxPartsPerDay` a day, and two parts when asked per task.
    public static let minPartMinutes = 25
    public static let maxPartsPerDay = 2
    /// "Mixed" splits work longer than this over different days; "Finish one thing first" books it in one go.
    public static let longTaskMinutes = 240
    /// "Place outside work hours" offers evening slots from the end of work until 21:00 (Q5).
    public static let eveningEndMinute = 21 * 60
    /// The first week setup drafts (Q1): "Half pace" books this share of the hours asked for, and at most this share of the
    /// free time; "Full plan" books every hour.
    public static let easeInShare = 0.5
    /// Goals stay comfortable up to this share of the free time; setup suggests no extra hours beyond it.
    public static let comfortableShare = 0.6
    /// "Later" sessions, such as workouts, aim for this hour at the latest.
    public static let laterHour = 18

    /// Work hours: 09:00–18:00.
    public static let workStartMinute = 9 * 60
    public static let workEndMinute = 18 * 60

    /// Monday–Friday, used when no locale is known (tests, previews).
    public static let workDays: Set<Int> = [2, 3, 4, 5, 6]

    /// A new user's working days: every day that isn't the weekend where they live, so a Friday–Saturday weekend
    /// gives Sunday–Thursday. Falls back to Monday–Friday if the calendar reports no weekend.
    public static func workDays(calendar: Calendar) -> Set<Int> {
        let start = calendar.startOfDay(for: Date())
        var days = Set<Int>()
        for i in 0..<7 {
            guard let d = calendar.date(byAdding: .day, value: i, to: start) else { continue }
            if !calendar.isDateInWeekend(d) { days.insert(calendar.component(.weekday, from: d)) }
        }
        return days.isEmpty || days.count == 7 ? workDays : days
    }

    /// Days change at midnight unless the user counts late hours for the day before (Settings › Work › After midnight).
    public static let lateHoursCountForPreviousDay = false

    /// Week shows all seven days until the user hides the days they don't work (Settings › General).
    public static let hideWeekends = false

    /// Time format and appearance follow the system until the user picks otherwise (Settings › General).
    public static let timeFormat = TimeFormat.Style.system

    /// DoBear's own colours until the user picks a theme or accent (Settings › General).
    public static let theme = AppTheme.doBear
    public static let accent = AppAccent.standard

    /// Weeks start on Monday unless the user picks Sunday (Settings › General).
    public static let weekStartsOnSunday = false

    // Also decided here, applied where the value is read:
    // - Reminders: new tasks go to the user's default Reminders list (`RemindersService.defaultListId()`).
    // - Quiet hours for nudges: outside the user's own work hours (`ProactiveSettings.quietHours(forWorkStart:end:)`).
    // - The AI's example letter is a neutral study/work/fitness season (`ManifestoWriter.sample`), never a real one.

    /// Settings for a store created on first launch.
    public static func newUserSettings(_ s: inout AppSettings, calendar: Calendar) {
        s.planner.workDays = workDays(calendar: calendar)
        s.planner.meals = meals
    }
}
