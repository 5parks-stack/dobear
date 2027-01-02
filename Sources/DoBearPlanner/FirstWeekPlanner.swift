import Foundation
import DoBearCore

/// Setup's first week, and the goal sessions `WeekTopUp` adds to later weeks. No AI.
public enum FirstWeekPlanner {
  /// How full setup makes the first week (Q1). "Half pace" books half the hours asked for, and
  /// never more than half the free time; "Full plan" books every hour.
  public enum Fill: String, Codable, Sendable, CaseIterable {
    case easeIn, full
    public var label: String { self == .easeIn ? "Half pace" : "Full plan" }
  }

  /// Half pace when every hour asked for would take more than half of the free time, otherwise the full plan.
  public static func recommendedFill(_ budgets: [GoalBudget], freeMinutes: Int) -> Fill {
    let asked = budgets.reduce(0) { $0 + max(0, $1.minutes) }
    return Double(asked) > Double(max(0, freeMinutes)) * Defaults.easeInShare ? .easeIn : .full
  }

  /// Budgets for the chosen fill. Full plan keeps them as asked. Half pace scales every goal down by the same share, to
  /// half the hours asked for or half the free minutes, whichever is less. Session goals keep their session length and
  /// lose whole sessions, keeping at least one.
  public static func budgets(_ budgets: [GoalBudget], fill: Fill, freeMinutes: Int) -> [GoalBudget] {
    let asked = budgets.reduce(0) { $0 + max(0, $1.minutes) }
    guard fill == .easeIn, asked > 0 else { return budgets }
    let half = Double(asked) * Defaults.easeInShare, cap = Double(max(0, freeMinutes)) * Defaults.easeInShare
    let share = min(half, cap) / Double(asked)
    // With time to spare, half of three sessions is two; in a tight week it is one.
    let rounding: FloatingPointRoundingRule = half <= cap * 0.8 ? .toNearestOrAwayFromZero : .down
    return budgets.map { b in
      var scaled = b
      if b.sessions > 0 {
        let length = b.minutes / b.sessions
        scaled.sessions = max(1, Int((Double(b.sessions) * share).rounded(rounding)))
        scaled.minutes = scaled.sessions * length
      } else {
        scaled.minutes = Int(Double(b.minutes) * share) / 5 * 5
      }
      return scaled
    }
  }

  /// The line under the pace switch: what is booked, out of what, and the free time it came from.
  public static func paceNote(booked: Int, asked: Int, free: Int) -> String {
    let all = booked >= asked
    return (all ? "Books all \(TimeFormat.duration(minutes: asked)) your goals ask for."
                : "Books \(TimeFormat.duration(minutes: booked)) of the \(TimeFormat.duration(minutes: asked)) your goals ask for.")
      + " You have \(TimeFormat.duration(minutes: free)) free."
  }

  public struct Limits: Sendable {
    public var maxTasks = 8
    public var perGoal = 3
    public var dailyMinutes = 120
    public var perDay = 3
    /// Unused: blocks always span the task's full estimate (owner rule).
    public var longestBlock = 90
    public init() {}
  }

