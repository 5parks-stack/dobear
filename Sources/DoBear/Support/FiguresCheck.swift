// Checks the app's own sums. Compiled for tests and for the checking build (`-DFIGURES`), never in the normal download.
#if DEBUG || FIGURES
import Combine
import DoBearCore
import DoBearPlanner
import Foundation

/// Every figure the screens show, read through the functions those screens call, beside the same figures worked out a
/// second way (`FiguresByHand`). A figure missing from `byHand` has no second calculation. Times are minutes.
@MainActor struct FiguresCheck {
  let shown: [String: Double]
  let byHand: [String: Double]

  /// "Goals: Gym: done this week shows 60, should be 90".
  var wrong: [String] {
    byHand.keys.sorted().compactMap { key in
      guard let should = byHand[key] else { return nil }
      guard let is_ = shown[key] else { return "\(key) is missing, should be \(Self.text(should))" }
      return abs(is_ - should) > Self.tolerance(key) ? "\(key) shows \(Self.text(is_)), should be \(Self.text(should))" : nil
    }
  }
  /// Free time is cut at "now", which is rarely on a whole minute.
  private static func tolerance(_ key: String) -> Double { key.hasSuffix(": free") || key.hasSuffix(": passed") ? 1.01 : 0.11 }
  static func text(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }

  /// The figures that differ from an earlier check: [name: change].
  func changes(since old: FiguresCheck) -> [String: Double] {
    var out = [String: Double]()
    for key in Set(shown.keys).union(old.shown.keys) {
      let change = (shown[key] ?? 0) - (old.shown[key] ?? 0)
      if abs(change) > 0.11 { out[key] = change }
    }
    return out
  }

  static let days = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
  static func dayName(_ date: Date, _ cal: Calendar) -> String { days[(cal.component(.weekday, from: date) + 5) % 7] }

