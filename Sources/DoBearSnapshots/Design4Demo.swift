import AppKit
import DoBearAI
import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI

/// `--planning <dir> --des4`: the design-4 areas (Coach, Today with nothing unscheduled, note editor, task
/// inspector, manifesto, focus) in light and dark, from a scratch store. The same file renders before and after.
@MainActor
enum Design4Demo {
  typealias Render = (String, AnyView, CGSize) throws -> Void
  static let window = CGSize(width: 1360, height: 850)

  static let noteText = """
    # Card payments checklist
    ## Before Friday
    Run a **test payment** with Theo and time *every* step. The [webhook guide](https://example.com/webhooks) has the error codes.

    - [x] Set the monthly price
    - [ ] Test a refund
    - [ ] Write the receipt email

    ### Questions
    - Do we offer yearly billing?
    - What happens when a card fails?

    ---

    1. Switch on live payments
    2. Tell the trial shops
    """

  static let shortLetter = "I’m going to ask for the sale this season.\n\nOut loud, and with a straight face."

  static func longLetter(_ base: String) -> String {
    ([base] + [
      "Last year I would have waited until I felt ready. Now I read the page twice, open the editor and find out. Sometimes I find out that I had it completely backwards. That still counts as finding out.",
      "I like being the youngest person in the meeting. I ask the obvious question, write down the answer and use it the same afternoon. Nobody minds a beginner who comes back with the work done.",
      "I’m learning to rest properly. A long walk with nothing in my ears is a fine use of an hour. So is a Sunday lunch that runs into the evening.",
      "I’d like to be the friend who still turns up. I’ll ask how the interview went. I’ll help carry the sofa. I’ll be there on the birthday, even if I’m first to leave.",
      "Whoever reads this at the end, I hope the kettle is on, the phone is ringing and there’s a new name on the customer list.",
    ]).joined(separator: "\n\n")
  }

  static func render(_ env: AppEnvironment, setMode: (String) -> Void, _ render: Render) throws {
    let store = env.store
    store.propose(nil)
    store.mutate(undoable: false) { $0.settings.ai.enabled = true; $0.settings.ai.providerChosen = true }
    UserDefaults.standard.set(false, forKey: SidebarPrefs.hidden)

    // `--only coach,focus` renders just those areas.
    let args = CommandLine.arguments
    let only = args.firstIndex(of: "--only").map { args[$0 + 1].split(separator: ",").map(String.init) }
    func wants(_ area: String) -> Bool { only?.contains(area) ?? true }
    for mode in ["light", "dark"] {
      setMode(mode)
      if wants("coach") { try coach(env, render) }
      if wants("work") { try work(env, render) }
      if wants("tasks") { try tasks(env, render) }
      if wants("notes") { try notes(env, render) }
      if wants("focus") { try focus(env, render) }
      if wants("manifesto") { try manifesto(env, render) }
      if wants("settings") {
        let size = CGSize(width: 860, height: 640)
        try render("settings-search", AnyView(SettingsView(pane: "Focus & blocking", search: "remind")), size)
        try render("settings-search-none", AnyView(SettingsView(search: "zebra")), size)
        try render("settings-found", AnyView(SettingsView(pane: "General", search: "week", target: "Week starts on")), size)
      }
    }
    guard wants("today") else { return }
    // Last: these clear the unscheduled work from the scratch store.
    let now = AppClock.now
    store.mutate(undoable: false) { d in
      let booked = Set(d.blocks.compactMap(\.taskId))
      for i in d.tasks.indices where !d.tasks[i].isDone && !booked.contains(d.tasks[i].id) { d.tasks[i].completedAt = now }
    }
    env.screen = .today
    env.period = .today
    for mode in ["light", "dark"] {
      setMode(mode)
      try render("today-all-scheduled", AnyView(RootView()), window)
    }
  }

