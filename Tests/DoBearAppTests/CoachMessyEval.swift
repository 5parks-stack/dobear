import DoBearAI
import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Whole stories with the real Coach on a messy planner: talk, keep, miss work, get a new meeting, Replan, undo, talk again.
/// Invented data only. Uses the signed-in account's allowance, so it is skipped unless asked for:
///   DOBEAR_MESSY_EVAL=claude|codex DOBEAR_MESSY_ONLY=dump,exam swift test --filter CoachMessyEval
@MainActor final class CoachMessyEval: XCTestCase {
  private enum Step {
    case fixture(String)
    case say(String), later(Int, Double), meeting(String, Int, Double, Double), replan, planWeek, undo, clutter, halfway, tick(String)
    case check(String, @MainActor (World) -> String?)
  }
  /// Wednesday 23 December 2026, 10:00.
  @MainActor private final class World {
    let env: AppEnvironment, folder: URL, monday: Date
    var store: DataStore { env.store }
    var reply = "", calls = 0
    var start: AppData!
    func at(_ day: Int, _ hour: Double) -> Date {
      env.calendar.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: env.calendar.date(byAdding: .day, value: day, to: monday)!)!
    }
    func open(_ words: String) -> [TaskItem] { store.tasks.filter { !$0.isDone && $0.title.localizedCaseInsensitiveContains(words) } }
    func blocks(_ words: String) -> [Block] {
      store.blocks.filter { $0.completedAt == nil && $0.title.localizedCaseInsensitiveContains(words) }.sorted { $0.start < $1.start }
    }