  /// `tasks` are in priority order. Goals take turns, so each gets its first key tasks.
  /// Blocks use each task's estimate, sit inside `FreeTime.intervals` (work hours, events, existing blocks, buffer)
  /// and keep the buffer between each other.
  public static func plan(input: PlanningInput, tasks: [TaskItem], limits: Limits = Limits()) -> ChangeSet {
    let cal = input.calendar
    let buffer = 0.0
    var free = FreeTime.intervals(input: input)
    // Round-robin across goals, keeping each goal's order.
    var queues: [(UUID?, [TaskItem])] = []
    // Shared eligibility over the whole store: no waiting, locked, skipped, decided either/or or already booked tasks.
    // A locked key task is replaced by its first open prerequisite.
    let rules = TaskRules.Eligibility(tasks: input.tasks + tasks.filter { t in !input.tasks.contains { $0.id == t.id } },
                                      blocks: input.blocks, goals: input.goals, milestones: input.milestones, now: input.now, leavePastEventsAlone: input.preferences.leavePastEventsAlone)
    let eligible = rules.onePerChoiceGroup(tasks.compactMap { rules.actionable($0)?.task })
    for t in eligible where TaskRules.remainingMinutes(t) > 0 {
      if let i = queues.firstIndex(where: { $0.0 == t.goalId }) {
        if queues[i].1.count < limits.perGoal { queues[i].1.append(t) }
      } else { queues.append((t.goalId, [t])) }
    }
    var order: [TaskItem] = []
    var round = 0
    while order.count < limits.maxTasks, queues.contains(where: { $0.1.count > round }) {
      for q in queues where q.1.count > round && order.count < limits.maxTasks { order.append(q.1[round]) }
      round += 1
    }
    var dayMinutes: [Date: Int] = [:], dayCount: [Date: Int] = [:]
    var ops: [ChangeOp] = []
    for task in order {
      // Owner rule: a task's block spans its full remaining estimate, never squeezed to a cap or a gap.
      let length = max(5, TaskRules.remainingMinutes(task))
      let seconds = Double(length) * 60
      // A protected window that accepts this task is used first (same daily caps).
      var probe = input
      probe.blocks += ops.compactMap(\.after)
      if let gap = ProtectedWindows.gaps(for: task, input: probe).first(where: { g in
        let start = roundUp(g.start, cal: cal), day = cal.startOfDay(for: start)
        return start.addingTimeInterval(seconds) <= g.end && (dayMinutes[day, default: 0] == 0 || dayMinutes[day, default: 0] + length <= limits.dailyMinutes)
          && dayCount[day, default: 0] < limits.perDay
      }) {
        let start = roundUp(gap.start, cal: cal), day = cal.startOfDay(for: start)
        let block = Block(title: task.title, taskId: task.id, goalId: task.goalId, start: start, end: start.addingTimeInterval(seconds))
        ops.append(ChangeOp(kind: .add, before: nil, after: block, reason: "Protected time"))
        dayMinutes[day, default: 0] += length
        dayCount[day, default: 0] += 1
        continue
      }
      if input.preferences.savedRules != nil { free = FreeTime.intervals(for: task, input: probe) }
      var best: (slot: Int, start: Date, day: Date)?
      for (i, w) in free.enumerated() {
        let start = roundUp(w.start, cal: cal)
        guard start.addingTimeInterval(seconds) <= w.end else { continue }
        let day = cal.startOfDay(for: start)
        guard (dayMinutes[day, default: 0] == 0 || dayMinutes[day, default: 0] + length <= limits.dailyMinutes), dayCount[day, default: 0] < limits.perDay else { continue }
        // Spread: fewest planned minutes that day first, then earliest.
        if let b = best {
          let lb = dayMinutes[b.day, default: 0], lc = dayMinutes[day, default: 0]
          if lc < lb || (lc == lb && start < b.start) { best = (i, start, day) }
        } else { best = (i, start, day) }
      }
      guard let pick = best else { continue }
      let end = pick.start.addingTimeInterval(seconds)
      let block = Block(title: task.title, taskId: task.id, goalId: task.goalId, start: pick.start, end: end)
      ops.append(ChangeOp(kind: .add, before: nil, after: block, reason: "Key task in free time"))
      dayMinutes[pick.day, default: 0] += length
      dayCount[pick.day, default: 0] += 1
      // Remove the block plus buffer from the free list.
      let w = free.remove(at: pick.slot)
      let taken = DateInterval(start: pick.start.addingTimeInterval(-buffer), end: end.addingTimeInterval(buffer))
      if taken.start > w.start { free.append(DateInterval(start: w.start, end: taken.start)) }
      if taken.end < w.end { free.append(DateInterval(start: taken.end, end: w.end)) }
      free.sort { $0.start < $1.start }
    }
    ops.sort { $0.after!.start < $1.after!.start }
    return ChangeSet(source: .rule, title: "First week", ops: ops)
  }

  public static func isWorkout(_ title: String) -> Bool {
    StarterPlans.isWorkout(title)
  }

  public enum Timing: String, CaseIterable, Codable, Sendable {
    case focus = "Focus hours"
    case middle = "Midday"
    case late = "Later"
  }

  /// One goal's share of the first week: its hours a week and its key tasks in order.
  public struct GoalBudget: Sendable {
    public var goalId: UUID
    public var title: String
    public var minutes: Int
    public var tasks: [TaskItem]
    public var prerequisites: [TaskItem] = []
    public var sessions: Int
    public var days: Set<Int>?
    public var timing: Timing
    public init(goalId: UUID, title: String, minutes: Int, tasks: [TaskItem], sessions: Int = 0, days: Set<Int>? = nil, timing: Timing = .focus) {
      self.timing = timing
      self.sessions = sessions
      self.days = days
      self.goalId = goalId; self.title = title; self.minutes = minutes; self.tasks = tasks
    }
  }

