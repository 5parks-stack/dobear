import DoBearCore
import SwiftUI

/// Goals tab (option A): the overview and one subject's page, with an invented exam season as data
/// (the five papers of Luke's cloud certificate, units due before pinned exams, focus sessions so the burn-up has a line).
/// `--goals` renders only these, into snapshots/goals/.
@MainActor enum GoalsDemo {
  static var basics: UUID?

  static func seed(_ env: AppEnvironment) {
    var cal = Calendar(identifier: .gregorian)
    cal.firstWeekday = 2
    // Day 0 is the Tuesday of this week, when the season starts.
    let first = cal.date(byAdding: .day, value: 1, to: cal.dateInterval(of: .weekOfYear, for: Date())!.start)!
    func date(_ day: Int, _ hour: Double = 0) -> Date { cal.date(byAdding: .day, value: day, to: first)!.addingTimeInterval(hour * 3600) }
    let label = DateFormatter()
    label.locale = Locale(identifier: "en_GB")
    label.dateFormat = "EEE d MMM"
    let now = date(4, 10.5)  // Saturday, 10:30
    AppClock.override = now
    DS.motionEnabled = false
    env.selectedDate = now
    let season = Season(
      title: "Season 1", start: date(0), end: date(21),
      manifesto: Manifesto(title: DemoWorkspace.letterTitle, body: DemoWorkspace.letter, signedName: DemoWorkspace.firstName, signedAt: date(0))
        .with(lead: DemoWorkspace.letterLead))
    let purpose = "To run our servers myself"
    // (title, colour, symbol, units, exam day)
    let subjects: [(String, Int, String, [String], Int)] = [
      ("Cloud basics", 0, "cloud", [
        "Part 1 · Regions and zones", "Part 2 · Virtual machines", "Part 3 · Containers",
        "Part 4 · Load balancing", "Parts 5–6 · Monitoring and alerts",
        "Parts 7–8 · Backups and recovery"], 15),
      ("Networking", 1, "network", [
        "Parts 1–2 · Addresses and subnets", "Part 3 · Routing", "Part 4 · Domain names",
        "Part 5 · Firewalls", "Part 6 · Private links", "Parts 7–8 · Finding faults"], 16),
      ("Security", 2, "lock.shield", [
        "Parts 1–2 · Users and roles", "Part 3 · Access rules", "Parts 4–5 · Keys and encryption",
        "Part 6 · Audit logs", "Part 7 · Secrets", "Part 8 · Incident drills"], 18),
      ("Databases", 3, "cylinder", [
        "Part 1 · Choosing a database", "Part 2 · Indexes", "Part 3 · Replicas",
        "Part 4 · Caching", "Part 5 · Moving data", "Part 6 · Restoring a backup"], 20),
      ("Cost and scaling", 4, "chart.bar", [
        "Parts 1–2 · Reading the bill", "Part 3 · Budgets and alerts",
        "Part 4 · Scaling rules", "Parts 5–6 · Queues and workers", "Part 7 · Storage tiers",
        "Part 8 · Planning for a busy day"], 21),
    ]
    let revisionDue = [13, 14, 16, 18, 19]
    var goals: [Goal] = [], milestones: [Milestone] = [], tasks: [TaskItem] = []
    var blocks: [Block] = [], sessions: [FocusSession] = []
    for (i, s) in subjects.enumerated() {
      var g = Goal(seasonId: season.id, title: s.0, colorIndex: s.1, priority: .must, notes: purpose)
      g.symbol = s.2
      g.why = purpose
      if i == 0 {
        g.why = "Every other paper builds on this one. Getting it right means I can fix the app at any hour without calling anyone."
        basics = g.id
      }
      goals.append(g)
      for (j, unit) in s.3.enumerated() {
        let m = Milestone(goalId: g.id, title: unit, dueDate: date(revisionDue[i], 14), isDone: i == 3 && j == 0, order: j)
        milestones.append(m)
        var t = TaskItem(title: "\(s.0) – \(unit)", goalId: g.id, milestoneId: m.id, estimateMinutes: 120)
        if i == 3 && j == 0 { t.completedAt = date(2, 18) }
        tasks.append(t)
      }
      let exam = Milestone(goalId: g.id, title: "Final exam · \(label.string(from: date(s.4)))", dueDate: date(s.4, 14), isPinned: true, order: s.3.count)
      milestones.append(exam)
      tasks.append(TaskItem(title: "\(s.0) – Timed past paper", goalId: g.id, milestoneId: exam.id, estimateMinutes: 120))
      if i == 0 {
        tasks.append(TaskItem(title: "\(s.0) – Revise parts 1–4", goalId: g.id, milestoneId: exam.id, estimateMinutes: 120))
        tasks.append(TaskItem(title: "\(s.0) – Revise parts 5–8", goalId: g.id, milestoneId: exam.id, estimateMinutes: 120))
      }
    }
    // Focus: (goal, day, start hour, hours, completed)
    let work: [(Int, Int, Double, Double, Bool)] = [
      (0, 0, 9, 1.5, true), (0, 1, 14, 2, true), (0, 3, 10, 1, true), (0, 4, 14, 2, false), (0, 5, 10, 2, false),
      (1, 1, 9, 1, true), (1, 5, 15, 1.5, false),
      (2, 2, 11, 1.5, true), (2, 4, 17, 1, false),
      (3, 0, 16, 1, true), (3, 2, 9, 2, true), (3, 3, 15, 1, true),
      (4, 3, 17, 0.5, true),
    ]
    for (g, d, h, len, done) in work {
      let goal = goals[g]
      let start = date(d, h), end = start.addingTimeInterval(len * 3600)
      let b = Block(title: goal.title, goalId: goal.id, start: start, end: end, completedAt: done ? end : nil)
      blocks.append(b)
      if done {
        var s = FocusSession(title: goal.title, blockId: b.id, goalId: goal.id, start: start, plannedMinutes: Int(len * 60))
        s.end = end
        sessions.append(s)
      }
    }
    var admin = Goal(seasonId: season.id, title: "Flat jobs", colorIndex: 7, priority: .worth, isSupportArea: true)
    admin.symbol = "scope"
    goals.append(admin)
    env.store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.ai.enabled = true
      d.seasons = [season]
      d.goals = goals
      d.milestones = milestones
      d.tasks = tasks
      d.blocks = blocks
      d.sessions = sessions
      d.reflections = []
      d.notes = []
      d.habits = []
      // The lower cards on the goal page: history, notes and journal for the first subject.
      if let basics {
        d.goalHistory = [
          GoalStatusEntry(goalId: basics, date: date(0, 9), status: .notStarted, note: "Season started", now: date(0, 9)),
          GoalStatusEntry(goalId: basics, date: date(1, 16), status: .onPace, note: "On pace after two sessions", now: date(1, 16)),
          GoalStatusEntry(goalId: basics, date: date(3, 11), status: .behind, note: "Part 1 ran over", now: date(3, 11)),
        ]
        d.notes = [
          Note(text: "Two zones as a minimum, every single time", pinned: true, goalId: basics, now: date(1, 15)),
          Note(text: "Go over load balancer types before the timed paper", goalId: basics, now: date(3, 12)),
        ]
        var entry = Reflection(kind: .note, date: date(3, 12), text: "Load balancing made sense once I drew our own app. It took all evening and then it held under a fake rush.", now: date(3, 12))
        entry.goalId = basics
        d.reflections = [entry]
      }
    }
    env.store.propose(nil)
    env.selectedSeasonID = season.id
  }

  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    UserDefaults.standard.set(false, forKey: SidebarPrefs.hidden)
    let size = CGSize(width: 1440, height: 900)
    env.screen = .goals
    env.selectedGoal = nil
    try render("goals/overview", AnyView(RootView()), size)
    // Minimum window with the sidebar shown: the side cards stack under the table.
    try render("goals/overview-1100x720", AnyView(RootView()), CGSize(width: 1100, height: 720))
    if let basics {
      env.selectedGoal = basics
      try render("goals/detail", AnyView(RootView()), size)
      env.selectedGoal = basics
      try render("goals/detail-full", AnyView(RootView()), CGSize(width: 1440, height: 1700))
      env.selectedGoal = nil
      try render("goals/detail-narrow", AnyView(GoalDetailView(goalId: basics) {}), CGSize(width: 760, height: 2300))
    }
  }
}