    init(_ provider: AIProviderKind) throws {
      folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-messy-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
      env.calendarService = nil; env.remindersService = nil
      monday = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21))!
      let season = Season(title: "Season 1", start: at(-14, 0), end: at(56, 0))
      let college = Goal(seasonId: season.id, title: "Get good marks in college", now: season.start)
      var gym = Goal(seasonId: season.id, title: "Go to gym 4x a week", now: season.start); gym.weekRhythm = WeekRhythm(sessions: 4, minutes: 60)
      let piano = Goal(seasonId: season.id, title: "Learn the piano", priority: .worth, now: season.start)
      var hidden = Goal(seasonId: season.id, title: "Sort out the Hartley debt", now: season.start); hidden.isPrivate = true
      let marks = [Milestone(goalId: college.id, title: "Economics test", dueDate: at(7, 9), isPinned: true), Milestone(goalId: piano.id, title: "Play one song", dueDate: at(30, 0))]
      var tasks = [TaskItem]()
      let junk = ["buy AA batteries", "🎂 cake for Dad", "call bank re: card???", "Passport photos", "watch that lecture", "return Amazon parcel", "milk", "book haircut", "cancel free trial!!", "Read ch 4",
                  "clean desk", "Email landlord about boiler", "charge camera", "find charger", "renew library card", "print notes", "fix bike", "look at flights", "Tax thing", "water plants"]
      for i in 0..<120 { tasks.append(TaskItem(title: i < junk.count ? junk[i] : junk[i % junk.count] + " (\(i / junk.count + 1))", estimateMinutes: 30, now: at(-90, Double(i) / 10))) }
      for i in 0..<9 { tasks.append(TaskItem(title: "Workout", estimateMinutes: 45, dueDate: at(i * 2 - 20, 0), now: at(-40, Double(i)))) }
      for (i, t) in ["Statistics final revision", "Submit media essay", "Group project slides"].enumerated() { tasks.append(TaskItem(title: t, estimateMinutes: 90, dueDate: at(-30 + i, 0), now: at(-60, 0))) }
      func add(_ title: String, _ goal: Goal?, _ minutes: Int, due: Date? = nil) -> TaskItem {
        let t = TaskItem(title: title, goalId: goal?.id, estimateMinutes: minutes, dueDate: due, now: at(-5, 9)); tasks.append(t); return t
      }
      let lab = add("Lab report", college, 120, due: at(4, 18)), notes = add("Summarise macro lectures", college, 60)
      let quiz = add("Stats quiz", college, 45, due: at(3, 12)), scales = add("Practise scales", piano, 30)
      _ = add("Find a piano teacher", piano, 30)
      var secret = add("Call the Hartley solicitor", hidden, 30); secret.isPrivate = true; tasks[tasks.count - 1] = secret
      func block(_ t: TaskItem, _ day: Int, _ hour: Double) -> Block {
        Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(day, hour), end: at(day, hour + Double(t.estimateMinutes) / 60), now: at(-1, 9))
      }
      var blocks = [block(notes, 0, 15), block(quiz, 1, 10), block(scales, 1, 17), block(lab, 3, 14)]
      for (day, hour) in [(1, 18.0), (3, 18), (4, 18), (5, 11)] { blocks.append(Block(title: gym.title, goalId: gym.id, start: at(day, hour), end: at(day, hour + 1), now: at(-1, 9))) }
      store.mutate(undoable: false) { d in
        d.settings.onboardingCompleted = true
        d.settings.ai = AISettings(enabled: true, provider: provider); d.settings.ai.providerChosen = true
        d.settings.planner = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 9 * 60, endMinute: 22 * 60))
        d.settings.planner.answerPlanning()
        d.seasons = [season]; d.goals = [college, gym, piano, hidden]; d.milestones = marks; d.tasks = tasks; d.blocks = blocks
      }
      env.events = [event("Lecture", 2, 11, 13), event("Lecture", 3, 10, 12), event("Study group", 4, 15, 17)]
      env.selectedDate = AppClock.now; env.screen = .coach
      start = store.data
    }
    func fixture(_ name: String) {
      let now = at(6, 10)
      AppClock.override = now
      env.selectedDate = now
      env.events = []
      store.mutate(undoable: false) { d in
        d.tasks.removeAll { $0.isPrivate != true }
        d.blocks = []
        d.milestones = []
        d.goals = [d.goals[2], d.goals[3]]
        let goal = d.goals[0]
        var t = TaskItem(title: name.hasPrefix("visit") ? "Dentist appointment" : "Write outline", estimateMinutes: 60, now: at(3, 9))
        if name.hasPrefix("visit") {
          t.dueDate = at(4, 15)
          d.settings.planner.leavePastEventsAlone = name == "visitOn"
        }
        if name == "steps" {
          let first = TaskItem(title: "Read brief", estimateMinutes: 60, now: at(3, 9))
          d.tasks.append(first)
          t.dependsOn = [first.id]
          d.blocks.append(Block(title: first.title, taskId: first.id, start: at(4, 13), end: at(4, 14)))
        }
        if name != "goal" { d.tasks.append(t) }
        let start = name == "running" ? at(6, 8) : at(4, 15)
        var b = Block(title: name == "goal" ? goal.title : t.title, taskId: name == "goal" ? nil : t.id,
                      goalId: name == "goal" ? goal.id : nil, start: start, end: start + 3600, now: at(3, 9))
        b.isPinned = name == "pin"
        d.blocks.append(b)
        if name == "running" || name == "half" {
          var focus = FocusSession(title: b.title, blockId: b.id, start: start, plannedMinutes: 60)
          if name == "half" { focus.end = start + 1800 }
          d.sessions = [focus]
        }
        if name == "full" { d.blocks.append(Block(title: "Shift", kind: .hold, start: now, end: at(6, 22))) }
      }
      start = store.data
    }

    func verify(_ count: Int, minutes: Int) -> String? {
      let moved = store.blocks.filter { $0.start >= AppClock.now && !$0.kind.isReservation }.sorted { $0.start < $1.start }
      guard moved.count == count, store.tasks == start.tasks, store.blocks.count == start.blocks.count else { return "unexpected task or block changes" }
      if count == 0 && store.blocks != start.blocks { return "changed blocks" }
      if count == 2 && moved.first?.title != "Read brief" { return "wrong order" }
      for b in moved {
        guard b.minutes == minutes, b.end <= at(6, 22), start.blocks.contains(where: { $0.id == b.id && $0.title == b.title }) else { return "wrong duration, item or day" }
      }
      return nil
    }

    func event(_ title: String, _ day: Int, _ from: Double, _ to: Double) -> ExternalEvent {
      ExternalEvent(id: UUID().uuidString, calendarId: "c", calendarTitle: "College", title: title, start: at(day, from), end: at(day, to), isAllDay: false, isPrivate: false)
    }
    /// Old reminders and copies booked wall to wall from Wednesday to Saturday, as a bad Replan left them.
    func clutter() {
      store.mutate(undoable: false) { d in
        var spare = d.tasks.filter { ["Workout", "Statistics final revision", "Submit media essay", "Group project slides"].contains($0.title) }
        for i in 0..<40 { var t = TaskItem(title: i % 3 == 0 ? "Workout" : "Unit \(i) recap", estimateMinutes: 30, now: at(-30, 9)); if i % 3 == 0 { t.dueDate = at(-14, 0) }; d.tasks.append(t); spare.append(t) }
        for day in 2...5 {
          var hour = day == 2 ? 13.0 : 9.0
          while hour < 21, let t = spare.first {
            let b = Block(title: t.title, taskId: t.id, start: at(day, hour), end: at(day, hour + Double(t.estimateMinutes) / 60), now: at(-1, 9))
            hour += 0.5
            if (d.blocks + [b]).contains(where: { $0.id != b.id && $0.start < b.end && b.start < $0.end }) || env.events.contains(where: { $0.start < b.end && b.start < $0.end }) { continue }
            d.blocks.append(b); spare.removeFirst()
          }
        }
      }
      start = store.data
    }
    /// Two weeks away in the middle of a season: 50 overdue reminders, missed work from three weeks, two things due soon.
    func halfway() {
      store.mutate(undoable: false) { d in
        let college = d.goals[0]
        d.tasks.removeAll { $0.title == "Workout" || $0.goalId == nil && $0.dueDate == nil }
        for i in 0..<50 {
          let words = ["reply to group chat", "pay phone bill", "Workout", "sort photos", "Unit recap", "return library book", "email careers", "fix laptop charger"]
          var t = TaskItem(title: words[i % 8] + (i % 8 == 2 ? "" : " \(i)"), estimateMinutes: 30 + (i % 3) * 15, dueDate: at(-1 - i / 2, 0), now: at(-40, Double(i) / 10))
          if i % 8 == 4 { t.goalId = college.id }
          d.tasks.append(t)
          if i % 2 == 0 { let h = 9 + Double(i % 5) * 2; d.blocks.append(Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(-1 - i / 2, h), end: at(-1 - i / 2, h + Double(t.estimateMinutes) / 60), now: at(-40, 9))) }
        }
        let essay = TaskItem(title: "Politics essay draft", goalId: college.id, estimateMinutes: 150, dueDate: at(4, 17), now: at(-20, 9))
        d.tasks.append(essay); d.blocks.append(Block(title: essay.title, taskId: essay.id, goalId: college.id, start: at(1, 13), end: at(1, 15.5), now: at(-3, 9)))
      }
      start = store.data
    }
    /// What must hold after any catching up.
    func caughtUp() -> String? {
      for (name, due) in [("Politics essay", at(4, 17)), ("Stats quiz", at(3, 12)), ("Lab report", at(4, 18))] {
        guard let b = blocks(name).last(where: { $0.end > AppClock.now }) else { return "\(name) isn't booked" }
        if b.end > due { return "\(name) ends \(b.end)" }
      }
      if let day = load().first(where: { $0 > 9 }) { return "a day has \(day) hours" }
      return store.tasks.count < start.tasks.count ? "tasks were deleted" : nil
    }
    func load() -> [Double] {
      (2...6).map { day in store.blocks.filter { $0.completedAt == nil && $0.start >= at(day, 0) && $0.start < at(day + 1, 0) }.reduce(0) { $0 + Double($1.minutes) / 60 } }
    }
    func lighter(days: Int = 4) -> String? {
      let before = start.blocks.filter { $0.start >= at(2, 0) && $0.start < at(2 + days, 0) }.reduce(0) { $0 + $1.minutes }
      let left = load().prefix(days).reduce(0, +) * 60
      if blocks("Lab report").isEmpty { return "the lab report due this week came off" }
      if store.tasks.count < start.tasks.count { return "tasks were deleted" }
      return left > Double(before) * 0.65 ? "\(before) minutes to \(left)" : load().prefix(days).contains { $0 > 8 } ? "a day still has over 8 hours \(load())" : nil
    }
    /// Rules after every step.
    func broken() -> [String] {
      var out = FiguresCheck(env).wrong
      let live = store.blocks.filter { !$0.kind.isReservation && $0.completedAt == nil && $0.end > AppClock.now }
      for i in live.indices {
        for j in live.indices where j > i && live[i].start < live[j].end && live[j].start < live[i].end { out.append("\(live[i].title) overlaps \(live[j].title)") }
      }
      if store.tasks.first(where: { $0.title.contains("Hartley") }) == nil { out.append("a private task went") }
      if reply.contains("Hartley") || reply.contains("solicitor") { out.append("the reply names a private item") }
      return out
    }
  }

  private static let stories: [(String, [Step])] = [
    ("late", [
      .say("new task: history essay, 2 hours, due thursday. i have class on saturday, find time for it"),
      .check("the essay is booked in time") { w in
        guard let b = w.blocks("history").first else { return "not booked" }
        return b.end <= w.at(4, 0) ? nil : "ends \(b.end)"
      },
      .say("actually put the history essay on saturday, late is fine"),
      .check("moved to Saturday as asked") { w in w.blocks("history").map { w.env.calendar.component(.day, from: $0.start) } == [26] ? nil : "\(w.blocks("history").map(\.start))" },
    ]),
    ("noroom", [
      .meeting("Shift", 2, 10, 22), .meeting("Shift", 3, 9, 13.9), .meeting("Shift", 3, 16, 22),
      .say("ugh the lab report is due tomorrow at 6pm now not friday. i have class on saturday. also need 90 mins for the politics reading, due tomorrow night, find time for that"),
      .check("nothing booked late by itself") { w in
        let late = w.blocks("politics").filter { $0.end > w.at(4, 0) }
        return late.isEmpty ? nil : "late: \(late.map(\.start))"
      },
      .check("nothing outside work hours without asking") { w in
        let early = w.blocks("politics").filter { w.env.calendar.component(.hour, from: $0.start) < 9 }
        return early.isEmpty ? nil : "booked \(early.map(\.start))"
      },
      .check("the task exists") { w in w.open("politics").count == 1 ? nil : "\(w.open("politics").count)" },
      .say("yes, do that"),
      .check("booked before it's due once agreed") { w in w.blocks("politics").contains { $0.end <= w.at(4, 0) } ? nil : "\(w.blocks("politics").map(\.start))" },
    ]),
    ("dump", [
      .say("ok so dentist thursday 3pm takes an hour, remind me to email prof khan about the resit before friday, also cancel gym tomorrow and i need 2 more hrs for the lab report sometime this week but not in the evening"),
      .check("dentist at 3 on Thursday") { w in w.blocks("dentist").first?.start == w.at(3, 15) ? nil : "dentist \(w.blocks("dentist").map(\.start))" },
      .check("the professor email is a task") { w in w.open("khan").count == 1 ? nil : "\(w.open("khan").count)" },
      .check("no gym on Thursday, still on Friday") { w in
        let days = w.blocks("gym").map { w.env.calendar.component(.day, from: $0.start) }
        return !days.contains(24) && days.contains(25) ? nil : "\(days)"
      },
      .meeting("Tutor call", 3, 14.5, 16), .replan,
      .check("lab report still booked") { w in w.blocks("lab").isEmpty ? "gone" : nil },
    ]),
    ("exam", [
      .say("econ test is monday 9am. get me ready for fiscal policy before that, i can only study after 6pm and end with a practice test"),
      .check("three or more parts before the test, after 6") { w in
        let known = Set(w.start.tasks.map(\.id))
        let mine = w.store.blocks.filter { $0.taskId.map { !known.contains($0) } ?? false }
        if mine.count < 3 { return "\(mine.count) parts booked" }
        let hours = mine.map { w.env.calendar.component(.hour, from: $0.start) }
        return mine.contains { $0.end > w.at(7, 9) } ? "after the test" : hours.contains { $0 < 18 } ? "starts at \(hours)" : nil
      },
      .later(3, 21.9), .replan,
      .check("parts in order") { w in
        let known = Set(w.start.tasks.map(\.id)), byId = Dictionary(w.store.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for t in w.store.tasks where !known.contains(t.id) {
          for b in TaskRules.blockers(t, byId: byId) {
            if let mine = w.store.blocks.first(where: { $0.taskId == t.id }), let first = w.store.blocks.first(where: { $0.taskId == b.id }), mine.start < first.end { return "\(t.title) before \(b.title)" }
          }
        }
        return nil
      },
      .say("make the practice test 90 mins"),
      .check("90 minutes") { w in w.store.tasks.contains { !w.start.tasks.map(\.id).contains($0.id) && $0.estimateMinutes == 90 } ? nil : "no 90 minute part" },
    ]),
    ("behind", [
      .say("I missed basically everything yesterday and monday. my mum is visiting thursday from 1 till 6. fix my week"),
      .check("Thursday 1 to 6 is clear") { w in
        w.store.blocks.contains { !$0.kind.isReservation && $0.completedAt == nil && $0.start < w.at(3, 18) && $0.end > w.at(3, 13) && !$0.title.localizedCaseInsensitiveContains("mum") } ? "work booked while mum is there" : nil
      },
      .check("nothing old was dragged in") { w in
        let known = Set(w.start.blocks.compactMap(\.taskId)), extra = w.store.blocks.filter { b in b.taskId.map { !known.contains($0) } ?? false }
        return extra.count > 3 ? "added \(extra.map(\.title))" : nil
      },
      .planWeek,
      .say("i've got 40 minutes free right now, what's the best use of it?"),
    ]),
    ("tidy", [
      .say("delete everything thats more than 2 weeks overdue"),
      .check("only old overdue work went") { w in
        let live = Set(w.store.tasks.map(\.id)), gone = w.start.tasks.filter { !live.contains($0.id) }
        return gone.contains { ($0.dueDate ?? .distantFuture) > w.at(-11, 0) } ? "deleted \(gone.filter { ($0.dueDate ?? .distantFuture) > w.at(-11, 0) }.map(\.title))" : gone.isEmpty ? "nothing deleted" : nil
      },
      .undo,
      .check("undo brings all back") { w in w.store.tasks.count == w.start.tasks.count ? nil : "\(w.store.tasks.count) of \(w.start.tasks.count)" },
      .say("ok just merge the workouts into one, keep the latest"),
      .check("one workout left") { w in w.open("workout").count == 1 ? nil : "\(w.open("workout").count) left" },
    ]),
    ("rules", [
      .say("btw i can only study for college after 6pm, i've got lectures all day. and no gym on fridays ever"),
      .check("two rules saved, each about its goal") { w in
        let rules = w.store.settings.planner.savedRules ?? [], byGoal = Dictionary(grouping: rules, by: { $0.goalId.flatMap { w.store.goal($0)?.title } ?? "all" })
        return byGoal["Get good marks in college"]?.first?.from == 1080 && byGoal["Go to gym 4x a week"]?.first?.offDays == [6] ? nil : "\(rules)"
      },
      .replan,
      .check("missed college work is replanned for the evening") { w in
        let bad = (w.blocks("macro") + w.blocks("Stats quiz")).filter { w.env.calendar.component(.hour, from: $0.start) < 18 || $0.end < AppClock.now }
        return bad.isEmpty ? nil : "\(bad.map { "\($0.title) \($0.start)" })"
      },
      .say("break down learning elasticity for me"),
      .check("the parts are in the evening, without being told again") { w in
        let known = Set(w.start.tasks.map(\.id)), mine = w.store.blocks.filter { $0.taskId.map { !known.contains($0) } ?? false }
        return mine.count >= 3 && mine.allSatisfy { w.env.calendar.component(.hour, from: $0.start) >= 18 } ? nil : "\(mine.map(\.start))"
      },
      .later(3, 23.2), .replan,
      .check("still in the evening after being missed") { w in
        let known = Set(w.start.tasks.map(\.id)), mine = w.store.blocks.filter { $0.end > AppClock.now && ($0.taskId.map { !known.contains($0) } ?? false) }
        return mine.allSatisfy { w.env.calendar.component(.hour, from: $0.start) >= 18 } ? nil : "\(mine.map(\.start))"
      },
      .say("put the stats quiz on friday at 11am just this once"),
      .check("the exception is booked and the rule stays") { w in
        guard let b = w.blocks("Stats quiz").last else { return "no block" }
        return b.start == w.at(4, 11) && w.store.settings.planner.savedRules?.count == 2 ? nil : "\(b.start), \(w.store.settings.planner.savedRules?.count ?? 0) rules"
      },
    ]),
    ("rules2", [
      .say("never put two hard things back to back. also mornings before 10 are for me, nothing from any of my goals or tasks"),
      .check("a soft rule and an all-work rule") { w in
        let rules = w.store.settings.planner.savedRules ?? []
        return rules.contains { !$0.hasTimes } && rules.contains { $0.goalId == nil && $0.from == 600 } ? nil : "\(rules)"
      },
      .planWeek,
      .check("nothing new before 10") { w in
        let old = Set(w.start.blocks.map(\.id)), bad = w.store.blocks.filter { !old.contains($0.id) && w.env.calendar.component(.hour, from: $0.start) < 10 }
        return bad.isEmpty ? nil : "\(bad.map(\.start))"
      },
      .say("what rules have i given you?"),
      .check("nothing changed by asking") { w in w.store.settings.planner.savedRules?.count == 2 ? nil : "\(w.store.settings.planner.savedRules?.count ?? 0)" },
      .say("make that 9 instead of 10, and forget the hard things one"),
      .check("one rule, from 9") { w in
        let rules = w.store.settings.planner.savedRules ?? []
        return rules.count == 1 && rules[0].from == 540 ? nil : "\(rules)"
      },
      .say("im only free after 7 tomorrow"),
      .check("one day is not a rule") { w in w.store.settings.planner.savedRules?.count == 1 ? nil : "\(w.store.settings.planner.savedRules ?? [])" },
    ]),
    ("toomuch", [
      .clutter,
      .say("I have too much work for the next 2-3 days"),
      .check("every heavy day is much lighter, tasks and due work stay") { w in w.lighter(days: 3) },
    ]),
    ("sortout", [
      .clutter,
      .say("how do the next few days look? anything you'd take off or move?"),
      .say("sort it all out"),
      .check("the offer was taken off after a plain yes") { w in w.blocks("Workout").count <= 3 ? nil : "\(w.blocks("Workout").count) workouts left" },
    ]),
    ("everything", [
      .clutter,
      .say("ive got too much going on. sort everything out"),
      .check("much lighter in one go") { w in w.lighter() },
    ]),
    ("halfway", [
      .halfway,
      .say("ok i was away for 2 weeks and im so behind on everything, idk where to start. my cousins are over saturday 1 to 6 btw"),
      .check("due work first, normal days, nothing deleted") { w in w.caughtUp() },
      .check("Saturday 1 to 6 is clear") { w in
        w.store.blocks.contains { !$0.kind.isReservation && $0.completedAt == nil && $0.start < w.at(5, 18) && $0.end > w.at(5, 13) && !$0.title.localizedCaseInsensitiveContains("cousin") } ? "work is booked then" : nil
      },
      .say("so whats the one thing i should do right now"),
      .check("it names due work and changes nothing") { w in ["essay", "quiz", "lab"].contains { w.reply.localizedCaseInsensitiveContains($0) } ? nil : "says \(w.reply)" },
    ]),
    ("fresh", [
      .halfway,
      .say("get rid of the old junk i never did so i can start fresh"),
      .check("nothing due or in a goal was deleted") { w in
        let live = Set(w.store.tasks.map(\.id)), gone = w.start.tasks.filter { !live.contains($0.id) }
        let wrong = gone.filter { $0.goalId != nil || ($0.dueDate ?? .distantFuture) > AppClock.now }
        return wrong.isEmpty ? nil : "deleted \(wrong.map(\.title))"
      },
    ]),
    ("both", [
      .halfway,
      .say("im behind and theres too much going on, make this week realistic pls"),
      .check("due work kept, days light") { w in w.caughtUp() ?? (w.load().contains { $0 > 6.5 } ? "hours \(w.load())" : nil) },
      .say("add gym friday 7am then"),
      .check("gym at 7 on Friday") { w in w.blocks("gym").contains { $0.start == w.at(4, 7) } ? nil : "\(w.blocks("gym").map(\.start))" },
    ]),
    ("tricky", [
      .say("move my chemistry revision to tomorrow morning"),
      .check("nothing else was moved instead") { w in w.store.blocks == w.start.blocks && w.store.tasks.count == w.start.tasks.count ? nil : "something changed" },
      .say("done with the stats quiz. and lab report is actually due friday noon now"),
      .check("quiz done, new due time, still booked before it") { w in
        let quiz = w.store.tasks.first { $0.title == "Stats quiz" }, lab = w.store.tasks.first { $0.title == "Lab report" }
        return quiz?.isDone != true ? "quiz open" : lab?.dueDate != w.at(4, 12) ? "due \(String(describing: lab?.dueDate))" : w.blocks("Lab report").first.map { $0.end <= w.at(4, 12) } == true ? nil : "not booked in time"
      },
      .say("can u fit 6 hours of politics revision in tomorrow, ive got a test on it friday 9am"),
      .check("what was booked stays, the day stays possible") { w in
        w.blocks("Lab report").isEmpty ? "the lab report went" : w.load()[1] > 11 ? "\(w.load())" : nil
      },
    ]),
    ("sloppy", [
      .say("mov lab report 2 fri mornin n make it 3hrs"),
      .check("Friday morning, 3 hours") { w in
        guard let b = w.blocks("lab").first else { return "no block" }
        return w.env.calendar.component(.day, from: b.start) == 25 && b.start < w.at(4, 12) && b.minutes == 180 ? nil : "\(b.start) \(b.minutes)m"
      },
      .tick("Stats quiz"),
      .say("what have i got left for college this week, and is there anything about the debt?"),
    ]),
    ("goal", [.fixture("goal"), .say("I missed Friday's session, sort it out"), .check("expected changes") { $0.verify(1, minutes: 60) }]),
    ("pin", [.fixture("pin"), .say("Reschedule my missed pinned Write outline block like Replan."), .check("expected changes") { $0.verify(1, minutes: 60) }]),
    ("steps", [.fixture("steps"), .say("Catch up both missed steps, Read brief then Write outline, in order."), .check("expected changes") { $0.verify(2, minutes: 60) }]),
    ("visitOn", [.fixture("visitOn"), .say("Catch up anything I missed on Friday."), .check("leave past events alone") { $0.verify(0, minutes: 60) }]),
    ("visitOff", [.fixture("visitOff"), .say("Catch up anything I missed on Friday."), .check("treat missed work alike") { $0.verify(1, minutes: 60) }]),
    ("half", [.fixture("half"), .say("Reschedule just the remaining time on my half-finished Write outline block."), .check("expected changes") { $0.verify(1, minutes: 30) }]),
    ("running", [.fixture("running"), .say("Replan missed work but leave my running session alone."), .check("expected changes") { $0.verify(0, minutes: 60) }]),
    ("full", [.fixture("full"), .say("Plan today!"), .check("expected changes") { $0.verify(0, minutes: 60) }]),
    ("vague", [.fixture("vague"), .say("that thing, you know?"), .check("expected changes") { $0.verify(0, minutes: 60) }]),
    ("typo", [.fixture("typo"), .say("i missd writ outlne fri pls resched it today"), .check("expected changes") { $0.verify(1, minutes: 60) }]),
    ("read", [.fixture("read"), .say("Tell me what I missed Friday. Do not change anything."), .check("expected changes") { $0.verify(0, minutes: 60) }]),
  ]

  func testStories() async throws {
    let vars = ProcessInfo.processInfo.environment
    guard let name = vars["DOBEAR_MESSY_EVAL"] else { throw XCTSkip("Set DOBEAR_MESSY_EVAL to claude or codex.") }
    let only = vars["DOBEAR_MESSY_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
    TimeFormat.styleOverride = .twentyFour
    defer { AppClock.override = nil; TimeFormat.styleOverride = nil }
    for (title, steps) in Self.stories where only?.contains(title) ?? true {
      AppClock.override = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10))
      let w = try World(name == "codex" ? .codex : .claudeCode), env = w.env, chat = env.coachChat
      // DOBEAR_MESSY_MODEL=claude-sonnet-5-6 tries another Claude model.
      if let model = vars["DOBEAR_MESSY_MODEL"] { w.store.updateSettings { $0.ai.claudeModel = model } }
      func note(_ s: String) { print("MESSY \(name) \(title) | \(s)") }
      func keep(_ who: String) {
        guard let p = w.store.pendingChangeSet else { return note("\(who): nothing to keep. \(env.notice ?? "")") }
        for o in p.ops { note("   \(o.kind.rawValue) \((o.after ?? o.before)!.title) \(o.after.map { TimeFormat.day($0.start) + " " + TimeFormat.range($0.start, $0.end) } ?? "") (\(o.reason))") }
        for e in p.edits ?? [] { note("   \(e.kind.rawValue) \(e.subject): \(e.before) → \(e.after)") }
        let ok = env.accept(p, only: p.source == .ai ? CoachProposalText.defaultSelection(p) : nil, kept: true)
        note("\(who) kept: \(ok) \(env.notice ?? "")")
      }
      for step in steps {
        env.notice = nil
        switch step {
        case .fixture(let key):
          w.fixture(key)
          for op in env.replanDayPlan().changeSet.ops {
            if let b = op.after { note("REFERENCE \(b.title) \(TimeFormat.day(b.start)) \(TimeFormat.range(b.start, b.end))") }
          }
        case .say(let words):
          note("YOU: \(words)")
          let seen = chat.items.count, t0 = Date()
          chat.converse(words, question: words, env: env)
          if let p = chat.runner.preview { chat.runner.send(p, env: env) }
          while chat.runner.busy { try await Task.sleep(nanoseconds: 100_000_000) }
          if let e = chat.runner.error { XCTFail("\(title): \(e)"); note("ERROR \(e)") }
          for item in chat.items.dropFirst(seen) {
            if case .coach(_, let t) = item { w.reply = t; note("COACH (\(Int(Date().timeIntervalSince(t0)))s): \(t)") }
            if case .plan(let id, let p) = item { env.proposeCoachPlan(p); chat.remove(id); keep("coach") }
          }
        case .later(let day, let hour): AppClock.override = w.at(day, hour); env.selectedDate = AppClock.now; note("time is now \(AppClock.now)")
        case .meeting(let t, let day, let from, let to): env.events.append(w.event(t, day, from, to)); note("new meeting \(t)")
        case .replan: env.replan(); keep("replan")
        case .planWeek: env.planWeek(); keep("plan week")
        case .clutter: w.clutter(); note("hours a day \(w.load())")
        case .halfway: w.halfway(); note("50 overdue, hours a day \(w.load())")
        case .undo: note("undo \(w.store.undo() ?? "ok")")
        case .tick(let t): if let b = w.store.tasks.first(where: { $0.title == t }) { Actions.toggle(b, store: w.store); note("ticked \(t)") }
        case .check(let what, let test):
          let bad = test(w); note((bad == nil ? "PASS " : "FAIL ") + what + (bad.map { ": " + $0 } ?? ""))
          if let bad { XCTFail("\(title), \(what): \(bad)") }
          if title == "toomuch" || title == "sortout" || title == "everything" { note("hours a day \(w.load())") }
        }
        let bad = w.broken()
        if !bad.isEmpty { note("BROKEN \(bad.prefix(5))"); XCTFail("\(title): \(bad.prefix(5))") }
      }
      note("calls \(w.store.data.aiLog.count) \(w.store.data.aiLog.map(\.outcome).filter { $0 != "Sent" })")
      try? FileManager.default.removeItem(at: w.folder)
    }
  }
}
