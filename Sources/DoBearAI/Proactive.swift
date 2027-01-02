import Foundation
import DoBearCore
import DoBearPlanner

// MARK: - Settings

/// Proactive coach preferences. Stored by the app (UserDefaults) until Core grows a field for it.
public struct ProactiveSettings: Codable, Hashable, Sendable {
  public var enabled: Bool
  public var notifications: Bool
  /// Minutes between checks.
  public var frequencyMinutes: Int
  public var maxPerDay: Int
  /// Minutes from midnight. Equal values mean no quiet hours.
  public var quietStartMinute: Int
  public var quietEndMinute: Int
  public init(
    enabled: Bool = true, notifications: Bool = true, frequencyMinutes: Int = 15,
    maxPerDay: Int = Defaults.alertsPerDay, quietStartMinute: Int = 21 * 60, quietEndMinute: Int = 8 * 60
  ) {
    self.enabled = enabled
    self.notifications = notifications
    self.frequencyMinutes = frequencyMinutes
    self.maxPerDay = maxPerDay
    self.quietStartMinute = quietStartMinute
    self.quietEndMinute = quietEndMinute
  }

  /// Default quiet hours that follow the user's work hours: from 2 hours after work ends until 1 hour before it
  /// starts (9–18 gives 20:00–08:00; a 22:00–06:00 night shift gives 08:00–21:00).
  public static func quietHours(forWorkStart start: Int, end: Int) -> (start: Int, end: Int) {
    ((end + 120) % 1440, (start - 60 + 1440) % 1440)
  }

  public func isQuiet(_ date: Date, calendar: Calendar = AppCalendar.current) -> Bool {
    guard quietStartMinute != quietEndMinute else { return false }
    let c = calendar.dateComponents([.hour, .minute], from: date)
    let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
    return quietStartMinute < quietEndMinute
      ? (m >= quietStartMinute && m < quietEndMinute)
      : (m >= quietStartMinute || m < quietEndMinute)
  }
}

// MARK: - Nudges

public enum NudgeKind: String, Codable, CaseIterable, Sendable {
  case missedBlock, overrunBlock, goalBehind, overbookedDay, untouchedTopThing, noDailySync,
    repeatedReschedules, meetingWithoutPrep, streakRisk, lateStart, overdueTask, ifThenPlan, missedHabit, lightDay
}

public enum NudgeAction: String, Codable, CaseIterable, Sendable {
  case replan, protectSlot, startFocus, openSync
  /// Working on it without the focus timer: email, errands and calls count as work too.
  case underway
  /// Ticks off the block or task the nudge is about.
  case markDone
  /// Books the one block the nudge is about into the slot its detail quotes (`Nudge.slot`).
  case bookSlot
  /// Opens the habit the nudge is about (`Nudge.habitID`).
  case openHabit
  /// Opens "I’m stuck" for the nudge's task.
  case unstick
  /// Proposes blocks for the rest of a light day (`LightDay.plan`).
  case fillDay
  public var title: String {
    switch self {
    case .replan: return "Replan"
    case .protectSlot: return "Protect time"
    case .startFocus: return "Start focus"
    case .underway: return "I’m on it"
    case .markDone: return "Done"
    case .openSync: return "Daily review"
    case .bookSlot: return "Book time"
    case .openHabit: return "Open habit"
    case .unstick: return "I’m stuck"
    case .fillDay: return "Fill my day"
    }
  }
}

/// A fact the coach may phrase. `text` may hold titles; `plainText` never does. The gateway
/// drops the fact when any referenced record is hidden, and uses `plainText` when titles may not be shared.
public struct CoachFact: Hashable, Sendable {
  public var text: String
  public var plainText: String
  public var goalIDs: [UUID]
  public var taskIDs: [UUID]
  public var blockIDs: [UUID]
  public var eventIDs: [String]
  public init(
    text: String, plainText: String, goalIDs: [UUID] = [], taskIDs: [UUID] = [],
    blockIDs: [UUID] = [], eventIDs: [String] = []
  ) {
    self.text = text
    self.plainText = plainText
    self.goalIDs = goalIDs
    self.taskIDs = taskIDs
    self.blockIDs = blockIDs
    self.eventIDs = eventIDs
  }
}

public struct Nudge: Identifiable, Hashable, Sendable {
  /// Stable per kind, subject and day, so the same nudge is never shown twice in a day.
  public let id: String
  public let kind: NudgeKind
  public let title: String
  public let detail: String
  public let actions: [NudgeAction]
  public let fact: CoachFact
  public let blockID: UUID?
  public let taskID: UUID?
  public let goalID: UUID?
  /// Higher shows first.
  public let weight: Int
  /// The exact time quoted in `detail` ("Free today at 11:00."). Protect time books this one.
  public var slot: DateInterval? = nil
  /// The habit a missed-habit nudge is about (Open habit).
  public var habitID: UUID? = nil

  /// The same nudge with other actions or detail (ids, weights and evidence unchanged).
  func with(actions: [NudgeAction]? = nil, detail: String? = nil) -> Nudge {
    var n = Nudge(id: id, kind: kind, title: title, detail: detail ?? self.detail, actions: actions ?? self.actions,
                  fact: fact, blockID: blockID, taskID: taskID, goalID: goalID, weight: weight)
    n.slot = slot
    n.habitID = habitID
    return n
  }
}