  init(_ env: AppEnvironment) {
    let store = env.store, cal = env.calendar, now = AppClock.now
    let week = cal.dateInterval(of: .weekOfYear, for: now)!, today = env.todayWorkDay
    var s = [String: Double]()

    // Today, the menu bar and the calendar's day bars.
    func load(_ name: String, _ day: Date) {
      let l = DayLoad(day: day, env: env)
      s["\(name): free"] = Double(l.free); s["\(name): planned"] = Double(l.planned); s["\(name): done"] = Double(l.done)
      s["\(name): passed"] = Double(l.passed); s["\(name): work hours left after meetings"] = Double(l.open)
    }
    load("Today", today)
    var day = week.start
    while day < week.end { load("Calendar \(Self.dayName(day, cal))", day); day = cal.date(byAdding: .day, value: 1, to: day)! }
    let todays = store.blocks(in: env.todaySpan).filter { !$0.kind.isReservation }
    s["Today: blocks done"] = Double(todays.filter { $0.completedAt != nil }.count)
    s["Today: blocks"] = Double(todays.count)

    // Goals, the goal page, support areas and Insights.
    let goals = store.goals.filter { !$0.archived }
    let rows = InsightPlanComparison(goals: goals, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions, weeks: [week], now: now).rows
    let recap = env.recapStats()
    for goal in goals {
      let t = env.trajectory(goal), name = goal.title
      s["Goals: \(name): done this week"] = t.doneHours * 60
      s["Goals: \(name): planned this week"] = t.plannedHours * 60
      s["Goals: \(name): done in all"] = t.totalHours * 60
      s["Goals: \(name): progress %"] = Double(Percent.whole(t.progressFraction))
      s["Goals: \(name): expected %"] = Double(Percent.whole(t.expectedFraction))
      s["Support area: \(name): done this week"] = SupportHours.hours(goal: goal.id, blocks: store.blocks, sessions: store.sessions, tasks: store.tasks, week: week) * 60
      if let row = rows.first(where: { $0.goalId == goal.id }) {
        s["Insights: \(name): done this week"] = row.actualHours * 60
        s["Insights: \(name): planned so far this week"] = row.plannedHours * 60
      }
      if let season = store.data.seasons.first(where: { $0.id == goal.seasonId }) {
        s["Goal page: \(name): done this season"] = 60 * GoalPage.burnUp(goal: goal, season: season, milestones: store.milestones, tasks: store.tasks,
          blocks: store.blocks, sessions: store.sessions, today: now, calendar: cal).doneHours
        if season.id == env.displayedSeason?.id, let recap { s["Season recap: \(name): done this season"] = recap.minutesByGoal[goal.id].map { Double($0) } ?? 0 }
      }
    }
    if let recap { s["Season recap: focus"] = recap.focusedHours * 60 }

    // Reviews and Insights totals.
    let todayStart = cal.startOfDay(for: today)
    let reviews = [("Weekly review", week, true),
                   ("Daily review", DateInterval(start: todayStart, end: cal.date(byAdding: .day, value: 1, to: todayStart)!), false)]
    for (name, period, weekly) in reviews {
      let r = ReviewDigest(env: env, store: store, period: period, weekly: weekly)
      s["\(name): planned"] = r.plannedHours * 60; s["\(name): done"] = r.doneHours * 60; s["\(name): focus"] = r.focusHours * 60
      s["\(name): blocks done"] = Double(r.summary.completed.done); s["\(name): blocks counted"] = Double(r.summary.completed.total)
      s["\(name): finished tasks"] = Double(r.wins.count); s["\(name): rolled over"] = Double(r.slipped.count)
    }
    s["Insights: focus this week"] = TimeCredit.focusHours(store.sessions, in: week) * 60
    s["Insights: planned this week"] = Figures.plannedHours(store.blocks, in: week) * 60
    let points = InsightCharts.plannedVsDone(InsightCharts.buckets(.week, in: week, calendar: cal), blocks: store.blocks, tasks: store.tasks, sessions: store.sessions)
    s["Insights chart: planned this week"] = points.reduce(0) { $0 + $1.plannedHours } * 60
    s["Insights chart: done this week"] = points.reduce(0) { $0 + $1.doneHours } * 60
    s["Insights chart: focus by hour"] = InsightCharts.focusHours(sessions: store.sessions, span: week, calendar: cal).reduce(0) { $0 + $1.minutes }
    let areas = AreaStats.totals(areas: store.settings.areas, goals: store.data.goals, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions, interval: week)
    s["Insights areas: planned this week"] = areas.reduce(0) { $0 + $1.planned } * 60
    s["Insights areas: done this week"] = areas.reduce(0) { $0 + $1.actual } * 60

    // Lists, habits and milestones.
    for list in store.settings.smartListsOrDefault { s["Sidebar: \(list.name)"] = Double(SearchData.count(list.query, env: env)) }
    s["Tasks: overdue"] = Double(TaskBuckets.current(env).overdue.count)
    s["Sidebar: overdue"] = Double(SearchData.count("is:overdue", env: env))
    s["Tasks: open"] = Double(store.tasks.filter { !$0.isDone && $0.habitId == nil }.count)
    for habit in store.habits where !habit.archived {
      s["Habits: \(habit.title): today"] = HabitStats.value(habit, on: cal.startOfDay(for: today), auto: env.habitAuto(habit))
      s["Habits: \(habit.title): streak"] = Double(env.habitSummary(habit).current)
    }
    s["Goals: milestones reached"] = Double(store.milestones.filter(\.isDone).count)
    shown = s
    byHand = FiguresByHand(env).figures
  }
}

/// The same figures the slow, plain way: walk the clock minute by minute and ask what each minute was. It shares no
/// adding-up code with the app (`Figures`, `TimeCredit`, `DayLoad`), so a mistake there shows up as a difference.
@MainActor private struct FiguresByHand {
  private(set) var figures = [String: Double]()
  private let env: AppEnvironment
  private let tasks: [UUID: TaskItem]
  private let blocks: [Block], sessions: [FocusSession]
  private var cal: Calendar { env.calendar }
  /// Work done: whose it is, when, and how many minutes count.
  private struct Piece { let goal: UUID?; let start, end: Date; let minutes: Double }

