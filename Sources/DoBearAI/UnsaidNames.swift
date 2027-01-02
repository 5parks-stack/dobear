import DoBearCore
import Foundation

/// Private names, and habits that aren't shared, must not leave in text the app wrote: earlier replies, proposal
/// lines, Coach notes and refusals. Judged when sending, so something made private later is covered.
enum UnsaidNames {
  static func of(_ d: AppData, events: [ExternalEvent], habitsShared: Bool, previous: [UUID: Set<String>] = [:],
                 excludedGoals: Set<UUID> = [], tasksOff: Bool = false, goalsOff: Bool = false) -> [String] {
    let ai = d.settings.ai
    let goals = Set(d.goals.filter(\.isPrivate).map(\.id)).union(ai.privateGoalIds).union(excludedGoals)
    let marks = Set(d.milestones.filter { goals.contains($0.goalId) }.map(\.id))
    let tags = Set(ai.privateTags.map { $0.lowercased() })
    let tasks = d.tasks.filter { t in
      tasksOff || t.isPrivate || t.goalId.map(goals.contains) == true || t.milestoneId.map(marks.contains) == true
        || !tags.isDisjoint(with: t.tags.map { $0.lowercased() }) || !habitsShared && t.habitId != nil
    }
    let ids = Set(tasks.map(\.id))
    var names = tasks.map(\.title) + tasks.flatMap { $0.subtasks.map(\.title) }
    let hiddenGoals = d.goals.filter { goalsOff || goals.contains($0.id) }
    let hiddenMarks = d.milestones.filter { goalsOff || marks.contains($0.id) }
    names += hiddenGoals.map(\.title)
    names += hiddenMarks.map(\.title)
    names += d.blocks.filter { $0.taskId.map(ids.contains) == true || $0.goalId.map(goals.contains) == true }.map(\.title)
    let hiddenHabits = (d.habits ?? []).filter { !habitsShared || $0.goalId.map(goals.contains) == true }
    names += hiddenHabits.map(\.title)
    for id in ids.union(hiddenGoals.map(\.id)).union(hiddenMarks.map(\.id)).union(hiddenHabits.map(\.id)) {
      if let aliases = previous[id] { names += aliases }
    }
    names += events.filter { $0.isPrivate || ai.privateCalendarIds.contains($0.calendarId) }.map(\.title)
    // Longest first, so a name inside a longer one doesn't leave the rest of it behind.
    return Set(names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.count > 1 })
      .sorted { ($0.count, $0) > ($1.count, $1) }
  }

  /// `text` with each name gone; a proposal's lines about one become a count.
  static func hide(_ text: String, _ names: [String]) -> String {
    let mark = "\u{1}", other = "1 other change"
    var out = text
    for name in names {
      let whole = #"(?<![\p{L}\p{N}])"# + NSRegularExpression.escapedPattern(for: name) + #"(?![\p{L}\p{N}])"#
      out = out.replacingOccurrences(of: whole, with: mark, options: [.regularExpression, .caseInsensitive])
    }
    guard out.contains(mark) else { return text }
    if let start = out.range(of: "[Proposed: "), let end = out.range(of: ". ", options: .backwards), start.upperBound <= end.lowerBound {
      let lines = out[start.upperBound..<end.lowerBound].components(separatedBy: "; ")
      var kept = lines.filter { !$0.contains(mark) }
      let hidden = lines.count - kept.count
      if hidden > 0 { kept.append(hidden == 1 ? other : "\(hidden) other changes") }
      out.replaceSubrange(start.upperBound..<end.lowerBound, with: kept.joined(separator: "; "))
    }
    return out.replacingOccurrences(of: mark, with: other)
  }
}