public struct NudgeContext {
  public var data: AppData
  public var events: [ExternalEvent]
  public var now: Date
  public var calendar: Calendar
  public var goalStatuses: [UUID: GoalStatus]
  /// Optional pace numbers per goal, quoted as evidence on "behind" nudges.
  public var trajectories: [UUID: Trajectory]
  /// Today, when it has a lot of free time and useful work is waiting (`PlannerService.lightDay`).
  public var lightDay: LightDay?
  public init(
    data: AppData, events: [ExternalEvent] = [], now: Date, calendar: Calendar = AppCalendar.current,
    goalStatuses: [UUID: GoalStatus] = [:], trajectories: [UUID: Trajectory] = [:], lightDay: LightDay? = nil
  ) {
    self.data = data
    self.events = events
    self.now = now
    self.calendar = calendar
    self.goalStatuses = goalStatuses
    self.trajectories = trajectories
    self.lightDay = lightDay
  }
}

/// Short, locale-formatted evidence for nudge copy: times, days, dates, durations and free slots.
/// Deterministic (AI-off). Every string here is safe to show on the card; titles only enter through `short`.
/// Times already offered by earlier nudges in the same pass, so two cards never suggest the same slot.
final class SlotClaims {
  var taken: [DateInterval] = []
  var pending: DateInterval?
  /// The slot quoted since the last call, if any.
  func take() -> DateInterval? {
    defer { pending = nil }
    return pending
  }
}

struct NudgeEvidence {
  let c: NudgeContext
  let claims = SlotClaims()
  var cal: Calendar { c.calendar }

  /// "14:00" / "2:00 PM".
  func time(_ d: Date) -> String { TimeFormat.time(d, calendar: cal) }
  /// "14:00–16:00" / "2:00–4:00 PM" (a shared AM/PM suffix is shown once).
  func range(_ s: Date, _ e: Date) -> String { TimeFormat.range(s, e, calendar: cal) }
  /// "10 Dec".
  func date(_ d: Date) -> String { TimeFormat.date(d, now: c.now, calendar: cal) }
  /// Whole calendar days from today to `d` (negative when past).
  func days(to d: Date) -> Int {
    cal.dateComponents([.day], from: cal.startOfDay(for: c.now), to: cal.startOfDay(for: d)).day ?? 0
  }
  /// "Today", "Tomorrow", "Yesterday", "Fri", or "10 Dec" beyond a week. `lower` for mid-sentence use.
  func day(_ d: Date, lower: Bool = false) -> String {
    let word: String
    switch days(to: d) {
    case 0: word = "Today"
    case 1: word = "Tomorrow"
    case -1: word = "Yesterday"
    case 2...6: return TimeFormat.weekday(d, calendar: cal)
    default: return date(d)
    }
    return lower ? word.lowercased() : word
  }
  /// Ends a sentence once: some languages shorten months with a full stop of their own ("27 ธ.ค.").
  static func stop(_ s: String) -> String { s.hasSuffix(".") ? s : s + "." }
  /// "Due 10 Dec.", "Due tomorrow.", "Overdue since 25 Nov.": the date or the day, never both.
  func due(_ d: Date) -> String {
    switch days(to: d) {
    case ..<0: return Self.stop("Overdue since \(date(d))")
    case 0: return "Due today."
    case 1: return "Due tomorrow."
    default: return Self.stop("Due \(date(d))")
    }
  }

  /// The first free stretch of `minutes` in the next 7 days, after the freeze horizon (the same
  /// free-time rules the Protect time action uses).
  func freeSlot(_ minutes: Int) -> DateInterval? {
    guard minutes > 0, let end = cal.date(byAdding: .day, value: 7, to: c.now) else { return nil }
    let input = PlanningInput(
      interval: DateInterval(start: c.now, end: end), now: c.now, calendar: cal,
      preferences: c.data.settings.planner, blocks: c.data.blocks.filter { !$0.isDeleted }, events: c.events)
    let need = Double(minutes) * 60
    // Cut out times already offered by other nudges in this pass.
    var free = FreeTime.intervals(input: input)
    for t in claims.taken {
      free = free.flatMap { f -> [DateInterval] in
        guard f.intersects(t), f.end > t.start, t.end > f.start else { return [f] }
        var parts: [DateInterval] = []
        if t.start > f.start { parts.append(DateInterval(start: f.start, end: t.start)) }
        if t.end < f.end { parts.append(DateInterval(start: t.end, end: f.end)) }
        return parts
      }
    }
    guard let gap = free.first(where: { $0.duration >= need }) else { return nil }
    let slot = DateInterval(start: gap.start, duration: need)
    claims.taken.append(slot)
    claims.pending = slot
    return slot
  }
  /// "Free today at 11:00.", "Free Fri at 09:00.": the next time that fits.
  func slotClause(_ minutes: Int) -> String? {
    freeSlot(minutes).map { "Free \(day($0.start, lower: true)) at \(time($0.start))." }
  }

  /// "Garden Design – Unit 7 · Planting plans" → "Garden Design Unit 7".
  static func short(_ title: String) -> String {
    var t = title
    if let r = t.range(of: " · ") { t = String(t[..<r.lowerBound]) }
    t = t.replacingOccurrences(of: " – ", with: " ")
    let trimmed = t.trimmingCharacters(in: .whitespaces)
    return trimmed.isEmpty ? title : trimmed
  }
  /// Short sentences side by side: what happened, then what you can do.
  static func join(_ sentences: [String?]) -> String { sentences.compactMap { $0 }.joined(separator: " ") }

