import DoBearCore
import DoBearPlanner
import Foundation

/// One row of the Coach page's Suggestions list: a rule nudge, a planner step, or both when they are about the same
/// thing. The words are short facts built from the records, never a sentence.
public struct CoachSuggestion: Identifiable {
  public let id: String
  public let weight: Int
  public let title: String
  public let detail: String
  /// The user's own if/then plan for this kind of slip.
  public let plan: String?
  public let nudge: Nudge?
  public let step: InsightStats.Recommendation?
  public let taskID: UUID?
  public let blockID: UUID?
  public let goalID: UUID?

  /// Both lists as one, most urgent first. A step about a task or goal a nudge already covers joins that row.
  public static func merge(
    nudges: [Nudge], steps: [InsightStats.Recommendation], context c: NudgeContext, dismissed: Set<String> = [],
    limit: Int = CoachSuggestionCap.limit
  ) -> [CoachSuggestion] {
    var used = Set<Int>()
    var rows = nudges.map { n in
      let i = steps.indices.first { !used.contains($0) && covers(n, steps[$0]) }
      if let i { used.insert(i) }
      return row(n, step: i.map { steps[$0] }, c)
    }
    for (i, step) in steps.enumerated() where !used.contains(i) {
      let row = row(step, index: i, c)
      if !dismissed.contains(row.id) { rows.append(row) }
    }
    // What is late or about to start comes before advice about the rest of the week. Then by weight; equal weights keep
    // nudges first, in their own order.
    let ranked = rows.enumerated().sorted { a, b in
      let (now, then) = (a.element.isPressing, b.element.isPressing)
      if now != then { return now }
      return a.element.weight == b.element.weight ? a.offset < b.offset : a.element.weight > b.element.weight
    }
    return ranked.prefix(limit).map(\.element)
  }

  private var isPressing: Bool {
    switch nudge?.kind {
    case .missedBlock, .lateStart, .overrunBlock, .overdueTask, .untouchedTopThing, .meetingWithoutPrep: true
    default: false
    }
  }

  private static func covers(_ n: Nudge, _ step: InsightStats.Recommendation) -> Bool {
    if let id = n.taskID, (step.changeSet?.ops ?? []).contains(where: { ($0.after ?? $0.before)?.taskId == id }) { return true }
    return n.kind == .goalBehind && step.kind == .schedule && n.goalID != nil && step.goalId == n.goalID
  }

  // MARK: Words

  private static func row(_ n: Nudge, step: InsightStats.Recommendation?, _ c: NudgeContext) -> CoachSuggestion {
    let task = n.taskID.flatMap { id in c.data.tasks.first { $0.id == id } }
    let block = n.blockID.flatMap { id in c.data.blocks.first { $0.id == id } }
    let need = task.map { BlockLength.required(for: $0) } ?? block?.minutes
    let length = need.flatMap { $0 > 0 ? TimeFormat.duration(minutes: $0) : nil }
    let slot = n.slot.map { free($0.start, c) }
    let name = task?.title ?? block?.title ?? n.title
    var title = name
    var facts: [String?]
    switch n.kind {
    case .missedBlock: facts = [block.map { "Planned for " + TimeFormat.time($0.start) }, "Not ticked off", slot]
    case .lateStart: facts = [block.map { "Planned for " + TimeFormat.time($0.start) }, length]
    case .overrunBlock: facts = [block.map { TimeFormat.duration(minutes: max(1, Int(c.now.timeIntervalSince($0.end) / 60))) + " over" }]
    case .overdueTask: facts = ["Overdue", length, slot]
    case .untouchedTopThing: facts = ["Top Thing", length, slot]
    case .repeatedReschedules:
      let moves = c.data.blocks.filter { !$0.isDeleted && $0.taskId == n.taskID }.compactMap(\.moveCount).max() ?? 0
      facts = [moves >= 3 ? "Moved \(moves) times" : "Missed several times", length]
    case .goalBehind:
      title = c.data.goals.first { $0.id == n.goalID }?.title ?? n.title
      facts = [n.goalID.flatMap { c.trajectories[$0] }.flatMap(behind) ?? "Behind plan", slot]
    case .meetingWithoutPrep:
      title = n.title
      facts = [c.events.first { n.fact.eventIDs.contains($0.id) }.map { "Starts at " + TimeFormat.time($0.start) }]
    case .missedHabit:
      title = c.data.habits?.first { $0.id == n.habitID }?.title ?? n.title
      facts = ["Missed yesterday"]
    case .noDailySync:
      title = "Daily review"
      facts = ["Not done yet"]
    case .lightDay:
      title = n.title
      facts = [n.detail.hasSuffix(".") ? String(n.detail.dropLast()) : n.detail]
    case .overbookedDay, .streakRisk, .ifThenPlan:
      title = n.title
      facts = []
    }
    let plan = n.detail.range(of: "Your plan: ").map { String(n.detail[$0.lowerBound...]) }
    return .init(id: n.id, weight: n.weight, title: title, detail: line(facts), plan: plan, nudge: n, step: step,
                 taskID: n.taskID, blockID: n.blockID, goalID: n.goalID ?? task?.goalId ?? block?.goalId)
  }