  init(_ env: AppEnvironment) {
    self.env = env
    let data = env.store.data
    tasks = Dictionary(uniqueKeysWithValues: data.tasks.filter { $0.deletedAt == nil }.map { ($0.id, $0) })
    blocks = data.blocks.filter { $0.deletedAt == nil && $0.end > $0.start }
    sessions = data.sessions.filter { $0.deletedAt == nil && $0.end != nil && $0.end! > $0.start }
    let now = AppClock.now, week = env.calendar.dateInterval(of: .weekOfYear, for: now)!
    let today = env.calendar.startOfDay(for: env.todayWorkDay)
    let day = DateInterval(start: today, end: env.calendar.date(byAdding: .day, value: 1, to: today)!)

    dayParts("Today", today, now)
    var d = week.start
    while d < week.end { dayParts("Calendar \(FiguresCheck.dayName(d, cal))", d, now); d = cal.date(byAdding: .day, value: 1, to: d)! }

    let done = pieces()
    func did(_ goal: UUID?, _ from: Date, _ to: Date) -> Double {
      done.filter { goal == nil || $0.goal == goal }.reduce(0) { $0 + part($1, from, to) }
    }
    let goals = data.goals.filter { $0.deletedAt == nil && !$0.archived }
    for goal in goals {
      let n = goal.title, inWeek = did(goal.id, week.start, week.end), planned = plannedMinutes(goal.id, week.start, week.end)
      for screen in ["Goals", "Support area"] { figures["\(screen): \(n): done this week"] = inWeek }
      figures["Goals: \(n): planned this week"] = planned
      figures["Goals: \(n): done in all"] = did(goal.id, .distantPast, .distantFuture)
      if !goal.isSupportArea {
        figures["Insights: \(n): done this week"] = inWeek
        figures["Insights: \(n): planned so far this week"] = blocks.filter { $0.goalId == goal.id && !isContainer($0) }
          .reduce(0) { $0 + shared($1.start, $1.end, week.start, $1.completedAt != nil ? week.end : now) }
      }
      if let season = data.seasons.first(where: { $0.id == goal.seasonId }) {
        let window = GoalPage.window(goal: goal, season: season, calendar: cal)
        figures["Goal page: \(n): done this season"] = did(goal.id, window.start, window.end)
      }
    }
    for (name, span) in [("Weekly review", week), ("Daily review", day)] {
      figures["\(name): planned"] = plannedMinutes(nil, span.start, span.end)
      figures["\(name): done"] = did(nil, span.start, span.end)
      figures["\(name): focus"] = focusMinutes(span.start, span.end)
      let inside = blocks.filter { !isContainer($0) && $0.start >= span.start && $0.start < span.end }
      let counted = inside.filter { b in b.completedAt != nil || (b.end <= now && (b.taskId != nil || (b.moveCount ?? 0) == 0)) }
      figures["\(name): blocks done"] = Double(counted.filter { $0.completedAt != nil }.count)
      figures["\(name): blocks counted"] = Double(counted.count)
      figures["\(name): finished tasks"] = Double(tasks.values.filter { t in t.completedAt.map { $0 >= span.start && $0 < span.end } ?? false }.count)
    }
    figures["Insights: focus this week"] = figures["Weekly review: focus"]
    for name in ["Insights: planned this week", "Insights chart: planned this week", "Insights areas: planned this week"] { figures[name] = figures["Weekly review: planned"] }
    for name in ["Insights chart: done this week", "Insights areas: done this week"] { figures[name] = figures["Weekly review: done"] }
    if let season = env.displayedSeason { figures["Season recap: focus"] = focusMinutes(season.start, season.end) }
    // Past its due day, or booked and every booking has gone by unticked.
    let late = tasks.values.filter { t in
      guard t.completedAt == nil && t.habitId == nil else { return false }
      if let due = t.dueDate, due < today { return true }
      let own = blocks.filter { $0.taskId == t.id && $0.completedAt == nil && !isContainer($0) && $0.kind != .review }
      return !own.isEmpty && own.allSatisfy { b in b.end <= now && !data.sessions.contains { $0.deletedAt == nil && $0.end == nil && ($0.taskId == t.id || $0.blockId == b.id) } }
    }
    figures["Tasks: overdue"] = Double(late.count); figures["Sidebar: overdue"] = Double(late.count)
    figures["Goals: milestones reached"] = Double(data.milestones.filter { $0.deletedAt == nil && $0.isDone }.count)
  }

