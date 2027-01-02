import DoBearCore
import DoBearPlanner
import SwiftUI

/// Tasks/Notes redesign (tasks3): rail + list, inspector, Upcoming with events, New event sheet, Notes tab, narrow Tasks.
/// `--tasks3` renders only these, into snapshots/tasks3/, at 1100×720 and 1440×900 in dark and light.
@MainActor enum Tasks3Demo {
  static func seed(_ env: AppEnvironment) {
    let store = env.store
    R7bDemo.seed(store)
    guard !store.tasks.contains(where: { $0.title == "Timed test: security" }) else { return }
    let now = AppClock.now
    let cal = Calendar.current
    let today = cal.startOfDay(for: now)
    let goals = store.goals
    let exam = TaskList(name: "Cloud exam", colorIndex: 3, symbol: "graduationcap", order: 0)
    let security = TaskList(name: "Security", colorIndex: 3, symbol: "lock.shield", order: 0, parentId: exam.id)
    let networking = TaskList(name: "Networking", colorIndex: 1, symbol: "network", order: 1, parentId: exam.id)
    var stretches = TaskItem(title: "Hip mobility", goalId: goals[2].id, estimateMinutes: 5, dueDate: today.addingTimeInterval(8 * 3600))
    stretches.listId = nil
    var paper = TaskItem(title: "Timed test: security", goalId: goals[1].id, notes: "Forty minutes, then go through every wrong answer.",
                         subtasks: [Subtask(title: "Read every question", isDone: true), Subtask(title: "Answer section B")],
                         estimateMinutes: 60, dueDate: today.addingTimeInterval(17 * 3600), energy: EnergyTag.allCases.first, tags: ["exam"])
    paper.listId = security.id
    paper.progress = 0.5
    let prep = TaskRules.markWaiting(TaskItem(title: "Pitch practice with Theo", goalId: goals[0].id, estimateMinutes: 30, dueDate: today.addingTimeInterval(16 * 3600)),
                                     on: "Theo", until: nil)
    var questions = TaskItem(title: "List the networking questions for the study group", estimateMinutes: 45, dueDate: cal.date(byAdding: .day, value: 2, to: today))
    questions.listId = networking.id
    var reading = TaskItem(title: "Read the access rules chapter", estimateMinutes: 40, dueDate: cal.date(byAdding: .day, value: 1, to: today))
    reading.listId = security.id
    reading.dependsOn = [paper.id]
    let mock = ExternalEvent(id: "mock-pitch", calendarId: "dobear", calendarTitle: "DoBear", title: "Practice pitch with Theo",
                             start: cal.date(byAdding: .day, value: 1, to: today)!.addingTimeInterval(16 * 3600),
                             end: cal.date(byAdding: .day, value: 1, to: today)!.addingTimeInterval(17 * 3600), isAllDay: false, isPrivate: false,
                             url: ExternalEvent.userEventMarker())
    env.events.append(mock)
    env.events.append(ExternalEvent(id: "trip", calendarId: "personal", calendarTitle: "Personal", title: "Theo visiting",
                                    start: cal.date(byAdding: .day, value: 3, to: today)!, end: cal.date(byAdding: .day, value: 4, to: today)!,
                                    isAllDay: true, isPrivate: false))
    env.calendars = [
      CalendarInfo(id: "dobear", title: "DoBear", sourceTitle: "iCloud", colorHex: "#7A7F8C", isWritable: true),
      CalendarInfo(id: "work", title: "Work", sourceTitle: "iCloud", colorHex: "#3B82F6", isWritable: true),
      CalendarInfo(id: "personal", title: "Personal", sourceTitle: "iCloud", colorHex: "#22A06B", isWritable: true),
    ]
    let notes = [
      Note(text: "Pitch practice with Theo\nTheo plays the investor this time.\n\nWhere I got stuck\n- Say the revenue number first.\n- Ask for the money, then stop talking.",
           eventId: mock.id, subjectTitle: mock.title, now: now.addingTimeInterval(-600)),
      Note(text: "Points I dropped\n- Mixed up roles and groups\n- [ ] Redo question 4", taskId: paper.id, subjectTitle: paper.title, now: now.addingTimeInterval(-86_400)),
      Note(text: "Leg day\n120 kg for five. Rest three full minutes.", now: now.addingTimeInterval(-2 * 86_400)),
    ]
    // Finished work on three days, for the Completed view.
    let finished = [("Send the pilot invoice", 0, 0), ("Stretch for ten minutes", 2, 0), ("Draft the landing page", 0, 1),
                    ("Book the exam slot", 1, 1), ("Call the accountant", 0, 4)].map { title, goal, daysAgo in
      TaskItem(title: title, goalId: goals[goal].id, estimateMinutes: 30, completedAt: now.addingTimeInterval(-Double(daysAgo) * 86_400 - 60))
    }
    store.mutate(undoable: false) { d in
      d.tasks += finished
      d.taskLists = [exam, security, networking] + (d.taskLists ?? []).map { var l = $0; l.order += 1; return l }
      d.tasks += [stretches, paper, prep, questions, reading]
      d.notes = notes + (d.notes ?? [])
    }
  }