  static func coach(_ env: AppEnvironment, _ render: Render) throws {
    env.screen = .coach
    env.coachChat.clear()
    env.store.propose(nil)
    try render("coach-chat-empty", AnyView(RootView()), window)
    env.coachChat.items = [
      .user(UUID(), "Can I still get card payments live this week?"),
      .coach(UUID(), "Yes. It needs 1 h and Thursday is free from 10:00. That leaves Friday for the mock exam."),
      .user(UUID(), "Put it there."),
      .coach(UUID(), "I’ve drafted the move. Nothing changes until you keep it."),
    ]
    if let block = env.store.blocks.first(where: { $0.title == "Set up card payments" }) {
      var moved = block
      moved.start = block.start.addingTimeInterval(-30 * 3600)
      moved.end = block.end.addingTimeInterval(-30 * 3600)
      env.coachChat.items.append(.plan(UUID(), ChangeSet(source: .ai, title: "Move Set up card payments", ops: [
        ChangeOp(kind: .move, before: block, after: moved, reason: "Thursday morning is free")])))
    }
    try render("coach-chat-proposal", AnyView(RootView()), window)
    env.coachChat.clear()
    env.coachChat.items = [.user(UUID(), "What’s changed"), .catchUp(UUID())]
    try render("coach-chat-catch-up", AnyView(RootView()), window)
    env.coachChat.clear()
    env.coachChat.tab = .suggestions
    try render("coach-suggestions", AnyView(RootView()), window)
    env.coachChat.tab = .chat
    let store = env.store
    store.mutate(undoable: false) { $0.settings.ai.enabled = false }
    env.present(env.replanDayPlan())
    try render("coach-ai-off", AnyView(CoachView().background(Theme.surface)), CGSize(width: 1100, height: 700))
    store.propose(nil)
    env.notice = nil
    store.mutate(undoable: false) { $0.settings.ai.enabled = true }
  }

  /// "Break down with Coach": the reply, the card, the review (alone and with other changes) and the calendar.
  static func work(_ env: AppEnvironment, _ render: Render) throws {
    let store = env.store, title = "Understand fiscal policy"
    let parts: [(String, Int, EnergyTag?, String)] = [
      ("Taxes and spending", 60, nil, "Explain how each one moves demand, in your own words."),
      ("Deficits and national debt", 45, nil, "One page: what they are, why they differ and who lends the money."),
      ("Fiscal multipliers", 60, .draining, "Work three examples without notes."),
      ("Past paper questions", 90, nil, "Answer two 9-mark questions and mark them against the scheme."),
    ]
    let goal = store.goals.first
    if var g = goal { g.title = "Get a 9 in Economics"; store.upsert(g, in: \.goals) }
    defer { if let goal { store.upsert(goal, in: \.goals) } }
    let group = UUID()
    let tasks = parts.map { TaskItem(title: $0.0, goalId: goal?.id, notes: $0.3, estimateMinutes: $0.1, energy: $0.2, tags: ["fiscal-policy"]) }
    let end = env.calendar.date(byAdding: .day, value: 14, to: AppClock.now)!
    let booked = PartPlacement.book(tasks, input: env.input(DateInterval(start: AppClock.now, end: end)))
    var plan = ChangeSet(source: .ai, title: title, ops: [])
    plan.edits = tasks.enumerated().map { i, t in
      // The last one shows a part that found no time.
      let block = i == 3 ? nil : booked[t.id]
      var e = EditOp(kind: .create, subject: t.title, before: "New", after: [TimeFormat.duration(minutes: t.estimateMinutes), t.energy.map { $0.displayName.lowercased() },
        block.map { TimeFormat.day($0.start) + " " + TimeFormat.range($0.start, $0.end) } ?? "no time yet"].compactMap { $0 }.joined(separator: ", "), reason: t.notes)
      (e.parts, e.block, e.goalId, e.group, e.groupTitle, e.follows) = ([t], block, goal?.id, group, title, tasks[..<i].map(\.id))
      return e
    }
    env.screen = .coach
    env.coachChat.clear()
    store.propose(nil)
    env.coachChat.items = [
      .user(UUID(), "Help me understand fiscal policy and put it on my calendar"),
      .coach(UUID(), "I’d learn it in four parts: how taxes and spending work, then debt, then multipliers. The last one is past paper questions, to check it stuck.\nNo free time in the next two weeks for Past paper questions. It goes on your list without a time."),
      .plan(UUID(), plan),
    ]
    try render("work-chat", AnyView(RootView()), window)
    try render("work-chat-small", AnyView(RootView()), CGSize(width: 1100, height: 720))
    try render("work-card", AnyView(CoachChangeSetCard(plan: plan, discard: {}).padding(20)), CGSize(width: 820, height: 420))
    let sheet = CGSize(width: 560, height: 520)
    try render("work-review", AnyView(EditProposalReview(proposal: plan, docked: false, showSheet: true)), sheet)
    var mixed = plan
    mixed.title = "Combined plan"
    if let t = store.tasks.first(where: { !$0.isDone }) {
      var due = EditOp(kind: .due, subject: t.title, before: "None", after: TimeFormat.weekdayDate(end), reason: "Asked for")
      due.taskId = t.id
      due.date = end
      mixed.edits = plan.edits!.map { var e = $0; e.taskId = t.id; return e } + [due]
    }
    try render("work-review-mixed", AnyView(EditProposalReview(proposal: mixed, docked: false, showSheet: true)), sheet)
    env.coachChat.clear()
    store.propose(plan)
    env.screen = .week
    env.period = .week
    try render("work-calendar", AnyView(RootView()), window)
    store.propose(nil)
    env.screen = .coach
  }