  /// Holds and protected time are room for work, not work.
  private func isContainer(_ b: Block) -> Bool { b.kind == .hold || b.kind == .protected }
  private func minutes(_ a: Date, _ b: Date) -> Double { max(0, b.timeIntervalSince(a) / 60) }
  private func shared(_ a: Date, _ b: Date, _ from: Date, _ to: Date) -> Double { minutes(max(a, from), min(b, to)) }
  private func part(_ p: Piece, _ from: Date, _ to: Date) -> Double {
    let length = minutes(p.start, p.end)
    return length > 0 ? p.minutes * shared(p.start, p.end, from, to) / length : 0
  }

  /// Each minute of the work day is a meeting, a meal, done, planned, gone or free: the first that fits.
  private mutating func dayParts(_ name: String, _ day: Date, _ now: Date) {
    let prefs = env.store.settings.planner
    let hours = prefs.hours(on: day, calendar: cal).window(on: day, calendar: cal)
    var free = 0.0, planned = 0.0, done = 0.0, passed = 0.0
    if prefs.isWorking(day, calendar: cal) {
      let events = env.input(DateInterval(start: day, duration: 2 * 86400)).events
      let meals = prefs.protectedMeals(in: hours, calendar: cal, events: events, blocks: env.store.blocks).map(\.1)
      let near = blocks.filter { $0.end > hours.start && $0.start < hours.end && $0.kind != .hold }
      let holds = blocks.filter { $0.end > hours.start && $0.start < hours.end && $0.kind == .hold }
      let busy = events.filter { $0.available != true && (!$0.isAllDay || $0.busyAllDay == true) && $0.end > hours.start && $0.start < hours.end }
      var minute = hours.start
      while minute < hours.end {
        let t = minute.addingTimeInterval(30)
        minute = minute.addingTimeInterval(60)
        if busy.contains(where: { $0.start <= t && t < $0.end }) || meals.contains(where: { $0.start <= t && t < $0.end })
          || holds.contains(where: { $0.start <= t && t < $0.end }) { continue }
        let here = near.filter { $0.start <= t && t < $0.end }
        if here.contains(where: { $0.completedAt != nil }) { done += 1 } else if !here.isEmpty { planned += 1 } else if t < now { passed += 1 } else { free += 1 }
      }
    }
    for (part, value) in [("free", free), ("planned", planned), ("done", done), ("passed", passed), ("work hours left after meetings", free + planned + done + passed)] {
      figures["\(name): \(part)"] = value
    }
  }

  private func plannedMinutes(_ goal: UUID?, _ from: Date, _ to: Date) -> Double {
    blocks.filter { !isContainer($0) && (goal == nil || $0.goalId == goal) }.reduce(0) { $0 + shared($1.start, $1.end, from, to) }
  }

  /// Work in a session: its length without pauses and Pomodoro breaks. Ticked time isn't focus.
  private func work(_ s: FocusSession) -> Double {
    guard s.credited != true, let end = s.end else { return 0 }
    let active = max(0, end.timeIntervalSince(s.start) - max(0, s.pausedSeconds))
    return (s.pomodoro.map { $0.workSeconds(elapsed: active) } ?? active) / 60
  }
  private func task(of s: FocusSession) -> TaskItem? {
    (s.taskId ?? blocks.first { $0.id == s.blockId }?.taskId).flatMap { tasks[$0] }
  }

  /// Where two sessions overlap, the shared time counts once.
  private func focusMinutes(_ from: Date, _ to: Date) -> Double {
    var total = 0.0, used = Date.distantPast
    for s in sessions.filter({ work($0) > 0 }).sorted(by: { ($0.start, $0.end!) < ($1.start, $1.end!) }) {
      let begin = max(s.start, used)
      if begin < s.end! { total += work(s) / minutes(s.start, s.end!) * shared(begin, s.end!, from, to) }
      used = max(used, s.end!)
    }
    return total
  }

