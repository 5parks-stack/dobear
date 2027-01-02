import DoBearCore
import DoBearPlanner
import Foundation

/// Rules only Coach can follow ("the first task is always brush my teeth"). The planner keeps to the ones with times.
public enum CoachRules {
  /// Every rule in the owner's words: the ones typed in Settings and the ones Coach was asked to remember.
  public static func all(_ s: AppSettings) -> [String] { typed(s) + (s.planner.savedRules ?? []).map(\.text) }

  /// True when a plan made without Coach would leave out a rule.
  public static func needCoach(_ s: AppSettings) -> Bool {
    !typed(s).isEmpty || s.planner.savedRules?.contains { !$0.hasTimes } == true
  }

  private static func typed(_ s: AppSettings) -> [String] {
    (s.ai.coachRules ?? "").split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
  }

  /// The habits a rule names.
  static func habits(_ habits: [Habit], in rules: [String]) -> [Habit] {
    let said = rules.map(OwnerWords.stems)
    return habits.filter { h in
      let title = OwnerWords.stems(h.title)
      return !h.isDeleted && !h.archived && !title.isEmpty && said.contains { title.isSubset(of: $0) }
    }
  }

  /// A habit's task is made on its own day. When a rule names the habit and the message plans a later day or the week,
  /// the tasks for those days are needed now.
  public static func habitTasks(for words: String, data: AppData, now: Date, calendar cal: Calendar) -> [TaskItem] {
    let named = habits(data.habits ?? [], in: all(data.settings))
    guard !named.isEmpty, ChatIntent.wantsChanges(words) else { return [] }
    let today = cal.startOfDay(for: now)
    let days: [Date] = if let day = OwnerWords.day(in: words, now: now, calendar: cal) { [day] }
      else if words.localizedCaseInsensitiveContains("week") { (1...6).compactMap { cal.date(byAdding: .day, value: $0, to: today) } }
      else { [] }
    var tasks = data.tasks
    for day in days where day > today {
      tasks += HabitTasks.plan(habits: named.filter { $0.schedule != .timesPerWeek }, tasks: tasks, today: day, calendar: cal, now: now,
                               restDays: data.settings.planner.restDays)
    }
    return Array(tasks.dropFirst(data.tasks.count))
  }
}