  private static func windows(_ input: PlanningInput, mealGaps: Bool) -> [DateInterval] {
    var copy = input
    copy.preferences.meals = mealGaps ? (input.preferences.meals ?? Defaults.meals) : []
    return FreeTime.intervals(input: copy)
  }

  public static func freeMinutes(input: PlanningInput, mealGaps: Bool = true, budgets: [GoalBudget] = []) -> Int {
    let ordinary = windows(input, mealGaps: mealGaps).reduce(0) { $0 + Int($1.duration / 60) }
    // Only count reserved minutes these goals can actually use, once across all budgets.
    guard !budgets.isEmpty, !ProtectedWindows.windows(input.blocks, in: input.interval).isEmpty else { return ordinary }
    return planHours(input: input, budgets: budgets, mealGaps: mealGaps).ops.compactMap(\.after)
      .filter { ProtectedWindows.container(of: $0, in: input.blocks) != nil }
      .reduce(ordinary) { $0 + $1.minutes }
  }

  /// Distribute the full flexible budget in five-minute steps, including rounding remainders.
  public static func fit(minutes: Int, weights: [Int]) -> [Int]? {
    guard !weights.isEmpty, minutes >= weights.count * 30 else { return nil }
    var result = Array(repeating: 30, count: weights.count)
    var remaining = minutes / 5 - weights.count * 6
    while remaining > 0 {
      let candidates = weights.indices.filter { result[$0] < 4800 }
      guard let i = candidates.min(by: {
        result[$0] * max(1, weights[$1]) < result[$1] * max(1, weights[$0])
      }) else { break }
      result[i] += 5
      remaining -= 1
    }
    return result
  }

  /// Pick the nearest feasible start to the requested part of this workday.
  private static func candidate(_ gap: DateInterval, duration: Double, timing: Timing,
                                input: PlanningInput) -> (start: Date, distance: Double)? {
    let cal = input.calendar
    let first = roundUp(gap.start, cal: cal)
    let last = gap.end.addingTimeInterval(-duration)
    guard first <= last else { return nil }
    let hours = input.preferences.hours
    var day = cal.startOfDay(for: first)
    if cal.component(.hour, from: first) * 60 + cal.component(.minute, from: first) < hours.spillMinutes {
      day = cal.date(byAdding: .day, value: -1, to: day) ?? day
    }
    let work = hours.window(on: day, calendar: cal)
    let target: Date
    var preferredEnd: Date?
    switch timing {
    case .focus:
      var focus = input.preferences.deepWork.window(on: day, calendar: cal)
      if hours.isOvernight && focus.end <= work.start, let next = cal.date(byAdding: .day, value: 1, to: day) {
        focus = input.preferences.deepWork.window(on: next, calendar: cal)
      }
      let usable = work.intersection(with: focus)
      target = usable?.start ?? work.start
      preferredEnd = usable?.end
    case .middle: target = work.start.addingTimeInterval(work.duration * 0.5)
    case .late:
      // Three quarters through the day, but no later than early evening: long work hours must not push a workout to bedtime.
      // Work that is mostly after that hour, such as a night shift, keeps the three quarters.
      let usual = work.start.addingTimeInterval(work.duration * 0.75)
      let evening = cal.date(bySettingHour: Defaults.laterHour, minute: 0, second: 0, of: day) ?? usual
      target = evening >= work.start.addingTimeInterval(work.duration * 0.5) ? min(usual, evening) : usual
    }
    let roundedLast = Date(timeIntervalSinceReferenceDate: floor(last.timeIntervalSinceReferenceDate / 300) * 300)
    let start = max(first, min(roundedLast, roundUp(target, cal: cal)))
    if let preferredEnd {
      let lastPreferred = max(target, preferredEnd.addingTimeInterval(-duration))
      return (start, max(0, target.timeIntervalSince(start), start.timeIntervalSince(lastPreferred)))
    }
    return (start, abs(start.timeIntervalSince(target)))
  }