  static func tasks(_ env: AppEnvironment, _ render: Render) throws {
    let store = env.store
    guard var task = store.tasks.first(where: { $0.title == "Set up card payments" }) else { return }
    let milestone = store.milestones.first { $0.goalId == task.goalId }
    task.milestoneId = milestone?.id
    task.notes = "Everything that has to work before the next shop signs up."
    task.dueDate = AppClock.now
    task.progress = 0.4
    if task.subtasks.isEmpty { task.subtasks = [Subtask(title: "Add the yearly plan"), Subtask(title: "Send a test receipt")] }
    store.mutate(undoable: false) { d in
      if let i = d.tasks.firstIndex(where: { $0.id == task.id }) { d.tasks[i] = task }
      if !d.noteList.contains(where: { $0.taskId == task.id }) {
        d.noteList.append(Note(text: "Theo’s notes on the test payment", taskId: task.id, now: AppClock.now))
      }
    }
    env.screen = .tasks
    Workspace.shared.inspectedTask = task.id
    try render("task-inspector", AnyView(RootView()), window)
    try render("task-inspector-tall", AnyView(TaskInspector(task: task)), CGSize(width: 320, height: 1080))
    try render("task-detail", AnyView(TaskDetailView(task: task)), CGSize(width: 520, height: 620))
    if let overdue = store.tasks.first(where: { $0.title == "File the company return" }) {
      try render("task-inspector-overdue", AnyView(TaskInspector(task: overdue)), CGSize(width: 320, height: 850))
    }
    Workspace.shared.inspectedTask = nil
  }

  static func notes(_ env: AppEnvironment, _ render: Render) throws {
    let store = env.store
    let id = UUID(uuidString: "D4000000-0000-0000-0000-000000000001")!
    if !store.notes.contains(where: { $0.id == id }) {
      var n = Note(id: id, text: noteText, now: AppClock.now)
      n.links = (store.goals.first.map { [.goal($0.id)] } ?? []) + (store.tasks.first.map { [.task($0.id)] } ?? []) + [.event("m2")]
      store.upsert(n, in: \.noteList)
    }
    env.screen = .notes
    Workspace.shared.selectedNote = id
    try render("note-editor", AnyView(RootView()), window)
    if let n = store.notes.first(where: { $0.id == id }) {
      try render("note-editor-sheet", AnyView(NoteEditorSheet(note: n)), CGSize(width: 560, height: 560))
    }
    Workspace.shared.selectedNote = nil
    try render("note-format-tools", AnyView(HStack(alignment: .top, spacing: 24) {
      FormatBar(live: LiveTextController())
      SlashMenu(commands: LiveTextController.Command.allCases, highlighted: 0) { _ in }
    }.padding(24).background(Theme.surface)), CGSize(width: 460, height: 210))
  }

  static func manifesto(_ env: AppEnvironment, _ render: Render) throws {
    guard let season = env.displayedSeason else { return }
    var short = season.manifesto, long = season.manifesto
    short.title = "Out loud"
    short.body = shortLetter
    long.body = longLetter(season.manifesto.body)
    let container = CGSize(width: 1440, height: 900)
    for (name, letter) in [("demo", season.manifesto), ("short", short), ("long", long)] {
      try render("manifesto-" + name, AnyView(sheet(ManifestoView(container: container, preview: letter), container)), container)
    }
    let tall = CGSize(width: 1000, height: 1400)
    try render("manifesto-long-full", AnyView(sheet(ManifestoView(container: tall, preview: long), tall)), tall)
    try render("manifesto-edit", AnyView(sheet(ManifestoView(editing: true, container: container), container)), container)
  }

  /// A sheet over a dimmed window, at whatever size it asks for.
  static func sheet<V: View>(_ view: V, _ size: CGSize) -> some View {
    ZStack {
      Theme.canvas
      Color.black.opacity(0.28)
      view.clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
    }
    .frame(width: size.width, height: size.height)
  }