  /// The task's own due date, else its milestone's.
  func deadline(_ t: TaskItem?) -> Date? {
    guard let t else { return nil }
    return t.dueDate ?? t.milestoneId.flatMap { id in c.data.milestones.first { $0.id == id && !$0.isDeleted } }?.dueDate
  }
  /// Times the task's blocks (or the block itself) were moved by applied changes.
  func moves(block: Block?, task: UUID?) -> Int {
    let mine = c.data.blocks.filter { !$0.isDeleted && ($0.id == block?.id || (task != nil && $0.taskId == task)) }
    return mine.map { $0.moveCount ?? 0 }.max() ?? 0
  }
  /// Focus minutes logged on a block (its own sessions, or the task's sessions inside it).
  func focused(on b: Block) -> Int {
    c.data.sessions.filter { s in
      !s.isDeleted
        && (s.blockId == b.id || (s.taskId != nil && s.taskId == b.taskId && s.start < b.end && (s.end ?? c.now) > b.start))
    }.map { Int(TimeCredit.workSeconds($0, now: c.now) / 60) }.reduce(0, +)
  }
}

/// Deterministic triggers. Pure functions of the current data: nothing is learned from usage.
public enum NudgeRules {
  public static func evaluate(_ c: NudgeContext) -> [Nudge] {
    let cal = c.calendar
    let now = c.now
    let d = c.data
    let today = cal.dateInterval(of: .day, for: now)!
    let dayKey = String(Int(today.start.timeIntervalSince1970))
    let blocks = d.blocks.filter { !$0.isDeleted }
    let sessions = d.sessions.filter { !$0.isDeleted }
    let tasks = d.tasks.filter { !$0.isDeleted }
    let hours = d.settings.planner.hours(on: today.start, calendar: cal)
    let minuteOfDay = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
    // The work window that holds `now`: yesterday's when an overnight window is still open (or just closed), else today's.
    let workWindow: DateInterval = {
      let todays = hours.window(on: today.start, calendar: cal)
      guard now < todays.start,
        let y = cal.date(byAdding: .day, value: -1, to: today.start)
      else { return todays }
      let last = d.settings.planner.hours(on: y, calendar: cal).window(on: y, calendar: cal)
      return last.end > today.start ? last : todays
    }()
    func touched(_ b: Block) -> Bool {
      b.completedAt != nil
        || sessions.contains {
          $0.blockId == b.id || ($0.taskId != nil && $0.taskId == b.taskId && $0.start < b.end
            && ($0.end ?? now) > b.start)
        }
    }
    // Owner rule: a past block is replanned unless ticked off; finished sessions don't hold it.
    // A session running on it right now still counts.
    func heldForReplan(_ b: Block) -> Bool {
      b.completedAt != nil || sessions.contains { $0.blockId == b.id && $0.end == nil }
    }
    var out: [Nudge] = []
    let ev = NudgeEvidence(c: c)

    // Top Thing still open after midday, with no time left for it today. It takes the first free time, before the
    // cards below offer that time to anything else.
    let top = minuteOfDay < 13 * 60 ? nil : tasks.first { t in
      !t.isDone && t.topThingDay.map { cal.isDate($0, inSameDayAs: now) } == true
        && !sessions.contains { $0.taskId == t.id && today.contains($0.start) }
        && !blocks.contains { $0.taskId == t.id && $0.completedAt == nil && $0.end > now && today.contains($0.start) }
    }
    let topClause = top.flatMap { ev.slotClause(max(30, BlockLength.required(for: $0))) }
    let topSlot = ev.claims.take()

    // Unticked blocks: ended in the last 3 hours. Focus is optional, so this asks whether the work is done and never
    // says it wasn't started. The "Block ended" card asks first, so this waits 10 minutes.
    for b in blocks
    where [.task, .focus, .routine].contains(b.kind) && b.end.addingTimeInterval(600) <= now
      && b.end > now.addingTimeInterval(-3 * 3600) && !heldForReplan(b)
      && !(b.taskId.flatMap { id in tasks.first { $0.id == id } }.map { $0.isDone || TaskRules.hasHappened($0, now: now, calendar: cal, leavePastEventsAlone: d.settings.planner.leavePastEventsAlone) } ?? false)
    {
      let task = b.taskId.flatMap { id in tasks.first { $0.id == id } }
      let worked = ev.focused(on: b)
      let planned = (ev.days(to: b.start) == 0 ? "" : ev.day(b.start, lower: true) + " at ") + ev.time(b.start)
      let what =
        worked > 0
        ? "You focused for \(TimeFormat.duration(minutes: worked)) of \(TimeFormat.duration(minutes: b.minutes))."
        : "Planned for \(planned)."
      var snapshot = PlanningInput(interval: today, now: now, calendar: cal, preferences: d.settings.planner, tasks: tasks, blocks: blocks, sessions: sessions)
      snapshot.milestones = d.milestones
      let need = Int((snapshot.timeLeft(in: b, task: task) ?? b.duration) / 60)
      let detail = NudgeEvidence.join([what, ev.slotClause(need) ?? ev.deadline(task).map(ev.due)])
      out.append(
        Nudge(
          id: "missed.\(b.id)", kind: .missedBlock,
          title: "Did you finish \(NudgeEvidence.short(b.title))?",
          detail: detail,
          actions: [.markDone, .replan, .startFocus],
          fact: CoachFact(
            text: "The block \"\(b.title)\" ended and isn’t ticked off. \(detail)",
            plainText: "A block ended and isn’t ticked off. \(detail)",
            goalIDs: b.goalId.map { [$0] } ?? [], taskIDs: b.taskId.map { [$0] } ?? [],
            blockIDs: [b.id]),
          blockID: b.id, taskID: b.taskId, goalID: b.goalId, weight: 70))
      out[out.count - 1].slot = ev.claims.take()
    }

    // A block 10+ minutes in with no focus session. Only for people who chose to start each task with focus: anyone
    // else may well be working on it, and is asked once, when its time ends.
    for b in blocks
    where d.settings.focus.atTaskStart == .focus && [.task, .focus, .routine].contains(b.kind) && b.start.addingTimeInterval(600) <= now && b.end > now
      && !touched(b) && !(b.taskId.flatMap { id in tasks.first { $0.id == id } }?.isDone ?? false)
    {
      let task = b.taskId.flatMap { id in tasks.first { $0.id == id } }
      let left = max(0, Int(b.end.timeIntervalSince(now) / 60))
      let detail = "Planned for \(ev.time(b.start)). \(TimeFormat.duration(minutes: left)) left before \(ev.time(b.end))."
      out.append(
        Nudge(
          id: "late.\(b.id)", kind: .lateStart, title: "Time for \(NudgeEvidence.short(b.title))",
          detail: detail,
          actions: [.underway, .startFocus, .replan],
          fact: CoachFact(
            text: "The block \"\(b.title)\" should be under way. \(detail)",
            plainText: "A block should be under way. \(detail)",
            goalIDs: b.goalId.map { [$0] } ?? [], taskIDs: b.taskId.map { [$0] } ?? [],
            blockIDs: [b.id]),
          blockID: b.id, taskID: b.taskId, goalID: b.goalId, weight: 75))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Overdue: past its due date, not done, nothing planned for it. Once a day per task.
    // A repeating reminder leaves one open copy per missed day: only the newest asks for time.
    var newest: [String: TaskItem] = [:]
    func series(_ t: TaskItem) -> String { t.title.lowercased() + "|" + t.notes + "|" + (t.goalId?.uuidString ?? "") }
    for t in tasks where !t.isDone && t.habitId == nil {
      guard let due = t.dueDate, due < now else { continue }
      if let other = newest[series(t)], (other.dueDate!, other.id.uuidString) >= (due, t.id.uuidString) { continue }
      newest[series(t)] = t
    }
    for t in tasks
    where !t.isDone && t.habitId == nil && !TaskRules.hasHappened(t, now: now, calendar: cal, leavePastEventsAlone: d.settings.planner.leavePastEventsAlone) && (t.dueDate.map { $0 < now } ?? false) && newest[series(t)]?.id == t.id
      && !blocks.contains(where: { $0.taskId == t.id && $0.completedAt == nil && $0.end > now })
    {
      let due = t.dueDate!
      let need = BlockLength.required(for: t)
      let day = ev.days(to: due) == 0 ? "Due today." : ev.days(to: due) == -1 ? "Due yesterday." : NudgeEvidence.stop("Due \(ev.date(due))")
      let detail = NudgeEvidence.join([day + " Not scheduled.", ev.slotClause(max(15, need))])
      out.append(
        Nudge(
          id: "overdue.\(t.id).\(dayKey)", kind: .overdueTask, title: "Schedule \(NudgeEvidence.short(t.title))",
          detail: detail,
          actions: [.replan, .startFocus],
          fact: CoachFact(
            text: "The task \"\(t.title)\" is past its due date and not planned. \(detail)",
            plainText: "A task is past its due date and not planned. \(detail)",
            goalIDs: t.goalId.map { [$0] } ?? [], taskIDs: [t.id], blockIDs: []),
          blockID: nil, taskID: t.id, goalID: t.goalId, weight: 65))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Overrun: a running session past its block's end by 10+ minutes.
    for s in sessions where s.end == nil {
      guard let b = blocks.first(where: { $0.id == s.blockId }),
        now > b.end.addingTimeInterval(600)
      else { continue }
      let over = Int(now.timeIntervalSince(b.end) / 60)
      out.append(
        Nudge(
          id: "overrun.\(b.id)", kind: .overrunBlock, title: "\(b.title) is \(TimeFormat.duration(minutes: over)) over",
          detail: "Move the rest of today?", actions: [.replan],
          fact: CoachFact(
            text: "The focus session for \"\(b.title)\" is \(over) minutes past its planned end.",
            plainText: "A focus session is \(over) minutes past its planned end.",
            goalIDs: b.goalId.map { [$0] } ?? [], taskIDs: b.taskId.map { [$0] } ?? [],
            blockIDs: [b.id]),
          blockID: b.id, taskID: b.taskId, goalID: b.goalId, weight: 90))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Goals falling behind pace.
    // Kind-aware: a keep-up goal needs a check-in, not an hour (Today's goal asks handle it); paused goals and
    // outcomes past their exams have nothing to protect time for.
    // A finished season's goals are over too: what is left of them is moved over or let go when the next season starts.
    let over = Set(d.seasons.filter { !$0.isDeleted && $0.end <= now }.map(\.id))
    for g in d.goals
    where !g.isDeleted && !g.archived && !g.isCompleted && !g.isSupportArea && !g.isPaused && g.goalKind != .keepUp
      && !(g.seasonId.map(over.contains) ?? false)
      && !(g.goalKind == .outcome
        && OutcomeTimeline.phase(goal: g, milestones: d.milestones, now: now, calendar: cal) != .preparing)
      && [.behind, .offTrack].contains(c.goalStatuses[g.id])
    {
      // Outcomes count down to their next exam (topics have no dates).
      let marks = g.goalKind == .outcome
        ? OutcomeTimeline.nextExam(goal: g, milestones: d.milestones, now: now, calendar: cal).map { [$0] } ?? []
        : d.milestones.filter { !$0.isDeleted && $0.goalId == g.id }
      let pace = c.trajectories[g.id]
      let behind = pace.flatMap { Analytics.behindText(progress: $0.progressFraction, expected: $0.expectedFraction) }
      // Ahead on progress but short on hours: say so, instead of a gap that isn't there.
      let short = pace.flatMap {
        $0.plannedHours > 0 && $0.doneHours < $0.plannedHours
          ? "\(TimeFormat.progress(doneHours: $0.doneHours, plannedHours: $0.plannedHours)) done this week." : nil
      }
      let next = marks.filter { !$0.isDone }.sorted {
        ($0.dueDate ?? .distantFuture, $0.order) < ($1.dueDate ?? .distantFuture, $1.order)
      }.first
      func nextClause(named: Bool) -> String? {
        guard let next, let due = next.dueDate else { return nil }
        let fallback = g.goalKind == .outcome ? "the next exam" : "the next milestone"
        let name = named ? NudgeEvidence.short(next.title) : fallback
        return name.prefix(1).uppercased() + name.dropFirst() + " is " + ev.due(due).prefix(1).lowercased() + ev.due(due).dropFirst()
      }
      let slot = ev.slotClause(60)
      // One reason, then the next free time.
      func detail(named: Bool) -> String {
        NudgeEvidence.join([behind.map { $0 + "." } ?? short ?? nextClause(named: named) ?? "No time booked this week.", slot])
      }
      let shown = detail(named: true)
      let status = g.goalKind == .keepUp ? "out of its range" : c.goalStatuses[g.id]!.word.lowercased()
      out.append(
        Nudge(
          id: "behind.\(g.id).\(dayKey)", kind: .goalBehind, title: "Book 1 h for \(g.title)",
          detail: shown,
          actions: [.protectSlot, .replan],
          fact: CoachFact(
            text: "The goal \"\(g.title)\" is \(status). \(shown)",
            plainText: "A goal is \(status). \(detail(named: false))", goalIDs: [g.id]),
          blockID: nil, taskID: nil, goalID: g.id,
          weight: g.priority == .must ? 60 : 45))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Overbooked day: what's left to do exceeds what's left of the current work window.
    let window = workWindow
    let end = max(now, window.end)
    let remaining = Int(end.timeIntervalSince(now) / 60)
    func clipped(_ s: Date, _ e: Date) -> Int {
      max(0, Int((min(e, end).timeIntervalSince(max(s, now))) / 60))
    }
    let booked =
      blocks.filter { $0.completedAt == nil && !$0.kind.isReservation }.map {
        clipped($0.start, $0.end)
      }.reduce(0, +)
      + c.events.filter { !$0.isAllDay }.map { clipped($0.start, $0.end) }.reduce(0, +)
    if now < window.end, booked > remaining + 30 {
      out.append(
        Nudge(
          id: "overbooked.\(dayKey)", kind: .overbookedDay,
          title: "Today is \(TimeFormat.duration(minutes: booked - remaining)) over",
          detail: "Move what won’t fit to another day?", actions: [.replan],
          fact: CoachFact(
            text: "Today has \(booked) minutes booked and \(remaining) left in the workday.",
            plainText: "Today has \(booked) minutes booked and \(remaining) left in the workday."),
          blockID: nil, taskID: nil, goalID: nil, weight: 80))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Light day: hours free while a goal still needs time this week, or work is due soon. The opposite of overbooked.
    if let light = c.lightDay, let nudge = lightNudge(light, d, ev) {
      // Its button already books time for that goal today, so a second card doesn't ask for it.
      let filled = Set(light.plan.ops.compactMap { op in op.after.flatMap { b in b.goalId ?? tasks.first { $0.id == b.taskId }?.goalId } })
      out.removeAll { $0.kind == .goalBehind && $0.goalID.map(filled.contains) == true }
      out.append(nudge)
    }

    if let top {
      let detail = NudgeEvidence.join(["Your Top Thing. Not ticked off yet.", topClause])
      out.append(
        Nudge(
          id: "top.\(top.id).\(dayKey)", kind: .untouchedTopThing,
          title: "Start \(NudgeEvidence.short(top.title))",
          detail: detail, actions: [.startFocus, .protectSlot, .markDone],
          fact: CoachFact(
            text: "Today’s Top Thing is \"\(top.title)\". \(detail)",
            plainText: detail,
            goalIDs: top.goalId.map { [$0] } ?? [], taskIDs: [top.id]),
          blockID: nil, taskID: top.id, goalID: top.goalId, weight: 85))
      out[out.count - 1].slot = topSlot
    }

    // End of the work window with no daily sync. Overnight hours close after midnight, so the
    // prompt runs from 15 minutes before the window ends until 3 hours after it (or midnight for
    // same-day hours), never the next morning.
    let syncFrom = window.end.addingTimeInterval(-15 * 60)
    let syncUntil =
      d.settings.planner.hours(on: window.start, calendar: cal).isOvernight
      ? window.end.addingTimeInterval(ReviewSchedule.lateGrace)
      : cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: window.start))!
    // A review saved just after last night's late hours was about last night, not today.
    let syncSince = max(cal.startOfDay(for: window.start), min(window.start, syncUntil.addingTimeInterval(-86400)))
    if now >= syncFrom, now < syncUntil,
      !d.reflections.contains(where: {
        !$0.isDeleted && $0.kind == .daily && $0.date >= syncSince && $0.date <= now
      })
    {
      out.append(
        Nudge(
          id: "sync.\(dayKey)", kind: .noDailySync, title: "Daily review",
          detail: "Close today and plan tomorrow.", actions: [.openSync],
          fact: CoachFact(
            text: "The workday is ending and the daily review isn’t done.",
            plainText: "The workday is ending and the daily review isn’t done."),
          blockID: nil, taskID: nil, goalID: nil, weight: 50))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Count missed sessions separately from explicit moves.
    let week = now.addingTimeInterval(-7 * 86400)
    let slipped = Dictionary(
      grouping: blocks.filter {
        $0.taskId != nil && $0.end <= now && $0.start >= week && !touched($0)
      }, by: { $0.taskId! })
    let moved = Dictionary(grouping: blocks.filter { $0.taskId != nil && ($0.moveCount ?? 0) >= 3 }, by: { $0.taskId! })
    for t in tasks where !t.isDone {
      let id = t.id
      let misses = slipped[id]?.count ?? 0
      let moves = moved[id]?.compactMap(\.moveCount).max() ?? 0
      guard misses >= 3 || moves >= 3 else { continue }
      let title = moves >= 3 ? "\(t.title) has moved \(moves) times" : "\(t.title) was missed \(misses) times"
      let record = moves >= 3 ? "Moved \(moves) times" : "Missed \(misses) times"
      out.append(
        Nudge(
          id: "resched.\(id).\(dayKey)", kind: .repeatedReschedules,
          title: title,
          detail: "Start with 25 min?",
          actions: [.protectSlot, .startFocus],
          fact: CoachFact(
            text: "The task \"\(t.title)\" · \(record).",
            plainText: "A task · \(record).",
            goalIDs: t.goalId.map { [$0] } ?? [], taskIDs: [id]),
          blockID: nil, taskID: id, goalID: t.goalId, weight: 65))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Meetings within 3 hours with no prep block in the 2 hours before.
    for e in c.events
    where !e.isAllDay && e.start > now && e.start < now.addingTimeInterval(3 * 3600)
      && e.end.timeIntervalSince(e.start) >= 30 * 60
    {
      let window = DateInterval(start: e.start.addingTimeInterval(-7200), end: e.start)
      let prepped = blocks.contains {
        $0.start < window.end && $0.end > window.start
          && ($0.title.localizedCaseInsensitiveContains("prep")
            || $0.title.localizedCaseInsensitiveContains(e.title))
      }
      guard !prepped else { continue }
      out.append(
        Nudge(
          id: "prep.\(e.id)", kind: .meetingWithoutPrep,
          title: "Prepare for \(e.isPrivate ? "a meeting" : e.title)",
          detail: "Starts at \(ev.time(e.start)). Hold 15 min before it?",
          actions: [.protectSlot],
          fact: CoachFact(
            text: "The meeting \"\(e.title)\" at \(ev.time(e.start)) has no prep time.",
            plainText: "A meeting at \(ev.time(e.start)) has no prep time.", eventIDs: [e.id]),
          blockID: nil, taskID: nil, goalID: nil, weight: 75))
      out[out.count - 1].slot = ev.claims.take()
    }

    // Streak risk: focused each of the last 2+ days, nothing today, late afternoon.
    if minuteOfDay >= 16 * 60, !sessions.contains(where: { today.contains($0.start) }) {
      var streak = 0
      var day = cal.date(byAdding: .day, value: -1, to: today.start)!
      while sessions.contains(where: { cal.isDate($0.start, inSameDayAs: day) }) {
        streak += 1
        day = cal.date(byAdding: .day, value: -1, to: day)!
      }
      if streak >= 2 {
        out.append(
          Nudge(
            id: "streak.\(dayKey)", kind: .streakRisk, title: "No focus yet today",
            detail: "You’ve focused \(streak) days in a row.", actions: [.startFocus],
            fact: CoachFact(
              text: "The user has focused \(streak) days in a row and not yet today.",
              plainText: "The user has focused \(streak) days in a row and not yet today."),
            blockID: nil, taskID: nil, goalID: nil, weight: 55))
        out[out.count - 1].slot = ev.claims.take()
      }
    }
    let yesterday = cal.date(byAdding: .day, value: -1, to: today.start)!
    let activeSeasons = Set(d.seasons.filter { !$0.isDeleted && $0.start <= now && now < $0.end }.map(\.id))
    let triggeringNudges = out
    for goal in d.goals where !goal.isDeleted && !goal.isCompleted && !goal.archived && goal.seasonId.map(activeSeasons.contains) == true {
      for obstacle in goal.obstacles ?? [] where !obstacle.plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        let kind: NudgeKind
        switch obstacle.trigger {
        case .missedBlock: kind = .missedBlock
        case .overrun: kind = .overrunBlock
        default: continue
        }
        // The plan rides on the nudge that triggered it (one card per event, not a second card with no action).
        guard let i = out.firstIndex(where: { nudge in
          triggeringNudges.contains { $0.id == nudge.id }
            && nudge.kind == kind && (nudge.goalID ?? tasks.first(where: { $0.id == nudge.taskID })?.goalId) == goal.id
        }) else { continue }
        let plan = obstacle.plan.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !out[i].detail.contains(plan) else { continue }
        out[i] = out[i].with(detail: NudgeEvidence.join([out[i].detail, "Your plan: " + plan + (plan.hasSuffix(".") ? "" : ".")]))
      }
    }
    let rest = hours.isOvernight ? d.settings.planner.anchorDay(containing: now, calendar: cal) : today.start
    if d.settings.planner.restDays?.contains(rest) != true {
      for habit in d.habits ?? [] where !habit.isDeleted && !habit.archived && habit.schedule != .timesPerWeek {
        let effective = HabitStats.withRest(habit, d.settings.planner.restDays, calendar: cal)
        guard !effective.skips.contains(yesterday), !effective.skips.contains(today.start),
              HabitStats.isDue(effective, on: yesterday, calendar: cal),
              HabitStats.isDue(effective, on: today.start, calendar: cal) else { continue }
        var auto = HabitStats.autoValues(
          habit: habit, goals: d.goals, tasks: tasks.filter { $0.habitId == nil }, blocks: blocks, sessions: sessions, calendar: cal)
        for (day, value) in HabitTasks.credits(habit: habit, tasks: tasks, calendar: cal) {
          auto[day] = max(auto[day] ?? 0, value)
        }
        guard !HabitStats.isMet(effective, value: HabitStats.value(effective, on: yesterday, auto: auto)),
              !HabitStats.isMet(effective, value: HabitStats.value(effective, on: today.start, auto: auto)) else { continue }
        out.append(Nudge(
          id: "missed-habit.\(habit.id).\(dayKey)", kind: .missedHabit, title: "\(habit.title) is due today",
          detail: "You missed it yesterday.", actions: [.openHabit],
          fact: CoachFact(text: "A habit was missed yesterday.", plainText: "A habit was missed yesterday."),
          blockID: nil, taskID: nil, goalID: nil, weight: 58))
        out[out.count - 1].habitID = habit.id
      }
    }
    func expiry(_ n: Nudge) -> Date {
      if let id = n.fact.eventIDs.first, let event = c.events.first(where: { $0.id == id }) { return event.start }
      if let id = n.blockID, let block = blocks.first(where: { $0.id == id }), block.end > now { return block.end }
      if let id = n.taskID, let task = tasks.first(where: { $0.id == id }), let due = ev.deadline(task), due > now { return due }
      return n.slot?.start ?? workWindow.end
    }
    return withDirectActions(out).sorted {
      let a = expiry($0), b = expiry($1)
      return a == b ? $0.weight > $1.weight : a < b
    }
  }

  /// "You have 4 h free today": why it matters, and one button that suggests blocks.
  static func lightNudge(_ light: LightDay, _ d: AppData, _ ev: NudgeEvidence) -> Nudge? {
    let goal: Goal?, task: TaskItem?, clause: String
    switch light.reason {
    case .goal(let id, let needs):
      (goal, task) = (d.goals.first { $0.id == id }, nil)
      clause = "still needs \(TimeFormat.duration(minutes: needs)) this week."
    case .due(let id, let date):
      task = d.tasks.first { $0.id == id }
      goal = nil
      let due = ev.due(date)
      clause = "is " + due.prefix(1).lowercased() + due.dropFirst()
    }
    guard let name = goal?.title ?? task?.title else { return nil }
    let title = "You have \(TimeFormat.duration(minutes: light.free)) free today"
    let detail = "\(NudgeEvidence.short(name)) \(clause)"
    return Nudge(
      id: "light.\(Int(light.day.timeIntervalSince1970))", kind: .lightDay, title: title, detail: detail, actions: [.fillDay],
      fact: CoachFact(text: "\(title). \(detail)", plainText: "\(title). \(goal == nil ? "A task" : "A goal") \(clause)",
                      goalIDs: goal.map { [$0.id] } ?? [], taskIDs: task.map { [$0.id] } ?? []),
      blockID: nil, taskID: task?.id, goalID: goal?.id, weight: 73)  // above missed and overdue cards: one tap plans that work too
  }

  /// Buttons that do what the title says: a missed or overdue item gets "Book time" for the time its detail quotes
  /// (Replan stays as the second choice); work that keeps slipping offers "I’m stuck" first.
  static func withDirectActions(_ nudges: [Nudge]) -> [Nudge] {
    nudges.map { n in
      switch n.kind {
      case .missedBlock, .overdueTask:
        guard n.slot != nil, n.taskID != nil || n.blockID != nil, !n.actions.contains(.bookSlot) else { return n }
        // Whether it's done comes before when to do it.
        return n.with(actions: n.actions.first == .markDone ? [.markDone, .bookSlot] + n.actions.dropFirst() : [.bookSlot] + n.actions)
      case .repeatedReschedules:
        guard n.taskID != nil, !n.actions.contains(.unstick) else { return n }
        return n.with(actions: [.unstick] + n.actions)
      default:
        return n
      }
    }
  }
}

/// Remembers which nudges were shown or dismissed. Persisted by the app.
public struct NudgeLedger: Codable, Hashable, Sendable {
  public var deliveries: [Date]?
  public static let individual: Set<NudgeKind> = [.overrunBlock, .lateStart, .meetingWithoutPrep, .missedBlock]
  public mutating func batches(_ candidates: [Nudge], preferences: PlannerPreferences, now: Date, calendar: Calendar) -> [[Nudge]] {
    let working = preferences.remindersOutsideWork == true || preferences.isWorkTime(now, calendar: calendar)
    var sent = (deliveries ?? []).filter { calendar.isDate($0, inSameDayAs: now) }
    shown = shown.filter { calendar.isDate($0.value, inSameDayAs: now) }
    var batches = [[Nudge]]()
    var digest: Int?
    for n in candidates where !dismissed.contains(n.id) && shown[n.id] == nil && (working || n.kind == .lateStart) {
      if !Self.individual.contains(n.kind), let digest {
        batches[digest].append(n)
      } else {
        guard sent.count < Defaults.alertsPerDay else { continue }
        if !Self.individual.contains(n.kind) { digest = batches.count }
        batches.append([n])
        sent.append(now)
      }
      shown[n.id] = now
    }
    deliveries = sent
    return batches
  }

  public var shown: [String: Date] = [:]
  public var dismissed: Set<String> = []
  public init() {}

  public func shownCount(on day: Date, calendar: Calendar = AppCalendar.current) -> Int {
    shown.values.filter { calendar.isDate($0, inSameDayAs: day) }.count
  }

  /// Nudges to show now: already-shown ones today stay; new ones respect quiet hours and the daily cap.
  public mutating func admit(
    _ nudges: [Nudge], settings: ProactiveSettings, now: Date, calendar: Calendar = AppCalendar.current,
    uncapped: Set<NudgeKind> = []
  ) -> (visible: [Nudge], fresh: [Nudge]) {
    shown = shown.filter { now.timeIntervalSince($0.value) < 3 * 86400 }
    var visible: [Nudge] = []
    var fresh: [Nudge] = []
    for n in nudges where !dismissed.contains(n.id) {
      if let at = shown[n.id], calendar.isDate(at, inSameDayAs: now) {
        visible.append(n)
      } else if !settings.isQuiet(now, calendar: calendar),
        uncapped.contains(n.kind) || shownCount(on: now, calendar: calendar) < settings.maxPerDay
      {
        shown[n.id] = now
        visible.append(n)
        fresh.append(n)
      }
    }
    return (visible, fresh)
  }
}

// MARK: - What’s changed

public struct CatchUpSummary: Sendable {
  public var completedBlocks: [String] = []
  public var missedBlocks: [String] = []
  public var completedTasks: [String] = []
  public var newTasks: [String] = []
  public var focusMinutes = 0
  public var since: Date
  public var isQuiet: Bool {
    completedBlocks.isEmpty && missedBlocks.isEmpty && completedTasks.isEmpty && newTasks.isEmpty
      && focusMinutes == 0
  }
  public var lines: [String] {
    var out: [String] = []
    if !completedTasks.isEmpty { out.append("Done: " + completedTasks.joined(separator: ", ")) }
    if !missedBlocks.isEmpty { out.append("Missed: " + missedBlocks.joined(separator: ", ")) }
    if focusMinutes > 0 { out.append(TimeFormat.duration(minutes: focusMinutes) + " focused") }
    if !newTasks.isEmpty { out.append("New: " + newTasks.joined(separator: ", ")) }
    return out
  }

  // Focus minutes are reported separately. Only a tick confirms completion.
  private static func outcomes(_ d: AppData, in range: DateInterval) -> [(Block, Bool)] {
    let running = Set(d.sessions.filter { !$0.isDeleted && $0.end == nil }.compactMap(\.blockId))
    let closed = Set(d.tasks.filter { $0.isDeleted || $0.isDone || TaskRules.hasHappened($0, now: range.end, leavePastEventsAlone: d.settings.planner.leavePastEventsAlone) }.map(\.id))
    return d.blocks.compactMap { b in
      guard !b.isDeleted, !b.kind.isReservation, b.kind != .review, range.contains(b.end) else { return nil }
      if b.completedAt != nil { return (b, true) }
      guard !running.contains(b.id), b.taskId.map(closed.contains) != true else { return nil }
      return (b, false)
    }
  }

  public static func since(_ since: Date, data d: AppData, now: Date) -> CatchUpSummary {
    var s = CatchUpSummary(since: since)
    let range = DateInterval(start: min(since, now), end: now)
    for (block, done) in outcomes(d, in: range) {
      if done { s.completedBlocks.append(block.title) } else { s.missedBlocks.append(block.title) }
    }
    // Tasks made by habits are left out: habits have their own screen and nudges.
    s.completedTasks = d.tasks.filter { t in !t.isDeleted && t.habitId == nil && t.completedAt.map(range.contains) == true }
      .map(\.title)
    s.newTasks = d.tasks.filter { !$0.isDeleted && !$0.isDone && $0.habitId == nil && range.contains($0.createdAt) }.map(
      \.title)
    s.focusMinutes = Int((TimeCredit.focusHours(d.sessions, in: range, now: now) * 60).rounded())
    return s
  }

  public func facts(data d: AppData, now: Date) -> [CoachFact] {
    let range = DateInterval(start: min(since, now), end: now)
    var out: [CoachFact] = []
    for (b, done) in Self.outcomes(d, in: range) {
      let verb = done ? "done" : "missed"
      out.append(
        CoachFact(
          text: "Block \"\(b.title)\" \(verb).", plainText: "A block was \(verb).",
          goalIDs: b.goalId.map { [$0] } ?? [], taskIDs: b.taskId.map { [$0] } ?? [],
          blockIDs: [b.id]))
    }
    for t in d.tasks where !t.isDeleted && t.habitId == nil && t.completedAt.map(range.contains) == true {
      out.append(
        CoachFact(
          text: "Task \"\(t.title)\" completed.", plainText: "A task was completed.",
          goalIDs: t.goalId.map { [$0] } ?? [], taskIDs: [t.id]))
    }
    if focusMinutes > 0 {
      out.append(
        CoachFact(
          text: "\(focusMinutes) minutes of focus.", plainText: "\(focusMinutes) minutes of focus."))
    }
    return out
  }
}