  /// What counts as done. A ticked task counts its planned time, an open one the minutes focused so far; work without a
  /// task counts by the clock, once, whatever overlaps.
  private func pieces() -> [Piece] {
    var out = [Piece]()
    for t in tasks.values {
      let mine = blocks.filter { $0.taskId == t.id }
      let ran = sessions.filter { task(of: $0)?.id == t.id && work($0) > 0 }
      let timed = t.subtasks.filter { $0.estimateMinutes != nil }
      let longest = mine.filter { !isContainer($0) }.map { Double($0.minutes) }.max() ?? 0
      let sum = timed.reduce(0.0) { $0 + Double(max(0, $1.estimateMinutes!)) }
      let split = t.subtasks.contains { $0.progressRole == .doneSoFar }
      let size = timed.isEmpty ? max(Double(t.estimateMinutes), longest) : split ? sum : max(Double(t.estimateMinutes), sum)
      let focused = ran.reduce(0) { $0 + work($1) }
      // (minutes that count, the sessions they came from, the ticked times of a part, when the rest was finished)
      var shares = [(Double, [FocusSession], Date?)](), partTimes = [Int: [Block]]()
      if t.skippedFor != nil {
        shares = [(min(size, focused), ran, nil)]
      } else if timed.isEmpty {
        shares = [(t.completedAt != nil ? size : min(size, max(focused, min(1, max(0, t.progress ?? 0)) * size)), ran, nil)]
      } else {
        for p in timed {
          let own = ran.filter { $0.subtaskId == p.id || ($0.subtaskId == nil && p.progressRole == .doneSoFar) }
          let m = Double(max(0, p.estimateMinutes!)), f = own.reduce(0) { $0 + work($1) }
          let counts = t.completedAt != nil || p.isDone ? m : min(m, f)
          let finished = p.completedAt ?? t.completedAt ?? t.updatedAt
          partTimes[shares.count] = mine.filter { $0.subtaskId == p.id && $0.completedAt != nil && !isContainer($0) }
          shares.append((counts, own, finished))
        }
        // A ticked task counts its whole time; an open one never less than its focus.
        let sofar = shares.reduce(0) { $0 + $1.0 }
        if t.completedAt != nil { if size - sofar > 0.01 { shares.append((size - sofar, [], nil)) } } else if min(size, focused) - sofar > 0.01 {
          var left = min(size, focused) - sofar
          let used = Dictionary(grouping: shares.flatMap { share -> [(UUID, Double)] in
            let f = share.1.reduce(0) { $0 + work($1) }
            return share.1.map { ($0.id, work($0) * (f > share.0 ? share.0 / f : 1)) }
          }, by: \.0).mapValues { $0.reduce(0) { $0 + $1.1 } }
          let spare = ran.map { ($0, max(0, work($0) - (used[$0.id] ?? 0))) }, all = spare.reduce(0) { $0 + $1.1 }
          if all > 0 { for (s, m) in spare where m > 0 { out.append(Piece(goal: t.goalId, start: s.start, end: s.end!, minutes: left * m / all)) }; left = 0 }
          if left > 0 { shares.append((left, [], nil)) }
        }
      }
      for (i, share) in shares.enumerated() where share.0 > 0 {
        let (counts, own, finished) = share
        let f = own.reduce(0) { $0 + work($1) }
        for s in own { out.append(Piece(goal: t.goalId, start: s.start, end: s.end!, minutes: work(s) * (f > counts ? counts / f : 1))) }
        let rest = counts - min(f, counts)
        guard rest > 0.01 else { continue }
        let ticked = partTimes[i] ?? (finished == nil ? mine.filter { $0.completedAt != nil && !isContainer($0) } : [])
        let length = ticked.reduce(0) { $0 + minutes($1.start, $1.end) }
        for b in ticked { out.append(Piece(goal: t.goalId, start: b.start, end: b.end, minutes: rest * minutes(b.start, b.end) / length)) }
        if ticked.isEmpty { let end = finished ?? t.completedAt ?? t.updatedAt; out.append(Piece(goal: t.goalId, start: end.addingTimeInterval(-rest * 60), end: end, minutes: rest)) }
      }
    }
    // Time already spoken for, as (start, end), then the loose work that fits around it.
    var taken = blocks.filter { b in b.completedAt != nil && !isContainer(b) && (b.taskId.flatMap { tasks[$0] }.map { $0.skippedFor == nil } ?? false) }.map { ($0.start, $0.end) }
      + sessions.filter { task(of: $0) != nil && work($0) > 0 }.map { ($0.start, $0.end!) }
    func add(_ goal: UUID?, _ start: Date, _ end: Date, _ value: Double) {
      let cuts = ([start, end] + taken.flatMap { [$0.0, $0.1] }.filter { $0 > start && $0 < end }).sorted()
      for (a, b) in zip(cuts, cuts.dropFirst()) where b > a {
        let middle = a.addingTimeInterval(b.timeIntervalSince(a) / 2)
        if !taken.contains(where: { $0.0 <= middle && middle < $0.1 }) {
          out.append(Piece(goal: goal, start: a, end: b, minutes: value * minutes(a, b) / minutes(start, end)))
        }
      }
      taken.append((start, end))
    }
    for b in blocks.filter({ b in b.completedAt != nil && !isContainer(b) && b.taskId.flatMap { tasks[$0] } == nil })
      .sorted(by: { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }) { add(b.goalId, b.start, b.end, minutes(b.start, b.end)) }
    for s in sessions.filter({ task(of: $0) == nil }).sorted(by: { ($0.start, $0.end!, $0.id.uuidString) < ($1.start, $1.end!, $1.id.uuidString) }) {
      var live = s
      live.credited = nil
      if work(live) > 0 { add(s.goalId ?? blocks.first { $0.id == s.blockId }?.goalId, s.start, s.end!, work(live)) }
    }
    return out
  }
}

