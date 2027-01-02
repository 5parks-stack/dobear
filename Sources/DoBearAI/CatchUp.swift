import DoBearCore
import DoBearPlanner
import Foundation

/// `catchUp`: the owner is behind and wants the plan sorted. The Coach only decides that; which missed work comes first,
/// what fits and what goes back to the list is Replan's job, so the answer is the same one the button gives.
enum CatchUp {
  /// The planner's view of everything booked, with what this reply already changes.
  static func plan(_ p: GatewayPreview, ops: [ChangeOp] = [], claimed: [DateInterval] = [], rules: [PlanRule]? = nil, restDays: Set<Date>? = nil) -> ChangeSet {
    var prefs = p.planner
    if let rules { prefs.savedRules = rules }
    if let restDays { prefs.restDays = restDays }
    let replaced = Set(ops.compactMap { $0.before?.id })
    var blocks = p.blocks.filter { !replaced.contains($0.id) }
    for set in p.waiting { blocks = set.applied(to: blocks) }
    blocks += (ops.compactMap(\.after).map { DateInterval(start: $0.start, end: $0.end) } + claimed)
      .map { Block(title: "", kind: .hold, start: $0.start, end: $0.end) }
    var d = AppData()
    (d.tasks, d.goals, d.milestones, d.habits, d.seasons, d.sessions) = (p.allTasks, p.windowGoals, p.windowMilestones, p.habits, p.seasons, p.sessions)
    var result = plan(d, blocks: blocks, events: p.events, preferences: prefs, now: p.now)
    if !p.easeable.isEmpty {
      // Too much on as well: only what is due or part of a goal is caught up. The rest waits on the list.
      let byId = Dictionary(p.allTasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
      result.ops = result.ops.map { op in
        guard op.kind == .move, let old = op.before, old.end <= p.now, let t = old.taskId.flatMap({ byId[$0] }),
          t.goalId == nil, t.dueDate == nil || TaskRules.isOverdue(t, workDay: prefs.anchorDay(containing: p.now, calendar: AppCalendar.current)) else { return op }
        return ChangeOp(id: op.id, kind: .remove, before: old, after: nil, reason: "Back to Unsorted")
      }
    }
    return result
  }

  /// Exactly what the Replan button would propose.
  static func plan(_ d: AppData, blocks: [Block], events: [ExternalEvent], preferences prefs: PlannerPreferences, now: Date) -> ChangeSet {
    PlannerService(preferences: prefs, calendar: AppCalendar.current, now: now) { range in
      var input = PlanningInput(interval: range, now: now, calendar: AppCalendar.current, preferences: prefs, tasks: d.tasks, goals: d.goals,
        blocks: blocks, events: events.compactMap(prefs.planningEvent), sessions: d.sessions)
      input.milestones = d.milestones
      input.habits = d.habits ?? []
      input.seasons = d.seasons
      return input
    }.plan(.today, .replan).changeSet
  }

  /// How far behind the owner is, worked out here so the Coach needn't: nil when nothing was missed.
  static func facts(_ plan: ChangeSet, _ d: AppData, shared: Set<UUID>, now: Date) -> [String: Any]? {
    let missed = plan.ops.filter { op in op.before.map { $0.end <= now } ?? false }
    guard !missed.isEmpty || !(plan.notPlaced ?? []).isEmpty else { return nil }
    let (due, _, back) = parts(plan, d.tasks, now: now)
    var row: [String: Any] = ["missed": missed.count]
    let first = due.filter { shared.contains($0.id) }.prefix(5).map(\.title)
    if !first.isEmpty { row["dueFirst"] = Array(first) }
    if back > 0 { row["tooOldToRebook"] = back }
    if let left = plan.notPlaced?.count, left > 0 { row["cannotFitBeforeDue"] = left }
    return row
  }

  /// Missed work still due, in the order it is caught up, then how much else moves and how much goes back to the list.
  static func parts(_ plan: ChangeSet, _ tasks: [TaskItem], now: Date) -> (due: [TaskItem], moved: Int, back: Int) {
    let byId = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let moves = plan.ops.filter { $0.after != nil }
    var seen = Set<UUID>()
    let due = moves.compactMap { op -> TaskItem? in
      guard let t = op.after?.taskId.flatMap({ byId[$0] }), let d = t.dueDate, d >= AppCalendar.current.startOfDay(for: now), seen.insert(t.id).inserted else { return nil }
      return t
    }
    return (due, moves.count - due.count, plan.ops.count - moves.count)
  }

  /// What the plan does, in DoBear's own words. Private items are counted, never named: the chat is sent with the next message.
  static func note(_ plan: ChangeSet, _ p: GatewayPreview) -> String {
    let shared = Set(p.editTasks.values.map(\.id))
    let (due, moved, back) = parts(plan, p.allTasks, now: p.now)
    let named = due.filter { shared.contains($0.id) }.prefix(3).map(\.title)
    let rest = moved + due.count - named.count
    var lines = [String]()
    if !named.isEmpty { lines.append("Due soon, so first: " + named.joined(separator: ", ") + ".") }
    if rest > 0 { lines.append("\(rest) \(named.isEmpty ? "" : "other ")change\(rest == 1 ? "" : "s") to missed or clashing work.") }
    if back > 0 { lines.append("\(back) \(back == 1 ? "item goes" : "items go") back to your list.") }
    let days = Set(plan.ops.compactMap { $0.after.map { TimeFormat.day($0.start) } })
    if back == 0, (plan.notPlaced ?? []).isEmpty, days.count == 1, plan.ops.filter({ $0.after != nil }).count > 1, let day = days.first { lines.append("It all fits \(day == "Today" || day == "Tomorrow" ? day.lowercased() : "on " + day).") }
    let left = (plan.notPlaced ?? []).count
    if left > 0 { lines.append("\(left) can’t fit before \(left == 1 ? "its" : "their") due date; see Not placed.") }
    return lines.joined(separator: " ")
  }
}

extension CoachSkill {
  static let catchUpInstructions = #"""


    Behind: catchUp
    - When accepting an earlier offer to take blocks off the calendar, use unschedule edits for those blocks. "Sort it all out" in that context accepts the offer and does not request catchUp.
    - "behind" counts missed work. When they say they are behind, missed things or were away, don't know where to start, or want the day or week fixed, sorted out, replanned or made up, propose one edit {"op":"catchUp","reason":"..."} and no ops for the missed work.
    - Use the supplied missed status and move slots. Never infer that a task is ineligible from its title. A block marked past is history and must not be rebooked.
    - Replan can move missed steps together in order, even if a later step is locked.
    - Anything new they tell you in the same message (a visit, a day off, a rule) goes in the same reply as its own edit; DoBear plans around it.
    - For catchUp say only what to start with and why, using behind.dueFirst if present. DoBear chooses moves later. Never predict days, times, spread, counts or which steps must wait.
    - Being behind is not a wish for less work, and too much work is not a wish to make up what was missed: use catchUp for the first only.

    Deciding well
    - Change only what they asked for. Mention other ideas without booking, resizing or removing anything.
    - What has a real date soon beats what has none. Work overdue by weeks is not urgent: don't book it unless they name it.
    - Asked to clear out old or unwanted things without naming them: delete only loose tasks overdue by more than a week. Keep tasks that belong to a goal, and anything that sounds like money, a form or someone waiting, and name those in one question.
    - Never book work after its due date, or preparation after the thing it prepares for. If it can't fit before, say so and give the choice.
    - If the data doesn't show something you need, say what is missing. Don't fill gaps with a guess.
    """#
}