  static func render(_ env: AppEnvironment, _ render: (String, AnyView, CGSize) throws -> Void) throws {
    seed(env)
    let store = env.store
    let d = UserDefaults.standard
    let ws = Workspace.shared
    let saved = (d.string(forKey: TasksPrefs.list), d.bool(forKey: TasksPrefs.upcomingEvents), d.bool(forKey: SidebarPrefs.hidden))
    defer {
      d.set(saved.0, forKey: TasksPrefs.list); d.set(saved.1, forKey: TasksPrefs.upcomingEvents); d.set(saved.2, forKey: SidebarPrefs.hidden)
      ws.inspectedTask = nil; ws.selectedNote = nil
      env.screen = .week
    }
    ws.taskQuery = "is:open"
    d.set("none", forKey: TasksPrefs.group)
    d.set("", forKey: TasksPrefs.collapsed)
    let paper = store.tasks.first { $0.title == "Timed test: security" }!
    for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
      let tag = "\(Int(size.width))x\(Int(size.height))"
      for hidden in [false, true] {
        d.set(hidden, forKey: SidebarPrefs.hidden)
        let side = hidden ? "-nosidebar" : ""
        env.screen = .tasks
        ws.inspectedTask = nil
        d.set(TaskRailKey.today, forKey: TasksPrefs.list)
        try render("tasks3/tasks-today\(side)-\(tag)", AnyView(RootView()), size)
        ws.inspectedTask = paper.id
        try render("tasks3/tasks-inspector\(side)-\(tag)", AnyView(RootView()), size)
        ws.inspectedTask = nil
        d.set(TaskRailKey.completed, forKey: TasksPrefs.list)
        try render("tasks3/tasks-completed\(side)-\(tag)", AnyView(RootView()), size)
        d.set(TaskRailKey.upcoming, forKey: TasksPrefs.list)
        d.set(true, forKey: TasksPrefs.upcomingEvents)
        try render("tasks3/tasks-upcoming-events\(side)-\(tag)", AnyView(RootView()), size)
        d.set(false, forKey: TasksPrefs.upcomingEvents)
        d.set(paper.listId!.uuidString, forKey: TasksPrefs.list)
        if !hidden { try render("tasks3/tasks-list-security-\(tag)", AnyView(RootView()), size) }
        env.screen = .notes
        ws.selectedNote = store.notes.first { $0.text.hasPrefix("Pitch practice") }?.id
        try render("tasks3/notes\(side)-\(tag)", AnyView(RootView()), size)
      }
      d.set(false, forKey: SidebarPrefs.hidden)
      env.screen = .week
      try render("tasks3/new-event-\(tag)", AnyView(ZStack {
        RootView()
        Theme.scrim.opacity(0.5)
        NewEventSheet(seed: NewEventSeed(day: AppClock.now)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
          .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
      }), size)
      // Narrow: the window is too narrow for the rail (below ~860 pt of content), so it folds into a menu button.
      env.screen = .tasks
      ws.inspectedTask = nil
      d.set(TaskRailKey.today, forKey: TasksPrefs.list)
      d.set(true, forKey: SidebarPrefs.hidden)
      try render("tasks3/tasks-narrow-\(tag)", AnyView(RootView()), CGSize(width: 840, height: size.height))
      // At 1100 with the sidebar shown, opening the inspector also folds the rail so the list keeps its width.
      d.set(false, forKey: SidebarPrefs.hidden)
      ws.inspectedTask = paper.id
      try render("tasks3/tasks-narrow-inspector-\(tag)", AnyView(RootView()), CGSize(width: size.width == 1100 ? 1100 : 1240, height: size.height))
      ws.inspectedTask = nil
    }
    // Empty Notes state.
    let all = store.notes
    store.mutate(undoable: false) { $0.notes = [] }
    env.screen = .notes
    ws.selectedNote = nil
    try render("tasks3/notes-empty-1100x720", AnyView(RootView()), CGSize(width: 1100, height: 720))
    store.mutate(undoable: false) { $0.notes = all }
  }
}