  private static func row(_ step: InsightStats.Recommendation, index: Int, _ c: NudgeContext) -> CoachSuggestion {
    let ops = step.changeSet?.ops ?? []
    let first = ops.first.flatMap { $0.after ?? $0.before }
    let length = first.map { TimeFormat.duration(minutes: $0.minutes) }
    let slot = first.map { free($0.start, c) }
    var title = first?.title ?? step.title
    let facts: [String?]
    switch step.kind {
    case .schedule:
      let due = c.data.tasks.first { $0.id == first?.taskId }?.dueDate
      let behind = step.goalId.flatMap { c.trajectories[$0] }.flatMap(behind)
      facts = [due.map { $0 < c.now } == true ? "Overdue" : behind, length, slot]
    case .move:
      title = step.title
      facts = [first.map { $0.title + " to " + when($0.start, c) }]
    case .split:
      let moves = first?.moveCount ?? 0
      facts = [moves > 0 ? "Moved \(moves) times" : nil, slot]
    case .protect:
      title = step.title
      facts = ["Best focus hours", "\(ops.count) \(ops.count == 1 ? "day" : "days")"]
    case .rest:
      title = first?.title ?? step.title
      facts = first == nil ? ["Work hours are full"] : ["Draining", length, slot]
    }
    let subject = first?.taskId ?? step.goalId
    let day = c.calendar.startOfDay(for: c.now)
    let id = "step.\(step.kind).\(subject?.uuidString ?? step.title).\(Int(day.timeIntervalSince1970))"
    return .init(id: id, weight: CoachSuggestionCap.weight(kind: step.kind, index: index), title: title, detail: line(facts),
                 plan: nil, nudge: nil, step: step, taskID: first?.taskId, blockID: ops.first?.before?.id, goalID: step.goalId)
  }

  private static func line(_ facts: [String?]) -> String { facts.compactMap { $0 }.joined(separator: ", ") }

  /// "12% behind plan"; nil when the numbers don't show a gap.
  private static func behind(_ t: Trajectory) -> String? {
    Analytics.behindText(progress: t.progressFraction, expected: t.expectedFraction)
  }

  private static func when(_ d: Date, _ c: NudgeContext) -> String {
    let day = c.calendar.isDate(d, inSameDayAs: c.now) ? "" : TimeFormat.weekday(d) + " "
    return day + TimeFormat.time(d)
  }
  /// "free at 17:15" today, "free Thu 10:00" on another day.
  private static func free(_ d: Date, _ c: NudgeContext) -> String {
    (c.calendar.isDate(d, inSameDayAs: c.now) ? "free at " : "free ") + when(d, c)
  }
}
