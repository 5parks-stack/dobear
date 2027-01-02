import DoBearCore
import Foundation

/// Everything the Coach can be asked for by name: type "/" in the chat. Words after a command go along with it.
enum CoachCommand: String, CaseIterable, Identifiable {
  case planToday = "plan-today", planTodayCoach = "plan-today-coach", planWeek = "plan-week", replan = "replan-today"
  case focus = "find-focus-time", changed = "whats-changed", goal = "break-down-goal", task = "break-down-task"
  case note = "tasks-from-note", review = "weekly-review"
  case missed = "what-i-missed", moveMissed = "reschedule-missed", restOfWeek = "replan-week"

  var id: Self { self }
  var name: String { "/" + rawValue }

  var title: String {
    switch self {
    case .planToday: "Plan today"
    case .planTodayCoach: "Plan today with Coach"
    case .planWeek: "Plan week with Coach"
    case .replan: "Replan today"
    case .focus: "Find focus time"
    case .changed: "What’s changed since you last looked"
    case .goal: "Break a goal into milestones"
    case .task: "Break a task into parts"
    case .note: "Turn a note into tasks"
    case .review: "Draft the weekly review"
    case .missed: "What I missed today"
    case .moveMissed: "Reschedule missed work"
    case .restOfWeek: "Replan the rest of the week"
    }
  }

  /// What the command starts. The four without one are handled by the chat itself.
  var capability: CoachCapability? {
    switch self {
    case .planToday, .planTodayCoach, .task: nil
    case .planWeek: .planWeek
    case .replan: .replanDay
    case .focus: .suggestFocus
    case .changed: .catchUp
    case .goal: .breakDownGoal
    case .note: .tasksFromNote
    case .review: .weeklyReview
    case .missed: .missedToday
    case .moveMissed: .moveMissed
    case .restOfWeek: .recoverWeek
    }
  }

  /// These ask which goal or task next.
  var picks: Bool { self == .goal || self == .task }

  /// What the message field holds, read as a command.
  enum Typed: Equatable {
    case message
    /// Still choosing; empty when nothing fits.
    case choosing([CoachCommand])
    /// A whole command, with whatever was written after it.
    case command(CoachCommand, String)
  }

  static func read(_ text: String) -> Typed {
    guard text.hasPrefix("/") else { return .message }
    let body = text.dropFirst()
    let word = body.prefix { !$0.isWhitespace }.lowercased()
    let rest = body.dropFirst(word.count)
    if !rest.isEmpty {
      guard let c = Self(rawValue: word) else { return word.isEmpty ? .choosing(allCases) : .message }
      return .command(c, rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    guard !word.isEmpty else { return .choosing(allCases) }
    let starts = allCases.filter { $0.rawValue.hasPrefix(word) }
    let others = allCases.filter { !starts.contains($0) && ($0.rawValue.contains(word) || $0.title.localizedCaseInsensitiveContains(word)) }
    return .choosing(starts + others)
  }
}
