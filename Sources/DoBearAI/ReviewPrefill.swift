import Foundation
import DoBearCore

/// Deterministic review pre-fills (no AI). Lives here so DoBearAITests can cover it.
public enum ReviewPrefill {
  /// Evening review: the day's Top Thing, when done, is the win.
  public static func win(tasks: [TaskItem], day: Date, calendar: Calendar) -> String? {
    tasks.first { t in
      !t.isDeleted && t.completedAt != nil
        && t.topThingDay.map { calendar.isDate($0, inSameDayAs: day) } == true
    }.map { "Win: \($0.title)" }
  }
}