/// The checking build's diary: one line in `figures-log.jsonl`, beside the planner, for each thing the user does. It says
/// what was done, every figure that moved, and any figure that differs from the second calculation. It stays on this Mac.
@MainActor final class FiguresLog {
  static let shared = FiguresLog()
  private struct Line: Encodable { let time: String, did: [String], moved: [String: Double], wrong: [String], shown: [String: Double]? }
  private var last: FiguresCheck?, data: AppData?, events: [ExternalEvent] = []
  private var watching = Set<AnyCancellable>()
  private var file: URL?

  func attach(_ env: AppEnvironment, folder: URL) {
    guard watching.isEmpty else { return }
    file = folder.appendingPathComponent("figures-log.jsonl")
    env.store.$data.map { _ in () }.merge(with: env.$events.map { _ in () })
      .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
      .sink { [weak self, weak env] in env.map { self?.note($0) } }.store(in: &watching)
    // Free time shrinks as the day goes on. Catching up each minute keeps that out of the next line.
    Timer.publish(every: 60, on: .main, in: .common).autoconnect()
      .sink { [weak self, weak env] _ in env.map { self?.note($0, quiet: true) } }.store(in: &watching)
  }

  func note(_ env: AppEnvironment, quiet: Bool = false) {
    let now = FiguresCheck(env), did = data.map { Self.changes(from: $0, to: env.store.data, events, env.events, env.calendar) } ?? ["Opened"]
    let moved = last.map { now.changes(since: $0) } ?? [:]
    let first = last == nil, newlyWrong = now.wrong != (last?.wrong ?? [])
    defer { last = now; data = env.store.data; events = env.events }
    guard first || newlyWrong || (!quiet && !(did.isEmpty && moved.isEmpty)) else { return }
    write(Line(time: Date().formatted(.iso8601), did: did.isEmpty ? ["Time passed or a setting changed"] : did, moved: moved, wrong: now.wrong, shown: first ? now.shown : nil))
  }