  static func focus(_ env: AppEnvironment, _ render: Render) throws {
    let store = env.store
    let block = store.blocks.first { $0.title == "Rebuild the pricing page" } ?? store.blocks[0]
    env.focusBlock = block
    try render("focus-start", AnyView(FocusStartSheet()), CGSize(width: 440, height: 440))
    let size = CGSize(width: 380, height: 260)
    let session = FocusSession(title: block.title, blockId: block.id, taskId: block.taskId, goalId: block.goalId,
                               start: Date().addingTimeInterval(-23 * 60), plannedMinutes: 90, blocking: .off)
    env.engine.start(session)
    let widget = { (mini: Bool) in AnyView(FocusWidget(engine: env.engine, mini: mini, toggle: {}).padding(24)) }
    try render("focus-running", widget(false), size)
    try render("focus-mini", widget(true), CGSize(width: 200, height: 130))
    env.engine.pause()
    try render("focus-paused", widget(false), size)
    try render("focus-mini-paused", widget(true), CGSize(width: 200, height: 130))
    env.engine.cancel()
    try render("focus-idle", widget(false), size)
    try render("focus-mini-idle", widget(true), CGSize(width: 200, height: 130))
    // Start next: the running timer at once, with Undo.
    let floating = store.settings.focus.showFloatingWidget
    store.mutate(undoable: false) { $0.settings.focus.showFloatingWidget = false }
    env.startNext(block)
    try render("focus-started-next", widget(false), size)
    env.undoStartedNext()
    store.mutate(undoable: false) { $0.settings.focus.showFloatingWidget = floating }
    try render("focus-head-strip", AnyView(HStack(spacing: 28) {
      ForEach([0, FocusBear.tilt, -FocusBear.tilt], id: \.self) { tilt in
        VStack(spacing: 8) {
          BearMark(mood: .focused, size: 88, tile: true, tilt: tilt)
          Text(tilt == 0 ? "0 s" : tilt < 0 ? "2.6 s" : "0.9 s").font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
    }.padding(24).background(Theme.surface)), CGSize(width: 400, height: 170))
    try render("focus-bears", AnyView(HStack(alignment: .bottom, spacing: 18) {
      ForEach([28.0, 40, 44, 88], id: \.self) { s in
        VStack(spacing: 8) { FocusBear(pose: .ready, size: s); FocusBear(pose: .running, size: s); FocusBear(pose: .done, size: s) }
      }
    }.padding(20).background(Theme.surface)), CGSize(width: 320, height: 330))
    if let done = store.sessions.last, let score = done.score {
      try render("focus-done", AnyView(SessionResult(session: done, score: score, feedback: { _ in }, close: {},
        rating: nil, rate: { _ in }, next: AnyView(SessionNextStepRow(session: done, close: {}))).padding(20)), CGSize(width: 520, height: 480))
    }
    // A short session with a pause and no known apps: rated, then with the details open.
    if let task = store.task(block.taskId) {
      var short = FocusSession(title: task.title, blockId: block.id, taskId: task.id, start: AppClock.now.addingTimeInterval(-130), plannedMinutes: 40)
      short.end = AppClock.now
      short.pausedSeconds = 87
      short.note = "Very good, do the next part tomorrow"
      let score = FocusScore(score: nil, onPlanSeconds: 0, offPlanSeconds: 0, idleSeconds: 0, unknownSeconds: 43, onPlanApps: [], offPlanApps: [])
      store.mutate(undoable: false) { d in
        d.sessions.append(short)
        if let i = d.tasks.firstIndex(where: { $0.id == task.id }) { d.tasks[i].energy = .energizing }
        SessionQualityRating.rate(5, session: short, titleKey: TitleKey.make(short.title), mode: .always, to: &d.feedbackList, calendar: AppCalendar.current)
        SessionQualityRating.toggle("Home", sessionId: short.id, in: &d.feedbackList)
      }
      for details in [false, true] {
        try render(details ? "focus-done-details" : "focus-done-short", AnyView(SessionResult(session: short, score: score, feedback: { _ in }, close: {},
          rating: 5, rate: { _ in }, next: AnyView(SessionNextStepRow(session: short, close: {})), details: details, showDetails: {}).padding(20)),
          CGSize(width: 520, height: details ? 540 : 350))
      }
    }
    if let id = block.taskId {
      try render("block-ended", AnyView(BlockEndPrompt(taskID: id, blockID: store.blocks.first?.id, close: {}).padding(20)), CGSize(width: 730, height: 190))
    }
  }
}
