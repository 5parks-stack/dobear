import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear
@testable import DoBearAI

/// Seven people with untidy planners live through a week: each day they open the light day card at different times, press
/// Fill my day, keep it, then finish only some of it. `DOBEAR_LIGHT_LOG=1` prints every card and plan.
@MainActor final class LightDayLivesTests: XCTestCase {
  private var folder: URL!, env: AppEnvironment!, monday: Date!
  private var store: DataStore { env.store }
  private var coach: CoachProactive { .shared }
  /// Everything the plans put on the calendar, by title.
  private var offered = [String: [Date]]()
  private let log = ProcessInfo.processInfo.environment["DOBEAR_LIGHT_LOG"] != nil

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-lives-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    monday = AppCalendar.current.date(from: DateComponents(year: 2027, month: 1, day: 11))!
  }
  override func tearDown() async throws { store.propose(nil); AppClock.override = nil; env = nil; try? FileManager.default.removeItem(at: folder) }

  private func at(_ day: Int, _ hour: Double) -> Date {
    let cal = AppCalendar.current
    return cal.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: cal.date(byAdding: .day, value: day, to: monday)!)!
  }
  private func say(_ s: String) { if log { print("LL " + s) } }

  private struct Life {
    var name = "", hours = WorkHours(startMinute: 540, endMinute: 1080), days: Set<Int> = [2, 3, 4, 5, 6], checks: [Double] = [9, 13]
    var season: Season, goals = [Goal](), tasks = [TaskItem](), blocks = [Block](), events = [ExternalEvent](), reflections = [Reflection](), habits = [Habit]()
    /// One in this many kept blocks is missed.
    var misses = 3
  }
  private func life(_ name: String) -> Life { Life(name: name, season: Season(title: "Season", start: at(-14, 0), end: at(70, 0))) }
  private func goal(_ l: inout Life, _ title: String, _ hours: Double, _ priority: GoalPriority = .must, rhythm: WeekRhythm? = nil) -> UUID {
    var g = Goal(seasonId: l.season.id, title: title, priority: priority, now: at(-14, 8))
    g.weeklyHours = hours; g.weekRhythm = rhythm
    l.goals.append(g); return g.id
  }
  @discardableResult private func task(_ l: inout Life, _ title: String, _ minutes: Int = 30, goal: UUID? = nil, due: Date? = nil, after: UUID? = nil) -> UUID {
    var t = TaskItem(title: title, goalId: goal, estimateMinutes: minutes, dueDate: due, now: at(-20, Double(l.tasks.count % 20)))
    if let after { t.dependsOn = [after] }
    l.tasks.append(t); return t.id
  }
  private func event(_ l: inout Life, _ title: String, _ day: Int, _ from: Double, _ to: Double, allDay: Bool = false) {
    l.events.append(ExternalEvent(id: "e\(l.events.count)", calendarId: "c", calendarTitle: "Work", title: title, start: at(day, from), end: at(day, to), isAllDay: allDay, isPrivate: false))
  }

  /// Runs the week and checks every card and plan. Returns how many times the card showed.
  @discardableResult private func live(_ l: Life, line: UInt = #line) throws -> [String] {
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil; env.remindersService = nil
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner = PlannerPreferences(workDays: l.days, hours: l.hours)
      d.settings.planner.answerPlanning()
      d.seasons = [l.season]; d.goals = l.goals; d.tasks = l.tasks; d.blocks = l.blocks; d.reflections = l.reflections; d.habits = l.habits
    }
    env.events = l.events
    var shown = [String](), kept = 0
    offered = [:]
    say("==== \(l.name)")
    for day in 0..<7 {
      for (i, hour) in l.checks.enumerated() {
        AppClock.override = at(day, hour)
        let now = AppClock.now, where_ = "\(l.name), \(TimeFormat.weekdayDate(now)) \(TimeFormat.time(now))"
        // What was booked and is over: most done, some missed.
        store.mutate(undoable: false) { d in
          for j in d.blocks.indices where d.blocks[j].end <= now && d.blocks[j].completedAt == nil && !d.blocks[j].isDeleted && d.blocks[j].kind != .hold && d.blocks[j].start >= self.at(0, 0) {
            guard d.blocks[j].createdAt < now else { continue }
            kept += 1
            if kept % l.misses == 0 { continue }
            d.blocks[j].completedAt = d.blocks[j].end
            if let k = d.tasks.firstIndex(where: { $0.id == d.blocks[j].taskId }) { d.tasks[k].completedAt = d.blocks[j].end }
          }
        }
        guard let card = coach.nudges(env).first(where: { $0.kind == .lightDay }) else { say("\(where_): quiet, \(DayLoad(day: env.todayWorkDay, env: env).free) min free"); continue }
        shown.append(card.detail)
        say("\(where_): \(card.title). \(card.detail)")
        let before = store.blocks
        coach.perform(.fillDay, card, env: env)
        let plan = try XCTUnwrap(store.pendingChangeSet, "\(where_): the button did nothing", line: line)
        check(plan, before: before, where_, line: line)
        // Some mornings the plan is turned down.
        if i == 0 && day == 3 {
          store.propose(nil)
          XCTAssertNotNil(coach.nudges(env).first { $0.kind == .lightDay }, "\(where_): back after Discard", line: line)
          continue
        }
        XCTAssertTrue(env.accept(plan, kept: true), where_, line: line)
        XCTAssertNil(coach.nudges(env).first { $0.kind == .lightDay }, "\(where_): still there after Keep", line: line)
      }
    }
    say("shown \(shown.count) times")
    return shown
  }

  private func check(_ plan: ChangeSet, before: [Block], _ place: String, line: UInt) {
    let now = AppClock.now, cal = env.calendar, prefs = store.settings.planner
    let byId = Dictionary(store.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let after = plan.applied(to: before).filter { !$0.isDeleted }
    let new = plan.ops.compactMap(\.after).sorted { $0.start < $1.start }
    for op in plan.ops.sorted(by: { ($0.after?.start ?? .distantFuture) < ($1.after?.start ?? .distantFuture) }) {
      let b = (op.after ?? op.before)!, due = byId[b.taskId ?? UUID()]?.dueDate
      say("    \(op.kind) \(op.after.map { TimeFormat.range($0.start, $0.end) } ?? "off")  \(b.title)\(due.map { "  (due " + TimeFormat.date($0) + ")" } ?? "")  | \(op.reason)")
    }
    let ahead = after.filter { $0.end > now && $0.completedAt == nil }.sorted { $0.start < $1.start }
    for (a, b) in zip(ahead, ahead.dropFirst()) where new.contains(where: { $0.id == a.id || $0.id == b.id }) {
      XCTAssertLessThanOrEqual(a.end, b.start, "\(place): \(a.title) overlaps \(b.title)", line: line)
    }
    for b in new {
      XCTAssertGreaterThanOrEqual(b.start, now, "\(place): \(b.title) is in the past", line: line)
      // Days change at midnight by default, so the last hours of a night shift belong to the evening before.
      let inside = [env.todayWorkDay, cal.date(byAdding: .day, value: -1, to: env.todayWorkDay)!].contains { day in
        let w = prefs.hours(on: day, calendar: cal).window(on: day, calendar: cal)
        return prefs.isWorking(day, calendar: cal) && b.start >= w.start && b.end <= w.end
      }
      XCTAssertTrue(inside, "\(place): \(b.title) is outside today’s work hours", line: line)
      for e in env.events where !e.isAllDay && e.start < b.end && e.end > b.start { XCTFail("\(place): \(b.title) clashes with \(e.title)", line: line) }
      if let t = b.taskId.flatMap({ byId[$0] }) {
        XCTAssertFalse(t.isDone, "\(place): \(t.title) is done", line: line)
        if t.goalId == nil, let due = t.dueDate { XCTAssertGreaterThan(due, now.addingTimeInterval(-15 * 86_400), "\(place): \(t.title) is long gone", line: line) }
        for id in t.dependsOn ?? [] {
          let first = byId[id]!
          XCTAssertTrue(first.isDone || ahead.contains { $0.taskId == id && $0.end <= b.start }, "\(place): \(t.title) before \(first.title)", line: line)
        }
      }
    }
    for (id, blocks) in Dictionary(grouping: ahead.filter { $0.taskId != nil }, by: { $0.taskId! }) where new.contains(where: { $0.taskId == id }) {
      XCTAssertLessThanOrEqual(blocks.reduce(0) { $0 + $1.minutes }, max(15, byId[id]!.estimateMinutes), "\(place): \(byId[id]!.title) booked twice", line: line)
    }
    for b in new { offered[b.title, default: []].append(b.start) }
    let titles = Dictionary(grouping: new.filter { $0.taskId != nil }, by: { $0.title.lowercased() })
    for (title, copies) in titles where Set(copies.compactMap(\.taskId)).count > 1 { XCTFail("\(place): \(copies.count) copies of \(title)", line: line) }
    let load = DayLoad(day: env.todayWorkDay, now: now, preferences: prefs, blocks: after, events: env.events, calendar: cal)
    XCTAssertLessThanOrEqual(load.done + load.planned, 480, "\(place): over eight hours", line: line)
    let week = cal.dateInterval(of: .weekOfYear, for: env.todayWorkDay)!
    for g in store.goals where new.contains(where: { $0.goalId == g.id && $0.taskId == nil }) {
      let hours = after.filter { $0.goalId == g.id && week.contains($0.start) && ($0.completedAt != nil || $0.end > now) }.reduce(0) { $0 + $1.minutes }
      XCTAssertLessThanOrEqual(hours, g.weeklyMinutes + 60, "\(place): \(g.title) goes past its weekly hours", line: line)
    }
  }

  // MARK: The people

  /// Exams coming, a hundred reminders imported from her phone, two copies of the same essay, one exam already sat.
  func testStudentWithImportedReminders() throws {
    var l = life("Student"); l.days = Set(1...7); l.hours = WorkHours(startMinute: 600, endMinute: 1320); l.checks = [10.2, 15, 19.5]
    let stats = goal(&l, "Pass statistics", 6), essay = goal(&l, "Finish dissertation", 5), run = goal(&l, "Run 10k", 3, .worth, rhythm: WeekRhythm(sessions: 3, minutes: 45, days: [2, 4, 7]))
    for i in 0..<100 { task(&l, ["buy milk", "text Sam back", "library book", "passport photos", "wash trainers"][i % 5] + (i < 5 ? "" : " \(i)"), 15, due: at(-3 - i * 2, 9)) }
    task(&l, "Economics exam", 120, due: at(-9, 9)); task(&l, "Print lecture notes", 20, due: at(-8, 0))
    task(&l, "Essay draft", 90, goal: essay, due: at(3, 17)); task(&l, "Essay draft", 90, goal: essay, due: at(3, 17))
    let read = task(&l, "Read chapter 4", 60, goal: stats); task(&l, "Problem sheet 4", 75, goal: stats, due: at(4, 12), after: read)
    task(&l, "Reply to tutor", 10, due: at(0, 0)); task(&l, "???", 30); task(&l, "revision!!", 240, goal: stats, due: at(9, 9))
    for d in 0..<5 { event(&l, "Lecture", d, 11, 13); event(&l, "Seminar", d, 12, 13.5) }
    event(&l, "Reading week", 0, 0, 24, allDay: true)
    l.blocks = [Block(title: "Run", goalId: run, start: at(-1, 17), end: at(-1, 17.75), now: at(-3, 9))]
    XCTAssertFalse(try live(l).isEmpty)
    let sheet = try XCTUnwrap(offered["Problem sheet 4"]?.first, "due on Friday, and waits for a chapter that had no hours left")
    XCTAssertLessThan(sheet, at(4, 12))
    XCTAssertLessThan(try XCTUnwrap(offered["Read chapter 4"]?.first), sheet)
  }

  /// Back-to-back calls that overlap, a few real gaps, investors on Thursday.
  func testFounderInMeetings() throws {
    var l = life("Founder"); l.checks = [8.5, 12, 15.5]; l.misses = 2
    let sales = goal(&l, "Get 50 paying customers", 10), hire = goal(&l, "Hire a designer", 2, .worth)
    for d in 0..<5 { event(&l, "Standup", d, 9, 9.25); event(&l, "Call", d, 9.25, 10.5); event(&l, "Call (moved?)", d, 10, 11) }
    for d in [0, 1] { event(&l, "Customer calls", d, 11, 16) }
    event(&l, "Offsite", 2, 9, 18)
    task(&l, "Investor update", 60, due: at(3, 9)); task(&l, "Fix pricing page", 90, goal: sales); task(&l, "Email 20 leads", 45, goal: sales, due: at(1, 0))
    task(&l, "Interview questions", 30, goal: hire); task(&l, "Expenses", 30, due: at(-10, 0)); task(&l, "VAT return", 120, due: at(4, 23)); task(&l, "Chase invoice 114", 15, due: at(-2, 0))
    l.blocks = [Block(title: "Lunch with Priya", kind: .hold, start: at(3, 12), end: at(3, 13.5), now: at(-3, 9))]
    try live(l)
    let update = try XCTUnwrap(offered["Investor update"]?.first), vague = offered["Hire a designer"]?.first ?? .distantFuture
    XCTAssertLessThan(update, at(3, 9))
    XCTAssertLessThan(update, offered["Expenses"]?.first ?? .distantFuture, "due work before a late errand")
    XCTAssertLessThan(try XCTUnwrap(offered["Interview questions"]?.first), vague, "a named step before a general session")
  }

  /// Four short days around the school run, low energy last week, then a normal week.
  func testParentWithShortDaysAndAnEasedWeek() throws {
    var l = life("Parent"); l.hours = WorkHours(startMinute: 570, endMinute: 870); l.days = [2, 3, 5, 6]; l.checks = [9.5, 12.25]
    let course = goal(&l, "Bookkeeping course", 4)
    task(&l, "Unit 3 quiz", 40, goal: course); task(&l, "School forms", 15, due: at(1, 0)); task(&l, "Dentist for the kids", 10); task(&l, "birthday present", 45, due: at(3, 0))
    var eased = l
    eased.name = "Parent, eased week"
    eased.reflections = [Reflection(kind: .weekly, date: at(-1, 20), text: "Kids were ill.\n\nWorkload · Low energy", now: at(-1, 20))]
    XCTAssertEqual(try live(eased), [], "an eased week is left alone")
    store.propose(nil)
    XCTAssertFalse(try live(l).isEmpty)
  }

  /// Works 10 pm to 6 am, checks the app before and after midnight.
  func testNightShift() throws {
    var l = life("Night shift"); l.hours = WorkHours(startMinute: 1320, endMinute: 360); l.checks = [0.5, 2.5, 21.5, 23]
    let cert = goal(&l, "Nursing certificate", 5)
    task(&l, "Module 2 notes", 60, goal: cert); task(&l, "Module 2 test", 45, goal: cert, due: at(4, 6)); task(&l, "Handover template", 30, due: at(2, 3)); task(&l, "Rota swap", 10, due: at(-1, 22))
    event(&l, "Team briefing", 1, 22, 23.5); event(&l, "Training", 3, 1, 4)
    XCTAssertFalse(try live(l).isEmpty)
  }

  /// No weekly hours on goals, a six-hour task, zero-minute tasks, long chains, titles in several languages.
  func testFreelancerWithVagueWork() throws {
    var l = life("Freelancer"); l.checks = [9, 11, 16]; l.days = Set(1...7)
    let site = goal(&l, "New portfolio 🎨", 0), client = goal(&l, "Client: Müller & Söhne", 8)
    task(&l, "Redesign everything", 360, goal: client, due: at(4, 18)); task(&l, "Stuff", 0); task(&l, "請求書を送る", 20, due: at(1, 0))
    var last = task(&l, "Sketch", 45, goal: site)
    for t in ["Wireframe", "Build", "Publish"] { last = task(&l, t, 60, goal: site, after: last) }
    for i in 0..<30 { task(&l, "Idea \(i)", 25) }
    task(&l, "Old quote", 30, due: at(-40, 0)); task(&l, "Renew domain", 10, due: at(-12, 0)); task(&l, "renew domain ", 10, due: at(-11, 0))
    XCTAssertFalse(try live(l).isEmpty)
  }

  /// Three weeks away: everything booked was missed.
  func testBackAfterThreeWeeksAway() throws {
    var l = life("Back from away"); l.season = Season(title: "Season", start: at(-35, 0), end: at(40, 0)); l.misses = 4
    let g = goal(&l, "Learn Spanish", 4, rhythm: WeekRhythm(sessions: 4, minutes: 45)), h = goal(&l, "Paint the flat", 3, .worth)
    for i in 0..<20 {
      let id = task(&l, i % 2 == 0 ? "Lesson \(i / 2 + 1)" : "Room \(i / 2 + 1)", 45, goal: i % 2 == 0 ? g : h)
      l.blocks.append(Block(title: l.tasks.last!.title, taskId: id, goalId: i % 2 == 0 ? g : h, start: at(-21 + i, 10), end: at(-21 + i, 10.75), now: at(-30, 9)))
    }
    task(&l, "Car insurance", 30, due: at(-6, 0)); task(&l, "Council tax", 20, due: at(2, 0))
    XCTAssertFalse(try live(l).isEmpty)
  }

  /// A new user with nothing in it, and one with only someday tasks.
  func testNothingWaiting() throws {
    XCTAssertEqual(try live(life("Empty")), [])
    var l = life("Someday only")
    for i in 0..<12 { task(&l, "Someday \(i)", 30) }
    XCTAssertEqual(try live(l), [])
  }
}