  private func write(_ line: Line) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    guard let file, var json = try? encoder.encode(line) else { return }
    json.append(0x0A)
    if let handle = try? FileHandle(forWritingTo: file) { _ = try? handle.seekToEnd(); try? handle.write(contentsOf: json); try? handle.close() } else { try? json.write(to: file) }
  }

  /// What the user did, in words. Events from other calendars show only their times.
  static func changes(from a: AppData, to b: AppData, _ oldEvents: [ExternalEvent], _ newEvents: [ExternalEvent], _ cal: Calendar) -> [String] {
    var out = [String]()
    let goal = Dictionary(b.goals.map { ($0.id, $0.title) }, uniquingKeysWith: { x, _ in x })
    func time(_ s: Date, _ e: Date) -> String {
      let c = cal.dateComponents([.hour, .minute], from: s), d = cal.dateComponents([.hour, .minute], from: e)
      return String(format: "%@ %02d:%02d-%02d:%02d", FiguresCheck.dayName(s, cal), c.hour!, c.minute!, d.hour!, d.minute!)
    }
    func compare<T: DoBearCore.Record>(_ old: [T], _ new: [T], _ kind: String, _ text: (T) -> String) {
      let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
      for n in new {
        let o = before[n.id], was = o.flatMap { $0.deletedAt == nil ? text($0) : nil }, now = n.deletedAt == nil ? text(n) : nil
        if was != now { out.append(was == nil ? "\(kind) added: \(now!)" : now == nil ? "\(kind) removed: \(was!)" : "\(kind) changed: \(was!) -> \(now!)") }
      }
      let left = Set(new.map(\.id))
      for o in old where o.deletedAt == nil && !left.contains(o.id) { out.append("\(kind) removed: \(text(o))") }
    }
    func name(_ id: UUID?) -> String { id.flatMap { goal[$0] }.map { " for \($0)" } ?? "" }
    compare(a.goals, b.goals, "Goal") { "\($0.title), \($0.goalKind), weekly \($0.weeklyHours ?? 0) h, target \($0.targetHours ?? $0.targetValue ?? 0), count \($0.progressValue)\($0.isCompleted ? ", done" : "")\($0.archived ? ", archived" : "")" }
    compare(a.milestones, b.milestones, "Milestone") { "\($0.title)\($0.isDone ? ", reached" : "")" }
    compare(a.tasks, b.tasks, "Task") { "\($0.title) \($0.estimateMinutes) min\(name($0.goalId))\($0.dueDate.map { ", due \(FiguresCheck.dayName($0, cal))" } ?? "")\($0.isDone ? ", done" : "")\($0.subtasks.isEmpty ? "" : ", \($0.subtasks.filter(\.isDone).count) of \($0.subtasks.count) parts")" }
    compare(a.blocks, b.blocks, "Block") { "\($0.title) \(time($0.start, $0.end)), \($0.kind)\(name($0.goalId))\($0.completedAt != nil ? ", done" : "")" }
    compare(a.sessions.filter { $0.end != nil }, b.sessions.filter { $0.end != nil }, "Focus") {
      "\($0.title) \(time($0.start, $0.end!)), \(Int(TimeCredit.workSeconds($0) / 60)) min of work\($0.credited == true ? " (ticked, not focus)" : "")"
    }
    compare(a.habits ?? [], b.habits ?? [], "Habit") { "\($0.title), \($0.completions.values.filter { $0 > 0 }.count) days checked" }
    if a.settings.planner != b.settings.planner { out.append("Planning settings changed") }
    let was = Set(oldEvents.map { time($0.start, $0.end) + $0.id }), now = Set(newEvents.map { time($0.start, $0.end) + $0.id })
    for e in newEvents where !was.contains(time(e.start, e.end) + e.id) { out.append("Event added: \(time(e.start, e.end))\(e.isAllDay ? ", all day" : "")") }
    for e in oldEvents where !now.contains(time(e.start, e.end) + e.id) { out.append("Event removed: \(time(e.start, e.end))") }
    return out.count > 40 ? Array(out.prefix(40)) + ["and \(out.count - 40) more"] : out
  }
}
#endif