  /// Plans the first week from each goal's hours a week rather than a few key tasks: each goal's key tasks first
  /// (full estimate), then goal sessions until its hours are used, goals taking turns in priority order.
  /// Spread each goal across days, favour its preferred time, then choose the lighter day.
  public static func planHours(input: PlanningInput, budgets: [GoalBudget], mealGaps: Bool = true) -> ChangeSet {
    let cal = input.calendar
    let buffer = 0.0
    var free = windows(input, mealGaps: mealGaps)
    let timings = Dictionary(budgets.map { ($0.goalId, $0.timing) }, uniquingKeysWith: { first, _ in first })
    let allTasks = budgets.flatMap(\.tasks)
    let rules = TaskRules.Eligibility(tasks: input.tasks + allTasks.filter { t in !input.tasks.contains { $0.id == t.id } },
                                      blocks: input.blocks, goals: input.goals, milestones: input.milestones, now: input.now, leavePastEventsAlone: input.preferences.leavePastEventsAlone)
    // A session length is not a minimum for preparation. Reserve the prerequisite at its
    // own length and never fill the resulting wait with anonymous goal sessions.
    let gated = budgets.filter { b in
      b.minutes > 0 && (!b.prerequisites.isEmpty || b.tasks.contains { !$0.isDone && TaskRules.isLocked($0, byId: rules.byId) })
    }
    if !gated.isEmpty {
      let ids = Set(gated.map(\.goalId))
      let waiting = gated.flatMap(\.tasks).filter { !$0.isDone && TaskRules.isLocked($0, byId: rules.byId) }
      let blockers = rules.onePerChoiceGroup(gated.flatMap(\.prerequisites) + waiting.flatMap { TaskRules.blockers($0, byId: rules.byId) })
      var probe = input
      probe.tasks = Array(rules.byId.values)
      probe.preferences.meals = mealGaps ? (input.preferences.meals ?? Defaults.meals) : []
      let preparation = plan(input: probe, tasks: blockers)
      probe.blocks += preparation.ops.compactMap(\.after)
      var result = planHours(input: probe, budgets: budgets.filter { !ids.contains($0.goalId) }, mealGaps: mealGaps)
      result.ops += preparation.ops
      result.ops.sort { $0.after!.start < $1.after!.start }
      let booked = Set(probe.blocks.filter { TaskRules.isOpenBlock($0, now: input.now) }.compactMap(\.taskId))
      let missing = blockers.filter { !booked.contains($0.id) }
      result.notPlaced = (missing + waiting).map(\.id)
      result.summary = "Finish first: " + blockers.map(\.title).joined(separator: ", ") + ". Other sessions for these goals will wait."
      if !missing.isEmpty { result.summary += " Not booked: " + missing.map(\.title).joined(separator: ", ") + "." }
      return result
    }
    let hoursLabel: (Int) -> String = { TimeFormat.duration(minutes: $0) + " a week" }
    struct Item { let goal: UUID; let title: String; let task: TaskItem?; let minutes: Int; let reason: String }
    var queues: [[Item]] = []
    // Reserve constrained sessions before flexible work. Never turn a weekly estimate into one long block.
    var ops: [ChangeOp] = []
    var dayMinutes: [Date: Int] = [:]
    var probe = input
    probe.tasks += allTasks.filter { t in !input.tasks.contains { $0.id == t.id } }
    let hasWindows = !ProtectedWindows.windows(input.blocks, in: input.interval).isEmpty
    func reserved(_ task: TaskItem?, goal: UUID, minutes: Int) -> [DateInterval] {
      guard hasWindows else { return [] }
      let subject = task ?? TaskItem(title: "", goalId: goal, estimateMinutes: minutes, now: input.now)
      var scoped = probe
      scoped.preferences.meals = mealGaps ? (probe.preferences.meals ?? Defaults.meals) : []
      return ProtectedWindows.gaps(for: subject, input: scoped)
    }
    // Protect goals with fewer allowed days before goals that can use any day.
    let constrained = budgets.filter { $0.sessions > 0 && $0.minutes > 0 }.sorted {
      ($0.days?.count ?? 7) < ($1.days?.count ?? 7)
    }
    for b in constrained {
      let length = max(5, b.minutes / b.sessions)
      let duration = Double(length * 60)
      let existing = input.blocks.filter { !$0.kind.isReservation && $0.goalId == b.goalId && $0.start >= input.interval.start && $0.start < input.interval.end && !$0.isDeleted }
      var used = Set(existing.map { cal.startOfDay(for: $0.start) })
      let count = b.sessions - existing.count
      guard count > 0 else { continue }
      let tasks = rules.onePerChoiceGroup(b.tasks.compactMap { rules.actionable($0)?.task })
        .filter { TaskRules.remainingMinutes($0) == length }
      var remaining = [TaskItem?]()
      // Pick eligible reserved days first. Check each named task against its own scope.
      for i in 0..<count {
        let task = i < tasks.count ? tasks[i] : nil
        let match = reserved(task, goal: b.goalId, minutes: length).compactMap {
          candidate($0, duration: duration, timing: b.timing, input: input)
        }.filter { slot in
          !used.contains(cal.startOfDay(for: slot.start)) &&
            (b.days?.contains(cal.component(.weekday, from: slot.start)) ?? true)
        }.min { ($0.distance, $0.start) < ($1.distance, $1.start) }
        guard let start = match?.start else { remaining.append(task); continue }
        let day = cal.startOfDay(for: start)
        used.insert(day)
        let block = Block(title: task?.title ?? b.title, taskId: task?.id, goalId: b.goalId,
                          start: start, end: start.addingTimeInterval(duration))
        ops.append(ChangeOp(kind: .add, before: nil, after: block, reason: "Protected time"))
        probe.blocks.append(block)
        dayMinutes[day, default: 0] += length
      }
      var slots: [Date: (start: Date, distance: Double)] = [:]
      for gap in free {
        guard let slot = candidate(gap, duration: duration, timing: b.timing, input: input) else { continue }
        let day = cal.startOfDay(for: slot.start)
        guard !used.contains(day), slot.distance < (slots[day]?.distance ?? .infinity),
              b.days?.contains(cal.component(.weekday, from: day)) ?? true else { continue }
        slots[day] = slot
      }
      // Spread the requested number across the usable days, preserving chronological task order.
      let days = slots.keys.sorted()
      let n = min(remaining.count, days.count)
      for i in 0..<n {
        let index = n == 1 ? 0 : Int((Double(i * (days.count - 1)) / Double(n - 1)).rounded())
        let day = days[index]
        guard let start = slots[day]?.start else { continue }
        let end = start.addingTimeInterval(duration)
        let task = remaining[i]
        let block = Block(title: task?.title ?? b.title, taskId: task?.id, goalId: b.goalId, start: start, end: end)
        ops.append(ChangeOp(kind: .add, before: nil, after: block, reason: "Separate session · \(b.title)"))
        dayMinutes[day, default: 0] += length
      }
      probe.blocks = input.blocks + ops.compactMap(\.after)
      free = windows(probe, mealGaps: mealGaps)
    }
    for b in budgets where b.minutes > 0 && b.sessions == 0 {
      var left = b.minutes, items: [Item] = []
      let eligible = rules.onePerChoiceGroup(b.tasks.compactMap { rules.actionable($0)?.task })
      for t in eligible where left > 0 {
        let length = max(5, TaskRules.remainingMinutes(t))
        guard length <= left else { continue }
        items.append(Item(goal: b.goalId, title: t.title, task: t, minutes: length, reason: "Key task · \(b.title)"))
        left -= length
      }
      let session = b.minutes >= 600 ? 90 : 60
      while left >= 25 {
        let length = left <= 90 ? left / 5 * 5 : min(session, (left - 25) / 5 * 5)
        items.append(Item(goal: b.goalId, title: b.title, task: nil, minutes: length, reason: "\(b.title) · \(hoursLabel(b.minutes))"))
        left -= length
      }
      queues.append(items)
    }
    var order: [Item] = []
    var round = 0
    while queues.contains(where: { $0.count > round }) {
      for q in queues where q.count > round { order.append(q[round]) }
      round += 1
    }
    // Work a goal already has counts, so its sessions go to its emptier days.
    var goalDay: [UUID: [Date: Int]] = [:]
    for b in input.blocks where !b.isDeleted && !b.kind.isReservation && b.start >= input.interval.start && b.start < input.interval.end {
      if let goal = b.goalId { goalDay[goal, default: [:]][cal.startOfDay(for: b.start), default: 0] += b.minutes }
    }
    var next = 0
    while next < order.count {
      let item = order[next]
      next += 1
      let seconds = Double(item.minutes) * 60
      var best: (slot: Int, start: Date, day: Date, score: (Int, Double, Int, Date))?
      let timing = timings[item.goal] ?? .focus
      let protected = reserved(item.task, goal: item.goal, minutes: item.minutes)
      let usingReservation = protected.contains { candidate($0, duration: seconds, timing: timing, input: input) != nil }
      let openings = usingReservation ? protected : free
      for (i, w) in openings.enumerated() {
        guard let slot = candidate(w, duration: seconds, timing: timing, input: input) else { continue }
        let day = cal.startOfDay(for: slot.start)
        // Put the first concrete action on the earliest equally suitable day.
        let load = item.task == nil ? dayMinutes[day, default: 0] : 0
        let score = (goalDay[item.goal]?[day] ?? 0, slot.distance, load, slot.start)
        if let current = best, current.score <= score { continue }
        best = (i, slot.start, day, score)
      }
      guard let pick = best else {
        // A generic goal session may use smaller gaps. Named tasks always keep their full estimate.
        if item.task == nil, item.minutes > 25, let longest = (free + protected).map({ Int($0.end.timeIntervalSince(roundUp($0.start, cal: cal)) / 300) * 5 }).max(), longest >= 25, longest < item.minutes {
          order.append(Item(goal: item.goal, title: item.title, task: nil, minutes: longest, reason: item.reason))
          if item.minutes - longest >= 25 {
            order.append(Item(goal: item.goal, title: item.title, task: nil, minutes: item.minutes - longest, reason: item.reason))
          }
        }
        continue
      }
      let end = pick.start.addingTimeInterval(seconds)
      let block = Block(title: item.title, taskId: item.task?.id, goalId: item.goal, start: pick.start, end: end)
      ops.append(ChangeOp(kind: .add, before: nil, after: block, reason: usingReservation ? "Protected time" : item.reason))
      probe.blocks.append(block)
      goalDay[item.goal, default: [:]][pick.day, default: 0] += item.minutes
      dayMinutes[pick.day, default: 0] += item.minutes
      if usingReservation { continue }
      let w = free.remove(at: pick.slot)
      let taken = DateInterval(start: pick.start.addingTimeInterval(-buffer), end: end.addingTimeInterval(buffer))
      if taken.start > w.start { free.append(DateInterval(start: w.start, end: taken.start)) }
      if taken.end < w.end { free.append(DateInterval(start: taken.end, end: w.end)) }
      free.sort { $0.start < $1.start }
    }
    ops.sort { $0.after!.start < $1.after!.start }
    return ChangeSet(source: .rule, title: "First week", ops: ops)
  }

