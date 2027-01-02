import Foundation
import DoBearCore

public enum CoachAction: String, CaseIterable, Sendable {
  case morning = "Morning briefing"
  case weekly = "Weekly summary"
  case daily = "Daily summary"
  case reminders = "Reminder wording"
  case week = "Plan week"

  public init?(skill: CoachSkill) {
    switch skill {
    case .weeklyReviewSummary, .reviewAdvice: self = .weekly
    case .dailyReviewSummary: self = .daily
    case .nudge: self = .reminders
    case .planWeek: self = .week
    default: return nil
    }
  }

  public func detail(_ ai: AISettings) -> String {
    let categories: [DataCategory] = self == .reminders || self == .morning ? [.goals, .tasks, .calendar] : DataCategory.allCases
    let shared = categories.compactMap { c -> String? in
      let level = ai.level(c)
      guard level != .off else { return nil }
      return c.displayName + " " + (c == .calendar && level == .basic ? "busy only" : level.rawValue)
    }
    return (shared + (ai.isLabelsOnly ? ["Labels only"] : []) + (self == .week ? ["Coach rules"] : [])
      + ([.weekly, .daily, .week].contains(self) ? ["Review answers"] : [])).joined(separator: " · ")
  }

  private func signature(_ ai: AISettings) -> String {
    [ai.provider.rawValue, ai.provider == .lmStudio ? ai.lmStudioBaseURL : "", detail(ai)].joined(separator: "|")
  }

  public func allowed(_ ai: AISettings) -> Bool {
    ai.enabled && ai.standingActions?[rawValue] == signature(ai)
  }

  public func set(_ on: Bool, in ai: inout AISettings) {
    var actions = ai.standingActions ?? [:]
    actions[rawValue] = on ? signature(ai) : nil
    ai.standingActions = actions
  }
}

/// A grant covers the categories and extent reviewed in a single conversation. Whether a message is a question or asks
/// for a change makes no difference: it shares nothing new, and every change waits for Keep.
public struct ConversationGrant {
  private var settings: AISettings?
  private var approved = Set<CoachScope.Share>()
  private var approvedWeek = false
  private var approvedAllGoals = false
  private var approvedGoals = Set<UUID>()
  private var earlier = false
  private var web = false
  public init() {}

  public func covers(_ scope: CoachScope, settings ai: AISettings) -> Bool {
    guard settings == ai, scope.shares.isSubset(of: approved), !scope.moreHistory || earlier, !scope.web || web,
          scope.range == .today || approvedWeek else { return false }
    if approvedAllGoals || scope.shares.isEmpty { return true }
    return scope.goalIDs?.isSubset(of: approvedGoals) == true
  }

  public mutating func record(_ scope: CoachScope, settings ai: AISettings) {
    if settings != ai { self = Self() }
    settings = ai
    approved.formUnion(scope.shares)
    approvedWeek = approvedWeek || scope.range == .week
    earlier = earlier || scope.moreHistory
    web = web || scope.web
    if let ids = scope.goalIDs { approvedGoals.formUnion(ids) } else { approvedAllGoals = true }
  }
}

public enum ReminderCopy {
  public static func permits(_ kind: NudgeKind, mode: ReminderWording) -> Bool {
    mode == .all || (mode == .reflective && [.goalBehind, .lightDay].contains(kind))
  }

  /// Only presentation can change. Preserve quantities and clock times, reject additional instructions.
  public static func verified(_ text: String, for nudge: Nudge) -> String? {
    func tokens(_ s: String) -> [String] {
      let re = try! NSRegularExpression(pattern: #"(?i)\b(?:\d+(?:[.:]\d+)*(?:\s?(?:am|pm|hours?|minutes?|mins?|h|m))?|today|tomorrow|tonight|yesterday|mon(?:day)?|tue(?:sday)?|wed(?:nesday)?|thu(?:rsday)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?)\b"#)
      return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { (s as NSString).substring(with: $0.range).lowercased() }
    }
    guard !text.isEmpty, text.count <= 240, tokens(text) == tokens(nudge.detail),
          text.range(of: #"(?i)\b(book|schedule|move|cancel|delete|skip|reschedule|start|stop|click|tap|open|dismiss|snooze|postpone|change|mark|complete|protect|replan|send)\b"#, options: .regularExpression) == nil
    else { return nil }
    return text
  }
}
