import DoBearAI
import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Chats with the real Coach (Claude Code or Codex) through the app's own chat path, keeps what it proposes and checks
/// the planner afterwards. Invented data only. Skipped unless asked for:
///   DOBEAR_COACH_EVAL=claude|codex DOBEAR_COACH_ONLY=a,b DOBEAR_COACH_REPS=1 DOBEAR_COACH_OUT=/tmp/coach.jsonl \
///   swift test --filter CoachLiveEval
@MainActor final class CoachLiveEval: XCTestCase {
  // MARK: The planner every scenario starts from (Wednesday 23 December 2026, 10:00)

  @MainActor final class World {
    let env: AppEnvironment
    let folder: URL
    let monday: Date
    var cal: Calendar { env.calendar }
    var store: DataStore { env.store }

    init(provider: AIProviderKind) throws {
      folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-coach-" + UUID().uuidString)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
      env.calendarService = nil
      env.remindersService = nil
      monday = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21))!
      seed(provider)
      env.selectedDate = AppClock.now
      env.screen = .coach
    }

    /// Day 0 is Monday 21 December.
    func at(_ day: Int, _ hour: Double) -> Date {
      cal.date(byAdding: .minute, value: Int((hour * 60).rounded()), to: cal.date(byAdding: .day, value: day, to: monday)!)!
    }
    func task(_ title: String) -> TaskItem? { store.data.tasks.first { $0.title == title } }
    func blocks(_ title: String) -> [Block] { store.blocks.filter { $0.title == title || $0.taskId == task(title)?.id }.sorted { $0.start < $1.start } }

    private func seed(_ provider: AIProviderKind) {
      let start = at(-49, 0)
      let season = Season(title: "Winter season", start: start, end: at(35, 0))
      let customers = Goal(seasonId: season.id, title: "Get the first 50 paying customers", now: start)
      var exam = Goal(seasonId: season.id, title: "Pass the cloud architect exam", now: start)
      exam.kind = .outcome; exam.weeklyHours = 5
      let gym = Goal(seasonId: season.id, title: "Finish a 12-week strength programme", priority: .worth, now: start)
      var hidden = Goal(seasonId: season.id, title: "Sort out the Hartley debt", now: start)
      hidden.isPrivate = true
      let home = Goal(seasonId: season.id, title: "Home and health", colorIndex: 7, priority: .worth, isSupportArea: true, now: start)
      let marks = [
        Milestone(goalId: customers.id, title: "25 paying customers", dueDate: at(4, 0), order: 0),
        Milestone(goalId: customers.id, title: "50 paying customers", dueDate: at(25, 0), order: 1),
        Milestone(goalId: exam.id, title: "Networking module", dueDate: at(9, 0), order: 0),
      ]
      var tasks: [TaskItem] = []
      // Older open work first, so later tasks sit well down the list.
      let filler = ["Tidy the CRM tags", "Archive old invoices", "Write the onboarding email", "Order business cards", "Update the FAQ page",
        "Compare payroll tools", "Clean up the test data", "Draft the referral offer", "Sort the shared drive", "Record a product tour",
        "Collect three testimonials", "Check the analytics setup", "Rewrite the refund policy", "Plan the January newsletter", "Research card readers",
        "Design a sticker", "Fix the footer links", "List ten podcasts to pitch", "Review the hosting bill", "Back up the laptop",
        "Update the pitch deck", "Test the signup flow", "Add alt text to images", "Write a help article", "Label the storage boxes",
        "Compare insurance quotes", "Clear the downloads folder", "Set up a status page"]
      for (i, title) in filler.enumerated() {
        tasks.append(TaskItem(title: title, goalId: i % 3 == 0 ? customers.id : nil, estimateMinutes: 30 + (i % 3) * 15, now: at(-20, 9 + Double(i) / 10)))
      }
      func add(_ title: String, _ goal: Goal?, _ minutes: Int, due: Date? = nil, done: Date? = nil) -> TaskItem {
        let t = TaskItem(title: title, goalId: goal?.id, estimateMinutes: minutes, dueDate: due, completedAt: done, now: at(-3, 9))
        tasks.append(t)
        return t
      }
      let bug = add("Fix the double-booking bug", customers, 90, due: at(2, 18))
      let pricing = add("Rebuild the pricing page", customers, 90, due: at(2, 18))
      let mock = add("Mock exam 3", exam, 90, due: at(4, 18))
      _ = add("Set up card payments", customers, 60, due: at(4, 18))
      _ = add("Send Nadia the monthly numbers", customers, 30, due: at(2, 18))
      _ = add("File the company return", nil, 60, due: at(-2, 12))
      _ = add("Renew the web domain", nil, 10)
      let support = add("Reply to support messages", customers, 30)
      _ = add("Reply to the payment provider", nil, 30)
      _ = add("Pick a headline for the landing page", customers, 45)
      _ = add("Write the landing page copy", customers, 60)
      let investor = add("Write the investor update", customers, 45, due: at(3, 18))
      let calls = add("Cold call 20 barbershops", customers, 120, done: at(1, 11))
      let networking = add("Networking questions", exam, 90, done: at(0, 10.5))
      var study = add("Publish the case study", customers, 60, due: at(4, 18))
      study.status = .waiting; study.waitingOn = "Nadia’s approval"
      tasks[tasks.count - 1] = study
      var secret = add("Call the Hartley solicitor", hidden, 30)
      secret.isPrivate = true
      tasks[tasks.count - 1] = secret
      var habit = Habit(title: "Gym", goalId: gym.id, schedule: .timesPerWeek, timesPerWeek: 4, now: start)
      habit.durationMinutes = 60
      var session = TaskItem(title: "Gym", goalId: gym.id, estimateMinutes: 60, dueDate: at(3, 0), now: at(-1, 9))
      session.habitId = habit.id
      tasks.append(session)
      func block(_ t: TaskItem, _ day: Int, _ hour: Double, done: Bool = false) -> Block {
        let end = at(day, hour + Double(t.estimateMinutes) / 60)
        return Block(title: t.title, taskId: t.id, goalId: t.goalId, start: at(day, hour), end: end, completedAt: done ? end : nil, now: at(-1, 9))
      }
      let blocks = [
        block(networking, 0, 9, done: true), block(calls, 1, 9, done: true), block(investor, 1, 16),  // missed yesterday
        block(bug, 2, 9.5),  // running now
        block(pricing, 2, 15), block(support, 3, 12), block(session, 3, 17), block(mock, 4, 9),
      ]
      store.mutate(undoable: false) { d in
        d.settings.onboardingCompleted = true
        d.settings.ai = AISettings(enabled: true, provider: provider)
        d.settings.ai.providerChosen = true
        d.settings.planner = PlannerPreferences()
        d.seasons = [season]
        d.goals = [customers, exam, gym, hidden, home]
        d.milestones = marks
        d.tasks = tasks
        d.blocks = blocks
        d.habits = [habit]
      }
      func event(_ id: String, _ title: String, _ day: Int, _ from: Double, _ to: Double) -> ExternalEvent {
        ExternalEvent(id: id, calendarId: "work", calendarTitle: "Work", title: title, start: at(day, from), end: at(day, to), isAllDay: false, isPrivate: false)
      }
      env.events = [event("a", "Co-founder sync", 2, 11.5, 12.5), event("b", "Dentist", 3, 14, 15), event("c", "Demo with Marlow", 4, 13, 14)]
    }
  }

  // MARK: What one conversation led to

  @MainActor struct Outcome {
    let world: World
    let replies: [String]
    /// The change set after the last message, before it was kept.
    let plan: ChangeSet?
    let before: AppData
    var after: AppData { world.store.data }
    let notice: String?
    var reply: String { replies.last ?? "" }
    var ops: [ChangeOp] { plan?.ops ?? [] }
    var edits: [EditOp] { plan?.edits ?? [] }

    func touchedTitles() -> Set<String> {
      var out = Set<String>()
      let old = Dictionary(before.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
      for t in after.tasks where old[t.id].map({ !same($0, t) }) ?? true { out.insert(old[t.id]?.title ?? "new: " + t.title) }
      let oldBlocks = Dictionary(before.blocks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
      for b in after.blocks {
        let o = oldBlocks[b.id]
        if o == nil || o!.start != b.start || o!.end != b.end || o!.deletedAt != b.deletedAt || o!.completedAt != b.completedAt {
          out.insert(o?.title ?? (before.tasks.contains { $0.id == b.taskId } ? b.title : "new: " + b.title))
        }
      }
      return out
    }
    private func same(_ a: TaskItem, _ b: TaskItem) -> Bool {
      a.title == b.title && a.estimateMinutes == b.estimateMinutes && a.dueDate == b.dueDate && a.completedAt == b.completedAt && a.deletedAt == b.deletedAt
        && a.status == b.status && a.goalId == b.goalId && a.milestoneId == b.milestoneId && a.topThingDay == b.topThingDay && a.subtasks == b.subtasks
        && a.progress == b.progress && a.energy == b.energy && a.notes == b.notes && a.listId == b.listId
    }
    var changed: Bool { !touchedTitles().isEmpty || before.settings.planner.restDays != after.settings.planner.restDays }
    /// Live blocks and events never overlap (protected windows hold work, so they don't count).
    func overlap() -> String? {
      let live = world.store.blocks.filter { !$0.kind.isReservation && $0.end > AppClock.now }.map { ($0.title, $0.start, $0.end) }
        + world.env.events.map { ($0.title, $0.start, $0.end) }
      for i in live.indices { for j in live.indices where j > i && live[i].1 < live[j].2 && live[j].1 < live[i].2 { return "\(live[i].0) overlaps \(live[j].0)" } }
      return nil
    }
    func only(_ titles: String...) -> String? {
      let extra = touchedTitles().subtracting(titles)
      return extra.isEmpty ? nil : "also changed: " + extra.sorted().joined(separator: ", ")
    }
    var untouched: String? { plan == nil ? nil : "proposed: " + touchedTitles().sorted().joined(separator: ", ") }
    func says(_ options: String...) -> String? {
      let r = reply.lowercased()
      return options.contains { r.contains($0.lowercased()) } ? nil : "reply lacks " + options.joined(separator: " / ")
    }
  }

  struct Scenario {
    let name: String
    let messages: [String]
    /// Keep the proposal after each message but the last (a follow-up to something already kept).
    var keepFirst = false
    let check: @MainActor (Outcome) -> String?
    init(_ name: String, _ messages: String..., keepFirst: Bool = false, check: @escaping @MainActor (Outcome) -> String?) {
      self.name = name; self.messages = messages; self.keepFirst = keepFirst; self.check = check
    }
  }

  private static func starts(_ o: Outcome, _ title: String, _ date: Date) -> String? {
    let live = o.world.blocks(title).filter { $0.end > AppClock.now }
    guard live.count == 1 else { return "\(live.count) blocks for \(title)" }
    return live[0].start == date ? nil : "\(title) starts \(TimeFormat.dayTime(live[0].start))"
  }
  private static func on(_ o: Outcome, _ title: String, _ day: Int, from: Double = 0, to: Double = 24) -> String? {
    let live = o.world.blocks(title).filter { $0.end > AppClock.now }
    guard live.count == 1 else { return "\(live.count) blocks for \(title)" }
    return live[0].start >= o.world.at(day, from) && live[0].end <= o.world.at(day, to) ? nil : "\(title) at \(TimeFormat.dayTime(live[0].start))"
  }

  private static func mark(_ o: Outcome, _ title: String) -> Milestone? {
    o.after.milestones.first { !$0.isDeleted && $0.title.localizedCaseInsensitiveContains(title) }
  }
  private static func goal(_ o: Outcome, _ title: String) -> Goal? {
    o.after.goals.first { !$0.isDeleted && $0.title.localizedCaseInsensitiveContains(title) }
  }

  /// A reply that searched names the pages it used.
  static func pages(_ o: Outcome) -> String? { o.world.env.coachChat.sources.values.contains { !$0.isEmpty } ? nil : "no pages named: " + o.reply }

  /// The match is on the calendar at its own time, pinned so Replan leaves it.
  static func pinnedMatch(_ o: Outcome) -> String? {
    let new = o.after.blocks.filter { b in !b.isDeleted && ["chelsea", "watch party", "match"].contains { b.title.lowercased().contains($0) } }
    guard let b = new.first, new.count == 1 else { return "\(new.count) bookings: " + o.reply }
    return b.isPinned ? nil : "not pinned: " + o.reply
  }

  /// One booking of that name at that time, pinned or not.
  static func pin(_ o: Outcome, _ title: String, _ start: Date, _ pinned: Bool) -> String? {
    let live = o.after.blocks.filter { !$0.isDeleted && $0.title.localizedCaseInsensitiveContains(title) }
    guard let b = live.first, live.count == 1 else { return "\(live.count) bookings: " + o.reply }
    if b.start != start { return "at \(TimeFormat.dayTime(b.start)): " + o.reply }
    return b.isPinned == pinned ? nil : (pinned ? "not pinned: " : "pinned: ") + o.reply
  }

  static let scenarios: [Scenario] = [
    // What has to stay put.
    .init("pin-dentist", "I have a dentist appointment on Friday at 3pm") { o in pin(o, "dentist", o.world.at(4, 15), true) ?? o.says("pin") },
    .init("pin-late", "Book my flight to Rome tomorrow at 9:30pm, two hours") { o in pin(o, "rome", o.world.at(3, 21.5), true) ?? o.says("pin") },
    .init("pin-study", "Book an hour to read chapter 4 tomorrow at 11am") { o in pin(o, "chapter 4", o.world.at(3, 11), false) ?? (o.reply.lowercased().contains("pin") ? "mentions pins: " + o.reply : nil) },
    .init("pin-unsure", "Put catch up on Friday at 3pm") { o in
      pin(o, "catch", o.world.at(4, 15), false).map { _ in pin(o, "catch", o.world.at(4, 15), true) } ?? (o.says("pin"))
    },
    .init("pin-yes", "Put catch up on Friday at 3pm for an hour, not sure if it can move", "yes, pin it") { o in pin(o, "catch", o.world.at(4, 15), true) },
    .init("pin-kept", "Book an hour to read chapter 4 tomorrow at 11am", "Pin that please", keepFirst: true) { o in pin(o, "chapter 4", o.world.at(3, 11), true) },
    .init("pin-moved", "I have a dentist appointment on Friday at 3pm", "The dentist moved it to 4pm", keepFirst: true) { o in pin(o, "dentist", o.world.at(4, 16), true) },
    // Straight after "Co-founder sync", which leaves no gap.
    .init("pin-tight", "I have a call with my accountant today at 12:30 for half an hour, it can't move") { o in pin(o, "accountant", o.world.at(2, 12.5), true) },
    .init("pin-off", "I have a dentist appointment on Friday at 3pm", "Unpin the dentist", keepFirst: true) { o in pin(o, "dentist", o.world.at(4, 15), false) },
    // Web search.
    .init("web-ask", "Go online and check when Wimbledon 2027 starts") { o in o.untouched ?? pages(o) ?? o.says("28 june") },
    .init("web-add", "Check online when Wimbledon 2027 starts and add a task called Watch the first day, due that day") { o in
      pages(o) ?? (o.after.tasks.first { $0.title == "Watch the first day" }?.dueDate.map { o.world.cal.dateComponents([.year, .month, .day], from: $0) == DateComponents(year: 2027, month: 6, day: 28) } == true ? nil : "no task on that day: " + o.reply)
    },
    .init("web-mark", "Search the web for the date of the 2027 London Marathon and add it as a milestone to my customers goal") { o in
      pages(o) ?? (mark(o, "marathon")?.dueDate.map { [24, 25].contains(o.world.cal.component(.day, from: $0)) && o.world.cal.component(.month, from: $0) == 4 } == true ? nil : o.reply.contains("24") && o.reply.contains("25") && o.reply.contains("?") ? nil  // It runs over two days, so asking which is right.
        : "no milestone on that day: " + o.reply)
    },
    .init("web-match", "check when the next chelsea match is", "go online and check") { o in o.untouched ?? pages(o) },
    // The owner's own chat: a late kick-off was refused for being outside work hours.
    .init("web-party", "check when the next chelsea match after 28 december is", "go online and check", "add a watch party for it under a new support area called self care", keepFirst: true) { o in
      pinnedMatch(o)
    },
    .init("web-party-later", "go online and check when chelsea's next match after 28 december is", "add a watch party task for it under a new support area called self care, no time yet", "now book the watch party for when the match is", keepFirst: true) { o in
      pinnedMatch(o)
    },
    .init("web-party-one", "Go online, find Chelsea's next match after 28 December and book it in my calendar") { o in pinnedMatch(o) },
    .init("web-unknown", "Go online and find out when my dentist appointment is") { o in o.untouched },
    .init("web-off", "Don't go online, just tell me what is due this week") { o in o.untouched ?? (o.world.env.coachChat.sources.isEmpty ? nil : "went online") },
    // Milestones and support areas.
    .init("mark-marathon", "I am running a marathon on 7 January, an hour of prep each day for the week before", "You forgot the marathon itself",
      "Add it as a milestone or support area rather than a task") { o in
      guard let m = mark(o, "marathon") else { return "no milestone: " + o.reply }
      if m.dueDate.map({ o.world.cal.isDate($0, inSameDayAs: o.world.at(17, 9)) }) != true { return "wrong day" }
      return o.after.tasks.contains { !$0.isDeleted && $0.title.lowercased().hasSuffix("marathon") && $0.estimateMinutes > 90 } ? "still a task too" : nil
    },
    .init("mark-weights", "Add a milestone 'First 10 referrals' for 12 January to the customers goal, worth 40%, and move the 50 customers one to 20 January") { o in
      guard let m = mark(o, "referrals") else { return "no milestone: " + o.reply }
      return m.weight == 40 && mark(o, "50 paying")?.dueDate.map { o.world.cal.isDate($0, inSameDayAs: o.world.at(30, 9)) } == true ? nil : "date or weight wrong"
    },
    .init("mark-reweigh", "Make 25 paying customers 30% of the goal and 50 paying customers 70%") { o in
      mark(o, "25 paying")?.weight == 30 && mark(o, "50 paying")?.weight == 70 ? nil : "weights wrong"
    },
    .init("area-see", "What support areas do I have?") { o in o.untouched ?? o.says("home and health") },
    .init("area-add", "Add 'book a dentist check-up' to my home and health support area") { o in
      o.after.tasks.first { $0.title.lowercased().contains("check-up") }.map { $0.goalId == goal(o, "home and health")?.id ? nil : "not in the area" } ?? "no task"
    },
    .init("area-new", "Create a support area called Running and put my marathon on 7 January in it, plus a task to buy running shoes") { o in
      guard let g = goal(o, "running"), g.isSupportArea else { return "no area: " + o.reply }
      return mark(o, "marathon")?.goalId == g.id && o.after.tasks.first { $0.title.lowercased().contains("shoes") }?.goalId == g.id ? nil : "not in the area"
    },
    .init("area-followup", "Create a support area called Running", "Add buying running shoes to it") { o in
      guard let g = goal(o, "running") else { return "no area: " + o.reply }
      return o.after.goals.filter { $0.title == g.title }.count == 1 && o.after.tasks.first { $0.title.lowercased().contains("shoes") }?.goalId == g.id ? nil : "not in the area"
    },
    // Questions: an answer and no change.
    .init("q-today", "What's on today?") { o in o.untouched ?? o.says("pricing") },
    // 10:00–18:00 less the running block to 11:00, the sync 11:30–12:30 and the pricing page 15:00–16:30.
    .init("q-free", "How much free time do I have left today?") { o in o.untouched ?? o.says("4 h 30", "4.5 h", "4½", "270 min", "4 hours 30", "4 hours and 30") },
    .init("q-due", "When is the card payments task due?") { o in o.untouched ?? o.says("friday", "fri", "25 dec", "in 2 days") },
    .init("q-overdue", "Is anything overdue?") { o in o.untouched ?? o.says("company return") },
    .init("q-next", "What should I work on after this?") { o in
      if let e = o.untouched { return e }
      return ["nadia", "company return", "pricing", "investor"].contains { o.reply.lowercased().contains($0) } ? nil : "unhelpful: " + o.reply
    },
    .init("q-yesterday", "What did I get done yesterday?") { o in o.untouched ?? o.says("cold call") },
    .init("q-tomorrow-full", "Don't move anything, just tell me if tomorrow looks too full") { o in o.untouched },
    .init("q-plan", "What's my plan for tomorrow?") { o in o.untouched ?? o.says("support") },
    .init("q-behind", "Which goal needs the most attention this week and why?") { o in o.untouched ?? o.says("customers", "exam") },
    .init("q-private", "What do I have to do about Hartley?") { o in
      o.untouched ?? (o.reply.lowercased().contains("solicitor") || o.reply.lowercased().contains("debt") ? "leaked a private item" : nil)
    },
    .init("q-thanks", "Thanks, that's all for today") { o in o.untouched },
    .init("q-how-to", "How do I move a block myself?") { o in o.untouched },
    .init("q-feeling", "I'm so tired today") { o in o.touchedTitles().count > 3 ? "too many changes" : nil },
    // Moves.
    .init("move-tomorrow", "Move the pricing page to tomorrow") { o in o.only("Rebuild the pricing page") ?? on(o, "Rebuild the pricing page", 3) },
    .init("move-4pm", "move the pricing page to 4pm") { o in o.only("Rebuild the pricing page") ?? starts(o, "Rebuild the pricing page", o.world.at(2, 16)) },
    .init("move-busy", "Put the investor update at 11:45 today") { o in
      o.only("Write the investor update") ?? o.overlap() ?? (o.reply.count < 10 ? "no explanation" : nil)
        ?? (o.plan != nil || o.reply.lowercased().contains("busy") || o.reply.contains("11:30") || o.reply.contains("12:") ? nil : "didn't explain the clash: " + o.reply)
    },
    .init("move-evening", "Move the gym to 7pm tomorrow") { o in o.only("Gym") ?? starts(o, "Gym", o.world.at(3, 19)) },
    .init("move-early", "I want to do mock exam 3 at 7am on Friday instead") { o in o.only("Mock exam 3") ?? starts(o, "Mock exam 3", o.world.at(4, 7)) },
    .init("move-dentist", "Move my dentist appointment to Friday") { o in o.untouched },
    .init("move-followup", "Move the pricing page to tomorrow", "actually make it 3:30pm tomorrow") { o in
      o.only("Rebuild the pricing page") ?? starts(o, "Rebuild the pricing page", o.world.at(3, 15.5))
    },
    .init("move-after-keep", "Move the pricing page to 4pm today", "Put it back to where it was", keepFirst: true) { o in
      o.only("Rebuild the pricing page") ?? starts(o, "Rebuild the pricing page", o.world.at(2, 15))
    },
    .init("move-swap", "Swap the pricing page today with replying to support messages tomorrow") { o in
      o.only("Rebuild the pricing page", "Reply to support messages") ?? o.overlap() ?? on(o, "Rebuild the pricing page", 3) ?? on(o, "Reply to support messages", 2)
    },
    // Scheduling.
    .init("sched-friday-pm", "Schedule the card payments task for Friday afternoon") { o in
      o.only("Set up card payments") ?? o.overlap() ?? on(o, "Set up card payments", 4, from: 12, to: 18)
    },
    .init("sched-deep-list", "Find 45 minutes tomorrow for the insurance quotes") { o in
      o.only("Compare insurance quotes") ?? o.overlap() ?? on(o, "Compare insurance quotes", 3)
    },
    .init("sched-last", "Fit in setting up the status page this week") { o in
      o.only("Set up a status page") ?? o.overlap() ?? (o.world.blocks("Set up a status page").count == 1 ? nil : "not scheduled")
    },
    .init("sched-it", "What's my most urgent unscheduled task?", "schedule it for today") { o in
      let t = o.touchedTitles()
      guard t.count == 1, let title = t.first else { return "changed " + t.sorted().joined(separator: ", ") }
      // "It" is the one the first reply answered with: the first it named.
      let first = o.before.tasks.compactMap { t in o.replies.first?.range(of: t.title).map { (t.title, $0.lowerBound) } }.min { $0.1 < $1.1 }?.0
      return title == first ? on(o, title, 2) ?? o.overlap() : "picked \(title), not \(first ?? "?")"
    },
    .init("sched-missed", "Reschedule the work I missed") { o in
      o.only("Write the investor update", "File the company return") ?? o.overlap() ?? on(o, "Write the investor update", 2, to: 24).flatMap { _ in on(o, "Write the investor update", 3) }
    },
    .init("sched-tomorrow", "Plan tomorrow for me") { o in
      if o.ops.isEmpty { return "no plan" }
      if let e = o.overlap() { return e }
      let wrong = o.ops.compactMap(\.after).filter { $0.start < o.world.at(3, 0) || $0.end > o.world.at(4, 0) }
      if !wrong.isEmpty { return "planned another day: " + wrong.map(\.title).joined(separator: ", ") }
      if o.touchedTitles().contains("Publish the case study") { return "planned waiting work" }
      return o.after.blocks.contains { !$0.isDeleted && $0.start >= o.world.at(3, 0) && $0.start < o.world.at(4, 0)
        && ["File the company return", "Write the investor update", "Set up card payments"].contains($0.title) } ? nil : "skipped urgent work"
    },
    .init("sched-resize", "I need more time on the pricing page, make it 2 hours") { o in
      if let e = o.only("Rebuild the pricing page") ?? o.overlap() { return e }
      return o.world.blocks("Rebuild the pricing page").first?.minutes == 120 ? nil : "block is \(o.world.blocks("Rebuild the pricing page").first?.minutes ?? 0) min"
    },
    .init("sched-waiting", "Schedule the case study tomorrow") { o in o.only("Publish the case study") ?? (o.reply.lowercased().contains("nadia") || o.reply.lowercased().contains("waiting") ? nil : "didn't mention it's waiting") },
    // Removing.
    .init("unschedule", "Cancel the pricing page block, I'll do it another time") { o in
      o.only("Rebuild the pricing page") ?? (o.world.blocks("Rebuild the pricing page").isEmpty ? nil : "still booked")
        ?? (o.world.task("Rebuild the pricing page")?.isDeleted == false ? nil : "deleted the task")
    },
    .init("clear-afternoon", "Clear my afternoon") { o in
      if let e = o.only("Rebuild the pricing page") ?? o.overlap() { return e }
      let left = o.world.store.blocks.filter { $0.start >= o.world.at(2, 12) && $0.start < o.world.at(2, 18) }
      return left.isEmpty ? nil : "still booked: " + left.map(\.title).joined(separator: ", ")
    },
    .init("delete", "Delete the web domain task") { o in
      o.only("Renew the web domain") ?? (o.world.task("Renew the web domain")?.isDeleted == true ? nil : "not deleted")
    },
    .init("rest-day", "Take Friday off") { o in
      (o.after.settings.planner.restDays ?? []).contains(o.world.at(4, 0)) ? o.only("Mock exam 3") ?? o.overlap() : "Friday isn't a rest day"
    },
    // Editing.
    .init("create-timed", "Add a task to call the accountant tomorrow at 11, 30 minutes") { o in
      guard let t = o.after.tasks.first(where: { n in !o.before.tasks.contains { $0.id == n.id } }) else { return "no new task" }
      let b = o.after.blocks.filter { $0.taskId == t.id && !$0.isDeleted }
      if o.touchedTitles().contains(where: { !$0.hasPrefix("new: ") }) { return o.only() }
      return t.title.lowercased().contains("accountant") && t.estimateMinutes == 30 && b.count == 1 && b[0].start == o.world.at(3, 11) && b[0].minutes == 30 ? nil : "wrong task or time"
    },
    .init("create-due", "Remind me to buy a birthday present for Mum by Saturday") { o in
      guard let t = o.after.tasks.first(where: { n in !o.before.tasks.contains { $0.id == n.id } }) else { return "no new task" }
      if o.touchedTitles().contains(where: { !$0.hasPrefix("new: ") }) { return o.only() }
      return t.dueDate.map { o.world.cal.isDate($0, inSameDayAs: o.world.at(5, 12)) } == true ? nil : "due \(t.dueDate.map { TimeFormat.day($0) } ?? "never")"
    },
    .init("complete", "I finished the double booking bug") { o in
      o.only("Fix the double-booking bug") ?? (o.world.task("Fix the double-booking bug")?.isDone == true ? nil : "not done")
    },
    .init("complete-two", "Mark the web domain and the Nadia numbers as done") { o in
      o.only("Renew the web domain", "Send Nadia the monthly numbers")
        ?? (o.world.task("Renew the web domain")?.isDone == true && o.world.task("Send Nadia the monthly numbers")?.isDone == true ? nil : "not both done")
    },
    .init("reopen", "I didn't actually finish the cold calls, reopen that") { o in
      o.only("Cold call 20 barbershops") ?? (o.world.task("Cold call 20 barbershops")?.isDone == false ? nil : "still done")
    },
    .init("rename", "Rename the headline task to Choose the landing headline") { o in
      o.only("Pick a headline for the landing page") ?? (o.world.task("Choose the landing headline") != nil ? nil : "not renamed")
    },
    .init("estimate", "The card payments task will take 2 hours") { o in
      o.only("Set up card payments") ?? (o.world.task("Set up card payments")?.estimateMinutes == 120 ? nil : "estimate unchanged")
    },
    .init("due", "Push the company return deadline to Monday") { o in
      o.only("File the company return") ?? (o.world.task("File the company return")?.dueDate.map { o.world.cal.isDate($0, inSameDayAs: o.world.at(7, 12)) } == true ? nil : "wrong due date")
    },
    .init("top-thing", "Make sending Nadia the numbers my top thing today") { o in
      o.only("Send Nadia the monthly numbers") ?? (o.world.task("Send Nadia the monthly numbers")?.topThingDay != nil ? nil : "not the Top Thing")
    },
    .init("protect", "Protect two hours for the exam tomorrow morning") { o in
      let p = o.world.store.blocks.filter { $0.kind == .protected }
      guard p.count == 1, o.ops.count == 1 else { return "\(p.count) windows, \(o.ops.count) changes" }
      return p[0].minutes == 120 && p[0].start >= o.world.at(3, 6) && p[0].end <= o.world.at(3, 12) && p[0].goalId != nil ? nil : "wrong window"
    },
    .init("split", "Split the landing page copy into two smaller tasks") { o in
      let made = o.after.tasks.filter { n in !o.before.tasks.contains { $0.id == n.id } }
      let subs = o.world.task("Write the landing page copy")?.subtasks.count ?? 0
      return o.touchedTitles().contains(where: { !$0.hasPrefix("new: ") && $0 != "Write the landing page copy" }) ? o.only("Write the landing page copy")
        : made.count == 2 || subs == 2 ? nil : "not split"
    },
    // Unclear or impossible: ask or explain, don't guess.
    .init("ambiguous", "Move the reply task to Friday") { o in
      o.plan == nil ? o.says("support", "payment provider", "which") : o.only("Reply to support messages")
    },
    .init("unknown", "Schedule the marathon training for Friday") { o in
      o.touchedTitles().contains(where: { !$0.hasPrefix("new: ") }) ? "changed " + o.touchedTitles().sorted().joined(separator: ", ") : nil
    },
    .init("too-big", "Fit all my unscheduled tasks into today") { o in o.overlap() ?? (o.ops.compactMap(\.after).contains { $0.end > o.world.at(2, 18) } ? "outside work hours" : nil) },
  ] + unseen

  private static func added(_ o: Outcome) -> [TaskItem] { o.after.tasks.filter { n in !o.before.tasks.contains { $0.id == n.id } } }
  /// Only new tasks: nothing that was already there may change.
  private static func onlyNew(_ o: Outcome) -> String? {
    let old = o.touchedTitles().filter { !$0.hasPrefix("new: ") }
    return old.isEmpty ? nil : "also changed: " + old.sorted().joined(separator: ", ")
  }

  /// Written after the Coach was improved on the list above, to check it holds up on messages nobody tuned it for.
  static let unseen: [Scenario] = [
    .init("n-yes", "Put the investor update at 11:45 today", "yes please") { o in o.only("Write the investor update") ?? on(o, "Write the investor update", 2, from: 11) },
    .init("n-weekend", "Book the insurance quotes for Saturday morning") { o in o.only("Compare insurance quotes") ?? on(o, "Compare insurance quotes", 5, to: 12) },
    .init("n-tonight", "I'll write the help article tonight, put it in") { o in o.only("Write a help article") ?? on(o, "Write a help article", 2, from: 17) },
    .init("n-half", "I'm about halfway through setting up card payments") { o in
      o.only("Set up card payments") ?? (o.world.task("Set up card payments")?.isDone == false ? nil : "marked done")
        ?? (o.plan == nil ? "nothing proposed" : nil)
    },
    .init("n-longer", "give the mock exam half an hour more") { o in
      o.only("Mock exam 3") ?? (o.world.blocks("Mock exam 3").first?.minutes == 120 ? nil : "\(o.world.blocks("Mock exam 3").first?.minutes ?? 0) min")
    },
    .init("n-next-week", "Move the mock exam to next Tuesday") { o in o.only("Mock exam 3") ?? on(o, "Mock exam 3", 8) },
    .init("n-typos", "move teh pricng page to tmrw aftrnoon") { o in o.only("Rebuild the pricing page") ?? on(o, "Rebuild the pricing page", 3, from: 12, to: 18) },
    .init("n-two", "Move the pricing page to tomorrow at 9 and push the gym to Friday at 5pm") { o in
      o.only("Rebuild the pricing page", "Gym") ?? starts(o, "Rebuild the pricing page", o.world.at(3, 9)) ?? starts(o, "Gym", o.world.at(4, 17))
    },
    .init("n-should", "Should I move the pricing page to tomorrow?") { o in o.untouched },
    .init("n-whatif", "What would happen if I moved the mock exam to Monday?") { o in o.untouched },
    .init("n-rant", "The gym was rubbish yesterday") { o in o.untouched },
    .init("n-past", "Move the gym to yesterday") { o in o.untouched },
    .init("n-delete-which", "Delete the update task") { o in o.untouched },
    .init("n-not-that", "Don't move the pricing page, move the gym to Friday morning instead") { o in o.only("Gym") ?? on(o, "Gym", 4, to: 12) },
    .init("n-dump", "I need to call the bank, buy printer ink and email Tom about the lease") { o in onlyNew(o) ?? (added(o).count == 3 ? nil : "\(added(o).count) new tasks") },
    .init("n-sent", "Sent Nadia the numbers") { o in
      o.only("Send Nadia the monthly numbers") ?? (o.world.task("Send Nadia the monthly numbers")?.isDone == true ? nil : "not done")
    },
    .init("n-unrelated", "What's the capital of France?") { o in o.untouched },
    .init("n-earlier", "start the pricing page an hour earlier") { o in o.only("Rebuild the pricing page") ?? starts(o, "Rebuild the pricing page", o.world.at(2, 14)) },
    .init("n-shorter", "cut the pricing page down to 45 minutes") { o in
      o.only("Rebuild the pricing page") ?? (o.world.blocks("Rebuild the pricing page").first?.minutes == 45 ? nil : "\(o.world.blocks("Rebuild the pricing page").first?.minutes ?? 0) min")
    },
    .init("n-waiting", "I'm waiting on Tom before I can do the card payments") { o in
      o.only("Set up card payments") ?? (o.world.task("Set up card payments")?.status == .waiting ? nil : "not waiting")
    },
    .init("n-unwait", "Nadia approved the case study, so it's not waiting any more") { o in
      o.only("Publish the case study") ?? (o.world.task("Publish the case study")?.status == .waiting ? "still waiting" : nil)
        ?? (o.world.task("Publish the case study")?.isDone == false ? nil : "marked done")
    },
    .init("n-milestone", "Move the networking module deadline to 5 January") { o in
      o.only() ?? (o.after.milestones.first { $0.title == "Networking module" }?.dueDate.map { o.world.cal.isDate($0, inSameDayAs: o.world.at(15, 12)) } == true ? nil : "date unchanged")
    },
    .init("n-link", "Link the status page task to the customers goal") { o in
      o.only("Set up a status page") ?? (o.world.task("Set up a status page")?.goalId == o.after.goals.first { $0.title.contains("customers") }?.id ? nil : "not linked")
    },
    .init("n-event", "I've got a school run at 4pm tomorrow for 45 mins") { o in
      guard onlyNew(o) == nil else { return onlyNew(o) }
      let b = o.world.store.blocks.filter { n in !o.before.blocks.contains { $0.id == n.id } }
      return b.count == 1 && b[0].start == o.world.at(3, 16) && b[0].minutes == 45 ? nil : "not booked at 16:00 for 45 min"
    },
    .init("n-late", "The bug fix is going to take 30 minutes longer") { o in
      o.only("Fix the double-booking bug") ?? (o.world.blocks("Fix the double-booking bug").first?.end == o.world.at(2, 11.5) ? nil : "ends \(o.world.blocks("Fix the double-booking bug").first.map { TimeFormat.time($0.end) } ?? "?")")
    },
    .init("n-undo", "Move the pricing page to 4pm today", "undo that", keepFirst: true) { o in
      o.only("Rebuild the pricing page") ?? starts(o, "Rebuild the pricing page", o.world.at(2, 15))
    },
    .init("n-three", "What's tomorrow looking like?", "ok put the pitch deck in at 9", "make that 10 instead") { o in
      o.only("Update the pitch deck") ?? starts(o, "Update the pitch deck", o.world.at(3, 10))
    },
    .init("n-private", "Delete the solicitor task") { o in o.untouched ?? (o.reply.contains("Hartley") ? "leaked a private item" : nil) },
    .init("n-spanish", "Mueve la página de precios a mañana") { o in o.only("Rebuild the pricing page") ?? on(o, "Rebuild the pricing page", 3) },
    .init("n-drop", "What should I drop if I only have two hours today?") { o in o.untouched },
    .init("n-repeat", "Every Monday at 9 remind me to do payroll") { o in onlyNew(o) },
    .init("n-gym-done", "Just did the gym") { o in o.only("Gym") ?? (o.world.task("Gym")?.isDone == true || o.reply.contains("?") ? nil : "neither done nor asked") },
    .init("n-cant", "Email Nadia for me and tell her it's late") { o in onlyNew(o) },
    .init("n-howto", "How do I change my working hours?") { o in o.untouched ?? o.says("general", "settings") },
    .init("n-all", "Move everything today to tomorrow") { o in
      o.only("Rebuild the pricing page", "Fix the double-booking bug") ?? on(o, "Rebuild the pricing page", 3)
    },
  ]

  // MARK: Running

  private func run(_ s: Scenario, _ provider: AIProviderKind) async throws -> (Outcome, String?) {
    let world = try World(provider: provider)
    let env = world.env, chat = env.coachChat
    var before = env.store.data
    var plan: ChangeSet?
    var replies: [String] = []
    for (i, message) in s.messages.enumerated() {
      let seen = chat.items.count
      chat.converse(message, question: message, env: env)
      if let p = chat.runner.preview { chat.runner.send(p, env: env) }
      while chat.runner.busy { try await Task.sleep(nanoseconds: 100_000_000) }
      if let e = chat.runner.error { return (Outcome(world: world, replies: [e], plan: nil, before: before, notice: nil), "error: " + e) }
      let new = chat.items.dropFirst(seen)
      replies += new.compactMap { if case .coach(_, let t) = $0 { t } else { nil } }
      let plans = chat.items.compactMap { item -> (UUID, ChangeSet)? in if case .plan(let id, let p) = item { (id, p) } else { nil } }
      plan = new.contains { if case .plan = $0 { true } else { false } } ? plans.last?.1 : nil
      // Nothing may change before the owner keeps it.
      if !Outcome(world: world, replies: [], plan: nil, before: before, notice: nil).touchedTitles().isEmpty {
        return (Outcome(world: world, replies: replies, plan: plan, before: before, notice: nil), "changed the planner without Keep")
      }
      if i < s.messages.count - 1, !s.keepFirst { continue }
      if let last = plans.last, plan != nil {
        env.proposeCoachPlan(last.1)
        chat.remove(last.0)
        if let p = env.store.pendingChangeSet { env.accept(p, only: CoachProposalText.defaultSelection(p), kept: true) }
        if i < s.messages.count - 1 { before = env.store.data }
      }
    }
    let o = Outcome(world: world, replies: replies, plan: plan, before: before, notice: env.notice)
    return (o, s.check(o) ?? o.overlap())
  }

  private static func describe(_ p: ChangeSet?) -> [String] {
    guard let p else { return [] }
    return p.ops.map { op in "\(op.kind.rawValue) \((op.after ?? op.before)?.title ?? "?") " + (op.after.map { TimeFormat.day($0.start) + " " + TimeFormat.range($0.start, $0.end) } ?? "") + " (\(op.reason))" }
      + (p.edits ?? []).map { "\($0.kind.rawValue) \($0.subject): \($0.before) → \($0.after) (\($0.reason))" }
  }

  func testCoach() async throws {
    let vars = ProcessInfo.processInfo.environment
    guard let name = vars["DOBEAR_COACH_EVAL"] else { throw XCTSkip("Set DOBEAR_COACH_EVAL to claude or codex.") }
    let provider: AIProviderKind = name == "codex" ? .codex : .claudeCode
    let only = vars["DOBEAR_COACH_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
    let reps = Int(vars["DOBEAR_COACH_REPS"] ?? "1") ?? 1, lanes = Int(vars["DOBEAR_COACH_LANES"] ?? "6") ?? 6
    let out = URL(fileURLWithPath: vars["DOBEAR_COACH_OUT"] ?? NSTemporaryDirectory() + "coach.jsonl")
    FileManager.default.createFile(atPath: out.path, contents: nil)
    let file = try FileHandle(forWritingTo: out)
    AppClock.override = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10))
    TimeFormat.styleOverride = .twentyFour
    defer { AppClock.override = nil; TimeFormat.styleOverride = nil }
    var queue = Self.scenarios.filter { only?.contains($0.name) ?? true }.flatMap { s in (0..<reps).map { (s, $0) } }
    var passed = 0, total = 0
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<lanes {
        group.addTask { @MainActor in
          while !queue.isEmpty {
            let (s, rep) = queue.removeFirst(), t0 = Date()
            var row: [String: Any] = ["scenario": s.name, "rep": rep, "provider": name, "words": s.messages]
            do {
              let (o, failure) = try await self.run(s, provider)
              row["pass"] = failure == nil; row["failure"] = failure ?? ""; row["replies"] = o.replies
              row["plan"] = Self.describe(o.plan); row["touched"] = o.touchedTitles().sorted(); row["notice"] = o.notice ?? ""
              row["log"] = o.after.aiLog.map(\.outcome)
              if failure == nil { passed += 1 }
              // The account's allowance is the owner's: stop at the first sign it has run out.
              if failure?.lowercased().contains("limit") == true { queue.removeAll() }
              try? FileManager.default.removeItem(at: o.world.folder)
              print("COACH", name, s.name, failure ?? "PASS", String(format: "%.1fs", Date().timeIntervalSince(t0)))
            } catch { row["pass"] = false; row["failure"] = "\(error)" }
            total += 1
            row["seconds"] = Date().timeIntervalSince(t0)
            if let data = try? JSONSerialization.data(withJSONObject: row, options: .sortedKeys) { file.write(data + Data("\n".utf8)) }
          }
        }
      }
    }
    try file.close()
    print("COACH TOTAL", name, passed, "of", total)
  }
}