  /// Recheck the live schedule, including changes to a reservation's scope since preview.
  public static func validated(_ plan: ChangeSet, input: PlanningInput) -> ChangeSet {
    var probe = input, result = plan
    // The freeze horizon governs new suggestions, not a slot already reviewed.
    probe.preferences.freezeHorizonMinutes = 0
    result.ops = plan.ops.filter { op in
      guard let b = op.after, b.end > b.start, !probe.blocks.contains(where: { $0.id == b.id }) else { return false }
      let gaps = FreeTime.intervals(for: b, input: probe) + ProtectedWindows.gaps(for: b, input: probe)
      guard gaps.contains(where: { $0.start <= b.start && b.end <= $0.end }) else { return false }
      probe.blocks.append(b)
      return true
    }
    return result
  }

  /// Drops operations that overlap each other or anything in `busy`, keeping the earlier ones.
  public static func withoutOverlaps(_ plan: ChangeSet, busy: [DateInterval]) -> ChangeSet {
    var taken = busy, kept: [ChangeOp] = []
    for op in plan.ops {
      guard let b = op.after, b.end > b.start else { continue }
      if taken.contains(where: { $0.start < b.end && $0.end > b.start }) { continue }
      taken.append(DateInterval(start: b.start, end: b.end))
      kept.append(op)
    }
    var result = plan
    result.ops = kept
    return result
  }

  static func roundUp(_ date: Date, cal: Calendar) -> Date {
    let step = 5.0 * 60
    let t = (date.timeIntervalSinceReferenceDate / step).rounded(.up) * step
    return Date(timeIntervalSinceReferenceDate: t)
  }
}
