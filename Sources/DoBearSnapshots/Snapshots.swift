import AppKit
import SwiftUI
import DoBearCore
import DoBearAI
import DoBearPlanner

@main @MainActor
struct Snapshots {
  static func main() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let fm = FileManager.default
    if CommandLine.arguments.contains("--branding") {
      try Branding.render()
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--iconset"), i + 1 < CommandLine.arguments.count {
      // Writes an .iconset (16–1024) of the alert bear app icon; scripts/make-icon.sh runs iconutil on it.
      let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      for base in [16, 32, 48, 128, 256, 512] {
        for scale in [1, 2] {
          if base == 48 && scale == 2 { continue }
          let px = base * scale
          // macOS icon grid: the tile is ~80% of the canvas with a soft shadow margin.
          let tile = CGFloat(px) * 0.8
          let view = BearMark(mood: .alert, size: tile, tile: true).shadow(color: .black.opacity(0.3), radius: CGFloat(px) * 0.02, y: CGFloat(px) * 0.01)
            .frame(width: CGFloat(px), height: CGFloat(px))
          let r = ImageRenderer(content: view); r.scale = 1
          guard let cg = r.cgImage, let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { continue }
          try data.write(to: dir.appendingPathComponent("icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"))
        }
      }
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--bear-sheet"), i + 1 < CommandLine.arguments.count {
      // Every mood at 11–64 pt in light and dark, plus the white variant and the tile, for size checks.
      BearSheet.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--bear-art"), i + 1 < CommandLine.arguments.count {
      // Every mood as the untiled Coach bear and the tiled mascot: transparent PNGs, vector PDFs and a README.
      try BearArt.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--share-cards"), i + 1 < CommandLine.arguments.count {
      // The shareable posters and their panel, from invented people.
      try ShareCardsDemo.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--recap-probe"), i + 1 < CommandLine.arguments.count {
      R8ReviewDemo.probe(path: CommandLine.arguments[i + 1])
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--load-test"), i + 1 < CommandLine.arguments.count {
      LoadTest.run(path: CommandLine.arguments[i + 1])
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--write-demo"), i + 1 < CommandLine.arguments.count {
      // Writes the demo dataset to a store file so the real app can be explored with mock data.
      let store = DataStore(fileURL: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
      store.eraseAll()
      let env = AppEnvironment(store: store)
      env.calendarService = nil
      env.remindersService = nil
      liveDemo = true
      seed(env)
      AppClock.override = nil
      store.saveNow()
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--ship-checks"), i + 1 < CommandLine.arguments.count {
      try ShipChecks.run(output: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
      return
    }
    if CommandLine.arguments.contains("--seed-interactive-demo") {
      let demo = DemoWorkspace.open()
      guard demo.safeMode == nil, demo.settings.onboardingCompleted, !demo.settings.syncReminders else {
        throw CocoaError(.fileReadCorruptFile)
      }
      print("Demo goals \(demo.goals.count), milestones \(demo.milestones.count), tasks \(demo.tasks.count), blocks \(demo.blocks.count)")
      return
    }
    let scratch = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: scratch) }
    let store = DataStore(fileURL: scratch.appendingPathComponent("demo.json"))
    let env = AppEnvironment(store: store)
    env.calendarService = nil
    env.remindersService = nil
    seed(env)
    let planningOutput = CommandLine.arguments.firstIndex(of: "--planning").flatMap { i in
      CommandLine.arguments.indices.contains(i + 1) ? URL(fileURLWithPath: CommandLine.arguments[i + 1]) : nil
    }
    let output = planningOutput ?? URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(
      CommandLine.arguments.contains("--design-after") ? "snapshots/design-after" : "snapshots")
    try fm.createDirectory(at: output, withIntermediateDirectories: true)

    var scheme = "dark"
    func render<V: View>(_ name: String, _ view: V, size: CGSize = CGSize(width: 1360, height: 850)) throws {
      // Names that already carry a -dark/-light suffix (onboarding) pick their own scheme.
      let explicit = name.hasSuffix("-dark") ? "dark" : name.hasSuffix("-light") ? "light" : nil
      let scheme = explicit ?? scheme
      let name = explicit == nil ? name + "-" + scheme : name
      let content = view.doBearAppearance().environment(\.colorScheme, scheme == "dark" ? .dark : .light).environmentObject(env).environmentObject(store)
        .frame(width: size.width, height: size.height).background(Theme.canvas)
        .transaction { $0.disablesAnimations = true }
      // Perf (round 6): time the first layout+display and the final layout+draw, excluding the fixed
      // 0.12 s settle wait. Printed as "name  first=…ms draw=…ms".
      let t0 = CFAbsoluteTimeGetCurrent()
      let host = NSHostingView(rootView: content)
      let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
      window.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
      window.contentView = host
      host.frame = CGRect(origin: .zero, size: size)
      window.displayIfNeeded()
      func checkInitialFocus(_ phase: String) throws {
        guard CommandLine.arguments.contains("--editor-focus") else { return }
        guard let anchor = window.initialFirstResponder, window.firstResponder === anchor,
              !(anchor is NSText), !(anchor is NSControl) else {
          throw NSError(domain: "EditorFocus", code: 1, userInfo: [NSLocalizedDescriptionKey:
            "\(name) \(phase) initial=\(String(describing: window.initialFirstResponder)) current=\(String(describing: window.firstResponder))"])
        }
        print("\(name) \(phase) neutral")
      }
      try checkInitialFocus("first display")
      let first = CFAbsoluteTimeGetCurrent() - t0
      RunLoop.main.run(until: Date().addingTimeInterval(0.12))
      let t1 = CFAbsoluteTimeGetCurrent()
      host.layoutSubtreeIfNeeded()
      try checkInitialFocus("settled")
      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
      rep.size = size
      host.cacheDisplay(in: host.bounds, to: rep)
      let draw = CFAbsoluteTimeGetCurrent() - t1
      if CommandLine.arguments.contains("--timing") {
        print(String(format: "%@  first=%.1fms draw=%.1fms", name, first * 1000, draw * 1000))
      }
      guard let bytes = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
      try bytes.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
      print(name)
    }
    if CommandLine.arguments.contains("--bear") {
      try BearDemo.render(env, setMode: {
        scheme = $0
        app.appearance = NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua)
      }) { name, view, size in try render(name, view, size: size) }
      return
    }
    if CommandLine.arguments.contains("--des4") {
      try Design4Demo.render(env, setMode: {
        scheme = $0
        app.appearance = NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua)
      }) { name, view, size in try render(name, view, size: size) }
      return
    }
    if CommandLine.arguments.contains("--cc") {
      try ColoursChartsDemo.render(env, output: output, setMode: {
        scheme = $0
        app.appearance = NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua)
      }) { name, view, size in try render(name, view, size: size) }
      return
    }
    if CommandLine.arguments.contains("--fix3") {
      store.propose(nil)
      store.mutate(undoable: false) { $0.settings.ai.enabled = true }
      env.screen = .coach
      env.coachChat.items = [.user(UUID(), "i’ve got a free evening, can i pull some of thursday forward"), .coach(UUID(), "Which task would you like to finish first?"),
        .user(UUID(), "i have too much work for the next 2-3 days"),
        .coach(UUID(), "Today, Friday and Saturday each have over 10 hours booked. I'd move three long study blocks to Tuesday or later, which frees about 5 hours today. Today also has nine overdue Workout blocks from 9:00 AM to 1:30 PM, which I'd take off the calendar; want me to propose both changes?")]
      var note = Note(text: "Card payments\nAsk Theo to run a test payment.", taskId: store.tasks.first?.id, blockId: store.blocks.first?.id, eventId: "m2", now: AppClock.now)
      if let goal = store.goals.first { note.links = [.goal(goal.id), .event("m2")] + store.tasks.prefix(1).map { .task($0.id) } }
      for mode in ["light", "dark"] {
        scheme = mode
        try render("chat", CoachView(), size: CGSize(width: 900, height: 1900))
        try render("links", NoteEditorPane(note: note), size: CGSize(width: 760, height: 680))
        try render("letter", ManifestoView(), size: CGSize(width: 1100, height: 1200))
      }
      return
    }
    // Meeting follow-ups. `--planning <dir> --follow-ups` renders only these.
    if CommandLine.arguments.contains("--follow-ups") {
      try FollowUpsDemo.render(env, setMode: {
        scheme = $0
        app.appearance = NSAppearance(named: $0 == "dark" ? .darkAqua : .aqua)
      }) { name, view, size in try render(name, view, size: size) }
      return
    }
    if planningOutput != nil {
      for mode in ["light", "dark"] {
        scheme = mode
        try render("planning-sheet", PlanningQuestions(preferences: store.settings.planner), size: CGSize(width: 400, height: 240))
        try render("planning-settings", WorkSettings(planningOnly: true).padding(20), size: CGSize(width: 540, height: 280))
      }
      return
    }
    // Brand audit: every surface outside the main window, light and dark (`--brand <dir>` writes there).
    if let i = CommandLine.arguments.firstIndex(of: "--brand"), CommandLine.arguments.indices.contains(i + 1) {
      let brand = URL(fileURLWithPath: CommandLine.arguments[i + 1])
      try fm.createDirectory(at: brand, withIntermediateDirectories: true)
      func card<V: View>(_ v: V) -> some View {
        v.padding(20).background(Theme.surface, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
          .padding(20)
      }
      let task = store.tasks.first!, block = store.blocks.first!
      for mode in ["light", "dark"] {
        scheme = mode
        func shot<V: View>(_ name: String, _ v: V, _ size: CGSize) throws {
          try render(name, v, size: size)
          let file = output.appendingPathComponent(name + "-" + mode + ".png"), dest = brand.appendingPathComponent(name + "-" + mode + ".png")
          try? fm.removeItem(at: dest)
          try fm.moveItem(at: file, to: dest)
        }
        try shot("brand-about", card(AboutDoBear(version: "1.0 beta", build: "1")), CGSize(width: 380, height: 270))
        try shot("brand-shield", ShieldView(engine: env.engine, name: "Reddit", unlock: true, back: {}, allow: {}), CGSize(width: 740, height: 440))
        try shot("brand-menu-bar", MenuBarView(engine: env.engine).fixedSize().panel().frame(width: 360).padding(20), CGSize(width: 400, height: 360))
        try shot("brand-block-ended", card(BlockEndPrompt(taskID: task.id, blockID: block.id, close: {}).frame(width: 320)), CGSize(width: 420, height: 230))
        try shot("brand-block-reminder", BlockReminder(block: block, start: {}, dismiss: {}).padding(24), CGSize(width: 520, height: 140))
        try shot("brand-planning-sheet", PlanningQuestions(preferences: store.settings.planner), CGSize(width: 420, height: 270))
        try shot("brand-coach-setup", CoachSetupCard().frame(width: 560).padding(20), CGSize(width: 600, height: 260))
        try shot("brand-focus-start", card(FocusStartSheet().frame(width: 474)), CGSize(width: 560, height: 620))
        if let session = store.sessions.last, let score = session.score {
          try shot("brand-focus-result", SessionResult(session: session, score: score, feedback: { _ in }, close: {}), CGSize(width: 520, height: 520))
        }
      }
      return
    }
    // Decisions 1 renders: every new prompt, list and setting, light and dark (`--decisions <dir>`).
    if let i = CommandLine.arguments.firstIndex(of: "--decisions"), CommandLine.arguments.indices.contains(i + 1) {
      let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
      try fm.createDirectory(at: dir, withIntermediateDirectories: true)
      func card<V: View>(_ v: V, width: CGFloat) -> some View {
        v.frame(width: width, alignment: .leading).padding(16)
          .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line))
          .padding(20)
      }
      let cal = env.calendar, now = AppClock.now
      let day = cal.startOfDay(for: now)
      func at(_ d: Int, _ h: Int, _ m: Int = 0) -> Date { cal.date(byAdding: .minute, value: d * 1440 + h * 60 + m, to: day)! }
      let goal = store.goals.first { $0.kind == .outcome }!
      // Fixture tasks for the decision rows (titles only matter for the renders).
      var essay = TaskItem(title: "Write the investor update", goalId: goal.id, estimateMinutes: 150)
      essay.dueDate = at(4, 17)
      var invoice = TaskItem(title: "File the expenses form", estimateMinutes: 20)
      invoice.dueDate = at(-2, 17)
      let readA = TaskItem(title: "Read the security chapter", goalId: goal.id, estimateMinutes: 45)
      let readB = TaskItem(title: "Watch the recorded lesson", goalId: goal.id, estimateMinutes: 60)
      let tidy = TaskItem(title: "Clear the support inbox", estimateMinutes: 60)
      let goalBlock = Block(title: goal.title, goalId: goal.id, start: now.addingTimeInterval(-300), end: now.addingTimeInterval(3300))
      let tidyBlock = Block(title: tidy.title, taskId: tidy.id, start: at(1, 10), end: at(1, 11))
      store.mutate(undoable: false) { d in
        d.tasks += [essay, invoice, readA, readB, tidy]
        for i in d.tasks.indices { d.tasks[i].topThingDay = nil }  // Q3: let the suggester pick (goal + most urgent)
        d.blocks.append(goalBlock); d.blocks.append(tidyBlock)
      }
      if let s = TopThingLogic.suggest(env) { TopThingLogic.set(s.taskId, env: env, auto: true) }  // auto-picked, as each morning
      let missedA = Block(title: "Revise security", taskId: readA.id, goalId: goal.id, start: at(0, 9), end: at(0, 10, 30))
      let missedB = Block(title: "Gym: push day", start: at(0, 12), end: at(0, 12, 45))
      let missed = [MissedWork.Item(block: missedA, suggested: DateInterval(start: at(1, 14), duration: 5400), tomorrow: DateInterval(start: at(1, 9), duration: 5400)),
                    MissedWork.Item(block: missedB, suggested: DateInterval(start: at(1, 17), duration: 2700), tomorrow: nil)]
      let notPlaced = [NotPlaced.Item(task: essay, minutes: 150), NotPlaced.Item(task: readB, minutes: 60)]
      let room = [NotPlaced.RoomOption(block: tidyBlock, action: .shorten, changeSet: ChangeSet(source: .user, title: "Make room", ops: []), label: "Shorten Clear the support inbox to 30 min"),
                  NotPlaced.RoomOption(block: tidyBlock, action: .nextWeek, changeSet: ChangeSet(source: .user, title: "Make room", ops: []), label: "Move Clear the support inbox to next week")]
      let notPlacedPreview: [UUID: (slots: [DateInterval], room: [NotPlaced.RoomOption])] = [
        essay.id: ([DateInterval(start: at(1, 18), duration: 9000)], room), readB.id: ([], room)]
      let swapPlan = ChangeSet(source: .rule, title: "Plan this week", ops: [
        ChangeOp(kind: .add, before: nil, after: Block(title: readA.title, taskId: readA.id, goalId: goal.id, start: at(1, 9), end: at(1, 9, 45)), reason: "Either/or")])
      let empty = ChangeSet(source: .rule, title: "", ops: [])
      let recovery = (shortfall: GoalRecovery.Shortfall(minutes: 360, by: at(4, 0), text: "6 h short before Friday"),
                      options: [GoalRecovery.Proposal(option: .addHours, changeSet: empty, summary: "Adds 6 h this week"),
                                GoalRecovery.Proposal(option: .trim, changeSet: empty, summary: "Saves 2 h 30 min"),
                                GoalRecovery.Proposal(option: .moveDate, changeSet: empty, summary: "Exam day: 9 Jan → 16 Jan"),
                                GoalRecovery.Proposal(option: .borrow, changeSet: empty, summary: "Get the first 50 paying customers: On track → Behind")])
      // Setup (Q1 first-week fill, Q15 measure): the goals step and week one of a fixture journey.
      let setupStore = DataStore(fileURL: scratch.appendingPathComponent("setup.json"))
      let setupEnv = AppEnvironment(store: setupStore)
      setupEnv.calendarService = nil
      setupEnv.remindersService = nil
      setupEnv.sync.notesService = nil
      let flow = OnboardingFlow(fixture: true)
      flow.attach(setupEnv)
      flow.journey.goals = [DraftGoal(title: "Finish a 12-week strength programme", kind: .keepUp), DraftGoal(title: "Pass the cloud architect exam", kind: .outcome),
                            DraftGoal(title: "Get the first 50 paying customers", kind: .project)]
      flow.journey.goals[0].weekSessions = 3
      flow.journey.goals[0].sessionLength = 40
      flow.journey.goals = flow.journey.goals.map { var g = $0; g.weeklyHours = 3; return g }
      flow.journey.step = .goals
      for mode in ["light", "dark"] {
        scheme = mode
        func shot<V: View>(_ name: String, _ v: V, _ size: CGSize) throws {
          try render(name, v, size: size)
          let file = output.appendingPathComponent(name + "-" + mode + ".png"), dest = dir.appendingPathComponent(name + "-" + mode + ".png")
          try? fm.removeItem(at: dest)
          try fm.moveItem(at: file, to: dest)
        }
        flow.journey.step = .goals
        try ShipChecks.render("q15-setup-measure-" + mode, OnboardingPage(flow: flow, compact: false).padding(32).environment(\.onboardingStatic, true),
                                env: setupEnv, scheme: mode, size: CGSize(width: 920, height: 900), output: dir)
        flow.journey.step = .launch
        // Fixture flows don't plan; build week one the way planFirstWeek does (no linked calendar, Ease in).
        var weekInput = setupEnv.input(flow.firstWeek)
        weekInput.events = []
        weekInput.now = max(weekInput.now, flow.firstWeek.start)
        let asked = flow.journey.focusGoals.map { g in
          FirstWeekPlanner.GoalBudget(goalId: g.id, title: g.title, minutes: g.weekMinutes, tasks: [], sessions: g.weekCount, days: g.sessionDays, timing: g.timing)
        }
        let free = FirstWeekPlanner.freeMinutes(input: weekInput, budgets: asked)
        flow.weekSums = (asked.reduce(0) { $0 + $1.minutes }, free, FirstWeekPlanner.recommendedFill(asked, freeMinutes: free))
        for fill in FirstWeekPlanner.Fill.allCases {
          flow.journey.firstWeekFill = fill
          flow.journey.plan = FirstWeekPlanner.planHours(input: weekInput, budgets: FirstWeekPlanner.budgets(asked, fill: fill, freeMinutes: free))
          try ShipChecks.render("q1-setup-first-week-" + fill.rawValue + "-" + mode, OnboardingPage(flow: flow, compact: false).padding(32).environment(\.onboardingStatic, true),
                                  env: setupEnv, scheme: mode, size: CGSize(width: 920, height: 760), output: dir)
        }
        try shot("q2-goal-block-prompt", GoalBlockTaskPrompt(blockID: goalBlock.id), CGSize(width: 480, height: 240))
        try shot("q45-reminder", BlockReminder(block: goalBlock, start: {}, dismiss: {}), CGSize(width: 460, height: 250))
        try shot("q3-top-thing-two-picks", TopThingCard().frame(width: 420).padding(20), CGSize(width: 460, height: 230))
        try shot("q5-not-placed", card(NotPlacedList(items: notPlaced, preview: notPlacedPreview), width: 440), CGSize(width: 512, height: 230))
        let many = (0..<12).map { i in NotPlaced.Item(task: TaskItem(title: ["Finish the lab report", "Email the landlord", "Book the dentist"][i % 3] + " \(i + 1)"), minutes: 30 + i * 5) }
        try shot("q5-not-placed-many", card(NotPlacedList(items: many, preview: [:]), width: 440), CGSize(width: 512, height: 480))
        try shot("q7-missed-review", MissedReviewSheet(preview: missed), CGSize(width: 640, height: 500))
        try shot("q9-split-question", card(NotPlacedList(items: [notPlaced[0]], splitQuestions: [essay.id], preview: notPlacedPreview), width: 440), CGSize(width: 512, height: 150))
        try shot("q14-either-or-swap", card(ChoiceSwapRow(proposal: swapPlan, alternative: ChoiceAlternative(chosen: readA.id, others: [readB.id])), width: 400), CGSize(width: 472, height: 100))
        try shot("q19-goal-at-risk", card(GoalRecoveryOptions(goal: goal, preview: recovery), width: 400), CGSize(width: 472, height: 290))
        try shot("settings-planning", WorkSettings(planningOnly: true).padding(20), CGSize(width: 560, height: 540))
        var topic = Milestone(goalId: goal.id, title: "Security")
        topic.confidence = 4
        topic.lastReviewedAt = at(-16, 10)
        try shot("q20-confidence", ConfidencePrompt(topic: topic, rating: 4, close: {}), CGSize(width: 460, height: 210))
        try shot("q16-pace", card(VStack(alignment: .leading) {
          Text(goal.title).font(Theme.Font.heading)
          GoalPaceChip(t: env.trajectory(goal))
        }, width: 380), CGSize(width: 460, height: 200))
        try shot("q32-reminders", card(OutsideWorkSwitch(), width: 390), CGSize(width: 470, height: 140))
        store.updateSettings { $0.planner.weekdayHours = [5: WorkHours(startMinute: 8 * 60, endMinute: 25 * 60 % 1440)] }
        try shot("q39-hours", card(WeekdayEditor(expanded: true), width: 470), CGSize(width: 550, height: 370))
        store.updateSettings { $0.planner.weekdayHours = nil }
        var interrupted = FocusSession(title: "Review the mock exam", start: at(-1, 9), plannedMinutes: 60)
        interrupted.end = at(-1, 9, 34)
        store.mutate(undoable: false) { $0.interruptedSessions = [interrupted] }
        try shot("q50-interrupted", InterruptedReview(), CGSize(width: 480, height: 230))
        env.focusBlock = tidyBlock
        store.updateSettings { $0.focus.presets = [] }
        try shot("q45-focus", FocusStartSheet(), CGSize(width: 490, height: 570))
        store.updateSettings {
          $0.ai.enabled = true
          $0.ai.providerChosen = true
          $0.ai.coachRules = "No calls after 17:00"
          $0.planner.meals = Defaults.meals
          $0.focus.presets = [BlockPreset(name: "Work", apps: ["Messages", "Games"]), BlockPreset(name: "Games", apps: ["Games"])]
        }
        let updates = NudgeRules.evaluate(NudgeContext(data: store.data, events: [], now: now, calendar: cal))
        try shot("q30-updates", UpdatesList(nudges: Array(updates.prefix(3))), CGSize(width: 430, height: 460))
        try shot("q25-draft", CoachView().padding(20), CGSize(width: 950, height: 720))
        try shot("q28-rules", card(CoachRulesEditor(expanded: true), width: 390), CGSize(width: 470, height: 190))
        store.updateSettings {
          $0.planner.savedRules = [
            PlanRule(text: "Only study for college after 18:00", goalId: store.goals.first?.id, from: 1080),
            PlanRule(text: "No gym on Fridays", goalId: store.goals.last?.id, offDays: [6]),
            PlanRule(text: "Never put two hard things back to back"),
          ]
        }
        try shot("rules-settings", SavedRules().padding(20), CGSize(width: 560, height: 260))
        store.updateSettings { $0.planner.savedRules = nil }
        try shot("q35-weekly", WeeklyReviewView(phase: .reflect), CGSize(width: 940, height: 810))
        env.calendars = [CalendarInfo(id: "local", title: "Study", sourceTitle: "Personal", colorHex: "#628877", isWritable: true)]
        try shot("q38-calendars", CalendarSettings(embedded: true).padding(20), CGSize(width: 610, height: 400))
        try shot("q42-rest", RestChoices(day: day), CGSize(width: 520, height: 330))
        env.period = .week
        try shot("q43-meals", CalendarView(), CGSize(width: 1260, height: 950))
        try shot("q43-meals-setting", card(MealEditor(), width: 500), CGSize(width: 580, height: 260))
        try shot("q49-breaks", card(FormRow("Break list") {
          BlockListPicker(label: "Break list", selection: .constant(store.settings.focus.presets.last?.id), presets: store.settings.focus.presets, offLabel: "Same as session")
        }, width: 390), CGSize(width: 470, height: 160))
        var estimate = EditOp(kind: .estimate, subject: tidy.title, before: "60 min", after: "40 min", reason: "Allow time for a first pass")
        estimate.taskId = tidy.id
        estimate.minutes = 40
        let parts = (0...1).map { i in
          let b = Block(title: essay.title, taskId: essay.id, start: at(1, 9 + i * 2), end: at(1, 10 + i * 2, 15))
          var op = ChangeOp(kind: .add, before: nil, after: b, reason: "Linked split · 1 h 15 min")
          op.linkedSplit = essay.id
          op.resizeAllowed = true
          return op
        }
        var proposal = ChangeSet(source: .ai, title: "Plan for this week", ops: parts)
        proposal.edits = [estimate]
        try shot("q26-split", EditProposalReview(proposal: proposal, docked: false, showSheet: true), CGSize(width: 560, height: 520))
        store.updateSettings { CoachAction.weekly.set(true, in: &$0.ai) }
        try shot("q24-always", card(StandingPermissions(), width: 540), CGSize(width: 620, height: 430))
        try shot("q29-morning-q34-wording", card(CoachAutomationSettings(), width: 470), CGSize(width: 550, height: 220))
        var leave = ExternalEvent(id: "leave", calendarId: "local", calendarTitle: "Work", title: "Day off",
          start: at(1, 0), end: at(2, 0), isAllDay: true, isPrivate: false)
        leave.busyAllDay = true
        try shot("q37-leave", AllDayQuestion(event: leave), CGSize(width: 460, height: 240))
        let draft = TaskItem(title: "Check the investor update", estimateMinutes: 60)
        let ended = Block(title: draft.title, taskId: draft.id, start: now.addingTimeInterval(-3600), end: now)
        var finished = FocusSession(title: draft.title, blockId: ended.id, taskId: draft.id, start: ended.start, plannedMinutes: 60)
        finished.end = ended.start.addingTimeInterval(2400)
        let breakdown = Analytics.focusScore(spans: [
          ActivitySpan(start: ended.start, end: ended.start.addingTimeInterval(1800), bundleId: nil, appName: nil, category: .onPlan),
          ActivitySpan(start: ended.start.addingTimeInterval(1800), end: ended.start.addingTimeInterval(2100), bundleId: nil, appName: nil, category: .idle),
          ActivitySpan(start: ended.start.addingTimeInterval(2100), end: ended.start.addingTimeInterval(2400), bundleId: nil, appName: nil, category: .offPlan)])
        store.mutate(undoable: false) { d in
          d.tasks.append(draft)
          d.blocks.append(ended)
          d.sessions.append(finished)
        }
        let prompt = BlockEndPrompt(taskID: draft.id, blockID: ended.id, close: {})
        try shot("q47-ended", prompt, CGSize(width: 640, height: 240))
        let start = store.settings.focus.taskStart, next = Block(title: "Next", start: now.addingTimeInterval(60), end: now.addingTimeInterval(1800))
        store.mutate(undoable: false) { $0.settings.focus.taskStart = .focus; $0.blocks.append(next) }
        try shot("q47-ended-next", prompt, CGSize(width: 640, height: 240))
        store.mutate(undoable: false) { $0.settings.focus.taskStart = start; $0.blocks.removeAll { $0.id == next.id } }
        let gap = DateInterval(start: now.addingTimeInterval(7200), duration: 3600)
        try shot("q47-not-started", NotStartedCard(item: .init(block: ended, suggested: gap, tomorrow: DateInterval(start: now.addingTimeInterval(86_400), duration: 3600)),
                                                   others: store.blocks.prefix(3).map { $0 }, refresh: {}, close: {}, listed: true), CGSize(width: 640, height: 340))
        try shot("q47-placement", CalendarView().overlay(alignment: .topTrailing) {
          prompt.shadow(color: .black.opacity(0.2), radius: 14).padding(12)
        }, CGSize(width: 1340, height: 840))
        try shot("q48-result", SessionResult(session: finished, score: breakdown, feedback: { _ in }, close: {},
          next: AnyView(SessionNextStepRow(session: finished, close: {}))), CGSize(width: 520, height: 460))
      }
      return
    }
    if CommandLine.arguments.contains("--visual-tabs") || CommandLine.arguments.contains("--three-tabs") {
      DemoWorkspace.history(env.store, now: AppClock.now)
      env.period = .today
      for mode in ["light","dark"] {
        scheme = mode
        for size in [CGSize(width: 1360, height: 850), CGSize(width: 1100, height: 720)] {
          let tabs: [AppEnvironment.Screen] = CommandLine.arguments.contains("--visual-tabs")
            ? [.insights, .week, .habits, .goals, .tasks, .notes, .journal, .coach] : [.week, .habits, .insights]
          for tab in tabs {
            env.screen = tab
            try render("\(tab)-\(Int(size.width))", RootView(), size: size)
            if tab == .week, CommandLine.arguments.contains("--visual-tabs") { env.period = .week; try render("calendar-\(Int(size.width))", RootView(), size: size); env.period = .today }
          }
        }
      }
      return
    }
    if CommandLine.arguments.contains("--profile") {
      let picture = CommandLine.arguments.firstIndex(of: "--profile").map { CommandLine.arguments.index(after: $0) }
        .flatMap { CommandLine.arguments.indices.contains($0) ? CommandLine.arguments[$0] : nil }
      for (name, on) in [("empty", false), ("photo", true)] {
        store.updateSettings { $0.profilePhoto = on ? picture.flatMap { ProfilePhoto.make(from: URL(fileURLWithPath: $0)) } : nil }
        for mode in ["light", "dark"] {
          scheme = mode
          try render("profile-" + name + "-" + mode, SettingsView(), size: CGSize(width: 860, height: 640))
        }
      }
      return
    }
    if CommandLine.arguments.contains("--coach-settings") {
      store.mutate(undoable: false) { data in
        data.settings.ai.smartModel = true
        data.aiLog = [
          AIRequestLogEntry(skill: "coachChat", provider: .lmStudio,
            sharedSummary: ["Calendar: busy time only", "Tasks: " + Array(repeating: "A long task name for layout testing", count: 8).joined(separator: " · ")],
            characterCount: 100, outcome: "Failed: Coach returned an invalid proposal. Retrying.")
        ]
      }
      try render("coach-settings-narrow-light", SettingsView(pane: "Coach"), size: CGSize(width: 800, height: 1450))
      return
    }
    #if DEBUG
    if CommandLine.arguments.contains("--manual-day") {
      store.updateSettings { $0.planner.workDays = [] }
      for i in [0,2,3,4] {
        try render("manual-day-\(i)-light", TodayView(fixtureStep: i), size: CGSize(width: 540, height: 590))
      }
      return
    }
    #endif
    if CommandLine.arguments.contains("--calendar-edges") {
      env.screen = .week
      env.period = .week
      store.updateSettings { $0.planner.showWholeDay = false; $0.planner.hours = WorkHours(startMinute: 540, endMinute: 1140) }
      for mode in ["dark", "light"] {
        scheme = mode
        try render("calendar-edges", RootView(), size: CGSize(width: 1360, height: 1280))
      }
      return
    }
    if CommandLine.arguments.contains("--phase-a") {
      let folder = "phase-a/after"
      try fm.createDirectory(at: output.appendingPathComponent(folder), withIntermediateDirectories: true)
      for mode in ["light", "dark"] {
        scheme = mode
        env.screen = .week
        env.period = .today
        try render(folder + "/calendar-today", RootView())
        env.period = .week
        try render(folder + "/calendar-week", RootView())
        try render(folder + "/inspector", TodayInspector(), size: CGSize(width: 320, height: 850))
        try render(folder + "/focus-widget", FocusWidget(engine: env.engine, mini: false, toggle: {}))
        if let session = store.sessions.last, let score = session.score {
          try render(folder + "/focus-active", ExpandedFocusWidget(
            title: session.title, goal: store.goal(session.goalId), seconds: Int(score.onPlanSeconds), quality: score.score,
            clock: "12:30", ofMinutes: 50, blockerOn: true, sound: "Lo-fi"
          ) {
            HStack {
              Text("Focus 2/4").font(Theme.Font.number(12))
              Spacer()
              ForEach(["pause.fill", "arrow.counterclockwise", "checkmark", "arrow.down.right.and.arrow.up.left", "xmark"], id: \.self) { symbol in
                Image(systemName: symbol).font(Theme.Font.micro).frame(width: 28, height: 28)
                  .background(Theme.surface2, in: Circle())
              }
            }
          }, size: CGSize(width: 440, height: 260))
          try render(folder + "/focus-result", SessionResult(session: session, score: score, feedback: { _ in }, close: {}))
        }
        try render(folder + "/coach", CoachSuggestionList(suggestions: CoachSuggestionList.current(env)).padding(20), size: CGSize(width: 760, height: 650))
        env.screen = .insights
        try render(folder + "/insights", RootView(), size: CGSize(width: 1100, height: 720))
      }
      return
    }
    if CommandLine.arguments.contains("--shell") {
      try fm.createDirectory(at: output.appendingPathComponent("shell"), withIntermediateDirectories: true)
      for mode in ["light", "dark"] where mode == "light" || CommandLine.arguments.contains("--shell-dark") {
        scheme = mode
        try ShellAudit.render(env) { name, view, size in try render(name, view, size: size) }
      }
      return
    }
    // Manifesto page, edit state, AI-off fallback and Goals card in light and dark. `--manifesto` renders only these.
    if CommandLine.arguments.contains("--manifesto") {
      try fm.createDirectory(at: output.appendingPathComponent("manifesto"), withIntermediateDirectories: true)
      try ManifestoDemo.render(env, scheme: { scheme = $0 }) { name, view, size in try render(name, view, size: size) }
      return
    }
    if CommandLine.arguments.contains("--insights-journal") {
      scheme = "light"
      env.screen = .insights; try render("insights", RootView())
      env.screen = .journal; try render("journal", RootView())
      if let r = store.reflections.first { try render("journal-entry", JournalEditor(entry: r)) }
      return
    }
    // Short calendar tiles (calendar worker). `--short-tiles` renders only these.
    if CommandLine.arguments.contains("--short-tiles") {
      for mode in ["light", "dark"] {
        scheme = mode
        try ShortTilesDemo.render(env) { name, view, size in try render(name, view, size: size) }
      }
      return
    }
    // Launch reveal "Wake up": key frames of the short and long variants over the real shell (light), plus Reduce Motion.
    if CommandLine.arguments.contains("--reveal") {
      try fm.createDirectory(at: output.appendingPathComponent("reveal"), withIntermediateDirectories: true)
      UserDefaults.standard.set(false, forKey: SidebarPrefs.hidden)
      env.screen = .week
      env.period = .today
      scheme = "light"
      let short: [(String, Double)] = [
        ("01-asleep", 0.0), ("02-impact", 0.385), ("03-blink-bounce", 0.47), ("04-glance", 0.62), ("05-flight", 0.93),
        ("06-today", 1.6),
      ]
      let long: [(String, Double)] = [
        ("01-fall", 0.45), ("02-impact", 0.84), ("03-bounces", 1.30), ("04-half-blink", 1.50), ("05-closed", 1.76),
        ("06-glance-left", 2.24), ("07-glance-right", 2.50), ("08-hop", 2.76), ("09-flight", 3.06), ("10-today", 3.8),
      ]
      for (prefix, timeline, frames) in [("short", LaunchRevealTimeline.short, short), ("long", .long, long)] {
        for (name, t) in frames {
          LaunchRevealState.shared.pose(at: t, timeline)
          try render("reveal/\(prefix)-\(name)", RevealFrameDemo(t: t, timeline: timeline))
        }
      }
      LaunchRevealState.shared.pose(at: 1.6)
      try render("reveal/reduced-motion-light", RevealFrameDemo(t: 0.12, reduced: true))
      return
    }
    // Goals tab (option A): overview and the first subject’s page. `--goals` renders only these.
    if CommandLine.arguments.contains("--goals") {
      try fm.createDirectory(at: output.appendingPathComponent("goals"), withIntermediateDirectories: true)
      GoalsDemo.seed(env)
      for mode in ["light", "dark"] {
        scheme = mode
        try GoalsDemo.render(env) { name, view, size in try render(name, view, size: size) }
      }
      return
    }
    // QoL: archived habit and goal chips, and the delete toast with Undo. `--qol` renders only these.
    if CommandLine.arguments.contains("--qol") {
      try fm.createDirectory(at: output.appendingPathComponent("qol"), withIntermediateDirectories: true)
      GoalsDemo.seed(env)
      store.upsertHabit(Habit(title: "Reply to every customer", colorIndex: 2))
      var old = Habit(title: "Stretch after work", colorIndex: 4); old.archived = true
      store.upsertHabit(old)
      if var g = store.goals.last { g.archived = true; store.upsert(g, in: \.goals) }
      if let t = store.tasks.first { store.trash(t.id, in: \.tasks, what: "Task") }
      for mode in ["light", "dark"] {
        scheme = mode
        try render("qol/habits", HabitsView(), size: CGSize(width: 1100, height: 700))
        try render("qol/goals", GoalsView(), size: CGSize(width: 1280, height: 900))
        try render("qol/delete-toast", DeleteUndoToast().padding(30), size: CGSize(width: 420, height: 110))
      }
      return
    }
    // Today worker: Top Thing card and picker, new task sheet, tidy titles. `--today` renders only these.
    if CommandLine.arguments.contains("--blocking-preview") {
      env.focusBlock = Block(title: "Writing", start: AppClock.now, end: AppClock.now.addingTimeInterval(1800))
      store.updateSettings { $0.focus.defaultBlocking = .soft; $0.focus.presets = [] }
      try render("blocking-empty-light", FocusStartSheet(), size: CGSize(width: 500, height: 520))
      store.updateSettings {
        $0.focus.presets = [BlockPreset(name: "Sample", apps: ["example.app"], appNames: ["example.app": "Example app"])]
      }
      try render("blocking-selected-light", FocusStartSheet(), size: CGSize(width: 500, height: 520))
      return
    }
    if CommandLine.arguments.contains("--verify-interactive-demo") {
      DemoWorkspace.seed(store, now: Date())
      AppClock.override = nil
      store.propose(nil)
      env.events = []
      env.selectedSeasonID = store.currentSeason?.id
      env.selectedDate = Date()
      env.period = .today
      env.screen = .week
      try render("interactive-demo-light", RootView())
      var copy = store.data
      let goal = copy.goals[0].id
      for i in 0..<2 {
        copy.tasks[i].completedAt = Date()
        MilestoneRules.cascade(&copy, now: Date())
      }
      guard !copy.goals[0].isCompleted,
            MilestoneRules.progress(copy.milestones.filter { $0.goalId == goal }) == 0.25,
            env.inbox.count == 14 else { throw CocoaError(.fileReadCorruptFile) }
      print("Two checks: 25 percent, goal open. Inbox: 14.")
      return
    }
    if CommandLine.arguments.contains("--editor-focus") {
      scheme = "light"
      let size = CGSize(width: 600, height: 680)
      try render("create-task", NewTaskSheet(seed: NewTaskSeed()), size: size)
      if let task = store.tasks.first {
        try render("edit-task", ItemDetailSheet(target: .task(task.id)), size: size)
      }
      try render("create-event", NewEventSheet(seed: NewEventSeed()), size: size)
      let event = ExternalEvent(id: "test", calendarId: "demo", calendarTitle: "Demo", title: "Sample event",
                                start: AppClock.now, end: AppClock.now.addingTimeInterval(3600), isAllDay: false, isPrivate: false)
      try render("edit-event", NewEventSheet(seed: .edit(event)), size: size)
      return
    }
    if CommandLine.arguments.contains("--today") {
      try fm.createDirectory(at: output.appendingPathComponent("today"), withIntermediateDirectories: true)
      UserDefaults.standard.set(false, forKey: SidebarPrefs.hidden)
      for mode in ["light", "dark"] {
        scheme = mode
        try render("today/top-thing", VStack(spacing: 14) { TopThingCard(); TopThingPicker {} ; Spacer() }.frame(width: 300).padding(30), size: CGSize(width: 380, height: 640))
        try render("today/new-task", NewTaskSheet(seed: NewTaskSeed()), size: CGSize(width: 480, height: 520))
        try render("today/tidy-titles", TidyTitlesSheet(changes: TaskTitleTidy.changes([
          TaskItem(title: "Do the daily thirty cold emails right after a fixed anchor, such as the first coffee", estimateMinutes: 45),
          TaskItem(title: "Pick 3 fixed gym days and times, and block them on the calendar for 6 weeks", estimateMinutes: 45),
        ]), close: {}, apply: { _ in }), size: CGSize(width: 560, height: 360))
        try render("settings-data", SettingsView(pane: "Data"))
        env.period = .today
        env.screen = .week
        try render("calendar-today", RootView())
        try render("today/today-1100x720", RootView(), size: CGSize(width: 1100, height: 720))
        try render("today/today-1440x900", RootView(), size: CGSize(width: 1440, height: 900))
        try render("today/today-1280x800", RootView(), size: CGSize(width: 1280, height: 800))
        try render("today/today-narrow", TodayView(embedded: true), size: CGSize(width: 640, height: 1400))
      }
      // Busy day: more blocks and inbox tasks than fit, so the "N more" footers show (scratch store, rendered last).
      scheme = "light"
      // Anytime today: due today, no block (rows at the bottom of Schedule, or "N anytime" when tight).
      for title in ["Ring the accountant", "Buy lifting straps", "Reply to Theo"] {
        store.upsert(TaskItem(title: title, estimateMinutes: 15, dueDate: env.calendar.startOfDay(for: AppClock.now)), in: \.tasks)
      }
      for (w, h) in [(1100, 720), (1280, 800), (1440, 900)] {
        try render("today/today-anytime-\(w)x\(h)", RootView(), size: CGSize(width: w, height: h))
      }
      let goal = store.goals.first?.id
      let base = env.calendar.date(bySettingHour: 8, minute: 0, second: 0, of: AppClock.now)!
      for k in 0..<9 {
        let start = base.addingTimeInterval(Double(k) * 5400)
        store.upsert(Block(title: "Busy block \(k + 1)", goalId: goal, start: start, end: start.addingTimeInterval(2700)), in: \.blocks)
      }
      for k in 0..<8 { store.upsert(TaskItem(title: "Inbox task \(k + 1)"), in: \.tasks) }
      try render("today/today-busy-1100x720", RootView(), size: CGSize(width: 1100, height: 720))
      try render("today/today-busy-1440x900", RootView(), size: CGSize(width: 1440, height: 900))
      return
    }
    // Tasks/Notes redesign. `--tasks3` renders only these (snapshots/tasks3/).
    if CommandLine.arguments.contains("--tasks3") {
      try fm.createDirectory(at: output.appendingPathComponent("tasks3"), withIntermediateDirectories: true)
      for mode in ["dark", "light"] {
        scheme = mode
        try Tasks3Demo.render(env) { name, view, size in try render(name, view, size: size) }
      }
      return
    }
    // Protected windows. `--protected` renders only these.
    if CommandLine.arguments.contains("--protected") {
      scheme = "light"
      try ProtectedDemo.render(env) { name, view, size in try render(name, view, size: size) }
      return
    }
    // Rest day (round 10). `--rest-day` renders only these.
    if CommandLine.arguments.contains("--rest-day") {
      for mode in ["light", "dark"] {
        scheme = mode
        try R10RestDayDemo.render(env) { name, view, size in try render(name, view, size: size) }
      }
      return
    }
    // Coach page, AI on and off. `--coach` renders only these.
    if CommandLine.arguments.contains("--coach") {
      try fm.createDirectory(at: output.appendingPathComponent("coach"), withIntermediateDirectories: true)
      for mode in ["light", "dark"] {
        scheme = mode
        try CoachDemo.render(env) { name, view, size in try render("coach/" + name, view, size: size) }
      }
      return
    }
    // Shorter forms. `--forms` renders only these.
    if CommandLine.arguments.contains("--forms") {
      try fm.createDirectory(at: output.appendingPathComponent("forms"), withIntermediateDirectories: true)
      try FormsDemo.render(env, modes: ["light", "dark"], setMode: { scheme = $0 }) { name, view, size in
        try render(name, view, size: size)
      }
      return
    }
    // Integration flows (stuck, block end, pickers, nudges, reviews, settings). `--ux-flows` renders only these.
    if CommandLine.arguments.contains("--ux-flows") {
      try fm.createDirectory(at: output.appendingPathComponent("ux-flows"), withIntermediateDirectories: true)
      try UXFlowsDemo.render(env, modes: ["light", "dark"], setMode: { scheme = $0 }) { name, view, size in
        try render(name, view, size: size)
      }
      return
    }
    // Goal kinds. `--goal-kinds` renders only these.
    if CommandLine.arguments.contains("--goal-kinds") {
      try fm.createDirectory(at: output.appendingPathComponent("goal-kinds"), withIntermediateDirectories: true)
      scheme = CommandLine.arguments.contains("--goal-kinds-light") ? "light" : "dark"
      try GoalKindsDemo.render(env) { name, view, size in try render(name, view, size: size) }
      return
    }
    // Goal detail (goals worker). `--goal-detail` renders only these.
    if CommandLine.arguments.contains("--goal-detail") {
      try GoalDetailDemo.render(env) { name, view, size in try render(name, view, size: size) }
      return
    }
    // "Not doing this season": setup, New season and the weekly review, empty and filled. Add `-forms.showAllFields YES` to open the box.
    if CommandLine.arguments.contains("--not-doing") {
      let goals = OnboardingSnapshots.journeys().first { $0.0 == "03-questions" }!
      for mode in ["dark", "light"] {
        scheme = mode
        app.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        store.mutate(undoable: false) { d in for i in d.seasons.indices { d.seasons[i].notDoing = [] } }
        try render("not-doing-weekly-empty", WeeklyReviewView(phase: .reflect), size: CGSize(width: 940, height: 900))
        store.mutate(undoable: false) { d in for i in d.seasons.indices { d.seasons[i].notDoing = ["New side projects", "Work after 8 pm, except launch week when the whole team is on call"] } }
        try render("not-doing-weekly", WeeklyReviewView(phase: .reflect), size: CGSize(width: 940, height: 900))
        try render("not-doing-season", SeasonEditor(), size: CGSize(width: 700, height: 700))
        var journey = goals.1
        journey.notDoing = "New side projects\nWork after 8 pm"
        try render("not-doing-setup", OnboardingSnapshots.view(journey, busy: nil), size: CGSize(width: 1360, height: 1500))
        try render("not-doing-setup-closed", OnboardingSnapshots.view(goals.1, busy: nil), size: CGSize(width: 1360, height: 1500))
      }
      return
    }
    // Weekly hours after setup and the review's workload answers. Prints what each one proposes on the demo plan.
    if CommandLine.arguments.contains("--week-rhythm") {
      let cal = env.calendar
      let week = cal.dateInterval(of: .weekOfYear, for: cal.dateInterval(of: .weekOfYear, for: AppClock.now)!.end)!
      let seasons = store.data.seasons
      func say(_ name: String, _ set: ChangeSet?) {
        print("== \(name): \(set?.title ?? "nothing")")
        for op in set?.ops ?? [] { if let b = op.after ?? op.before { print("  \(op.kind) \(TimeFormat.weekday(b.start)) \(TimeFormat.range(b.start, b.end)) \(b.title) (\(op.reason))") } }
      }
      for g in store.goals { print("goal \(g.title): \(g.weeklyMinutes) min, \(g.goalKind.rawValue)") }
      let full = env.planner.week(week, seasons: seasons)
      say("plan", full)
      say("plan, lighter than 10h", env.planner.week(week, seasons: seasons, lighterThan: 600))
      say("evening", env.planner.eveningOff(week))
      env.applyChangeSet(full)
      say("plan again", env.planner.week(week, seasons: seasons))
      store.propose(nil)
      say("lighten after 10h", env.planner.lighten(week, after: 600))
      for mode in ["dark", "light"] {
        scheme = mode
        app.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        for (name, answer) in [("much", Workload.overextended), ("energy", .depleted), ("wrong", .misaligned)] {
          try render("week-rhythm-\(name)", WeeklyReviewView(phase: .reflect, workload: answer), size: CGSize(width: 860, height: 1300))
        }
        var goal = Goal(seasonId: env.displayedSeason?.id, title: "Swim three times a week")
        goal.weekRhythm = WeekRhythm(sessions: 3, minutes: 45, days: [2, 4, 6])
        goal.weeklyHours = 2.25
        env.store.upsert(goal, in: \.goals)
        try render("week-rhythm-goal", VStack(spacing: 0) { WeekRhythmRows(goal: .constant(goal)) }.padding(24).background(Theme.surface), size: CGSize(width: 580, height: 240))
      }
      return
    }
    // Onboarding screens (owned by the onboarding worker): dark and light. `--onboarding` renders only these.
    // Keep website details on the main demo store. Individual audit suites replace its goals.
    if CommandLine.arguments.contains("--website-details") {
      let size = CGSize(width: 1440, height: 900)
      for mode in ["dark", "light"] {
        scheme = mode
        try render("manifesto-letter", ManifestoView(container: size), size: size)
        app.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        try ColoursChartsDemo.renderCharts(env) { name, view, size in try render(name, view, size: size) }
      }
      try render("daily-review", DailyReviewView())
      try render("weekly-review", WeeklyReviewView())
      try render("season-recap", RecapStory(page: 0))
      env.screen = .goals
      env.selectedGoal = store.goals.first?.id
      try render("goal-detail", RootView(), size: CGSize(width: 1440, height: 1700))
      return
    }
    try OnboardingSnapshots.renderAll(env) { name, view in
      for scheme in [ColorScheme.dark, .light] {
        app.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        let size = name.hasSuffix("promise-small") ? CGSize(width: 1100, height: 720) : CGSize(width: 1360, height: 850)
        try render(name + (scheme == .dark ? "-dark" : "-light"), view.environment(\.colorScheme, scheme).preferredColorScheme(scheme), size: size)
      }
      }
    if CommandLine.arguments.contains("--onboarding") { return }
    if CommandLine.arguments.contains("--design-after") {
      try DesignAuditDemo.render(env, setMode: {
        scheme = $0
        app.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
      }) { name, view, size in try render(name, view, size: size) }
      return
    }
    for mode in (CommandLine.arguments.contains("--light-only") ? ["light"] : ["dark", "light"]) {
      scheme = mode
      env.screen = .week
      for period in CalendarPeriod.allCases {
        env.period = period
        try render("calendar-" + period.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"), RootView())
      }
      for screen in AppEnvironment.Screen.allCases where screen != .week {
        env.screen = screen
        try render(screen.rawValue, RootView())
      }
      for pane in SettingsView().panes {
        try render("settings-" + pane.lowercased().replacingOccurrences(of: " & ", with: "-").replacingOccurrences(of: " ", with: "-"), SettingsView(pane: pane))
      }
      try render("focus-start", FocusStartSheet().frame(width: 474).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).shadow(color: .black.opacity(0.08), radius: 24, y: 8))
      try render("focus-start-pomodoro", FocusStartSheet(initialPomodoro: true).frame(width: 474).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous)).shadow(color: .black.opacity(0.08), radius: 24, y: 8))
      // The main screens only: the round-by-round sets below take many minutes.
      if CommandLine.arguments.contains("--screens") { continue }
      try render("insights-areas", VStack { InsightsAreasSection(); Spacer(minLength: 0) }.padding(32).frame(maxWidth: 1120))
      try render("insights-energy", VStack { InsightsEnergySection(); Spacer(minLength: 0) }.padding(32).frame(maxWidth: 1120))
      try render("focus-widget", FocusWidget(engine: env.engine, mini: false, toggle: {}))
      try render("focus-shield", ShieldView(engine: env.engine, name: "Reddit", unlock: false, back: {}, allow: {}).frame(width: 740, height: 440).background(Theme.surface, in: RoundedRectangle(cornerRadius: 16)).overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.line)))
      let session = store.sessions.last!
      try render("focus-result", SessionResult(session: session, score: session.score!, feedback: { _ in }, close: {}))
      try render("capture", QuickCaptureView().fixedSize().padding().background(Theme.surface, in: RoundedRectangle(cornerRadius: 16)))
      try render("daily-review", DailyReviewView())
      try render("weekly-review", WeeklyReviewView())
      try render("manifesto", ManifestoView())
      try render("season-recap", RecapStory())
      try render("menu-bar", MenuBarView(engine: env.engine).fixedSize().panel().frame(width: 360))
      try render("goal-editor", GoalEditor(goal: store.goals[0]))
      // Round 7a.
      try render("manifesto-edit", ManifestoView(editing: true))
      try render("goal-detail", GoalDetailView(goalId: store.goals[0].id))
      try render("top-thing", VStack { TopThingCard().frame(width: 380); Spacer() }.padding(40))
      try render("season-editor", SeasonEditor())
      try Round5Demo.render(env) { name, view in try render(name, view) }
      try R7bDemo.render(env) { name, view in try render(name, view) }
      try R7dDemo.render(env) { name, view in try render(name, view) }
      try Round7cDemo.render(env) { name, view in try render(name, view) }
      try R8ReviewDemo.render(env) { name, view in try render(name, view) }
      try R9Demo.render(env) { name, view, size in try render(name, view, size: size) }
      // Truncation audit: key screens at the minimum window (1100×720) and at 1440×900.
      for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
        let tag = "\(Int(size.width))x\(Int(size.height))"
        env.screen = .week
        for period in [CalendarPeriod.day, .today, .week] {
          env.period = period
          try render("size-calendar-\(period.rawValue.lowercased().replacingOccurrences(of: " ", with: "-"))-\(tag)", RootView(), size: size)
        }
        for screen in [AppEnvironment.Screen.tasks, .goals, .coach, .insights] {
          env.screen = screen
          try render("size-\(screen.rawValue)-\(tag)", RootView(), size: size)
        }
      }
      env.period = .week
      env.screen = .week
    }
  }

  /// When true, the demo week is anchored so "Wednesday 10:30" in the data is right now.
  static var liveDemo = false

  static func seed(_ env: AppEnvironment) {
    var cal = Calendar(identifier: .gregorian); cal.firstWeekday = 2
    let week = liveDemo ? Date().addingTimeInterval(-(2 * 86400 + 10.5 * 3600))
      : cal.dateInterval(of: .weekOfYear, for: Date())!.start
    let now = week.addingTimeInterval(2 * 86400 + 10.5 * 3600)   // Wednesday 10:30
    AppClock.override = now
    DS.motionEnabled = false
    func at(_ day: Int, _ hour: Double) -> Date { week.addingTimeInterval(Double(day) * 86400 + hour * 3600) }
    let start = week.addingTimeInterval(-49 * 86400)
    let season = Season(title: "Season 2", start: start, end: week.addingTimeInterval(35 * 86400),
                        manifesto: Manifesto(title: DemoWorkspace.letterTitle, body: DemoWorkspace.letter, signedName: DemoWorkspace.firstName, signedAt: start)
                          .with(lead: DemoWorkspace.letterLead))
    // A business goal with dated milestones, an exam with topics, a training goal and a discipline goal.
    var startup = Goal(seasonId: season.id, title: "Get the first 50 paying customers", colorIndex: 0, now: start)
    startup.kind = .project; startup.weeklyHours = 8; startup.symbol = "chart.line.uptrend.xyaxis"
    startup.why = "Fifty shops paying every month covers the rent, and then I can do this full time."
    var exam = Goal(seasonId: season.id, title: "Pass the cloud architect exam", colorIndex: 1, now: start)
    exam.kind = .outcome; exam.targetText = "75%"; exam.prediction = "73%"; exam.weeklyHours = 5
    exam.why = "I want to run our servers myself and sleep fine when the traffic jumps."
    var gym = Goal(seasonId: season.id, title: "Finish a 12-week strength programme", colorIndex: 2, targetValue: 48, unit: "sessions", progressValue: 30, now: start)
    gym.progressMeasure = .count; gym.weeklyHours = 4
    gym.why = "I think more clearly on the days I lift."
    var sleep = Goal(seasonId: season.id, title: "Asleep by 22:30", colorIndex: 3, targetValue: 60, unit: "nights", progressValue: 39, now: start)
    sleep.progressMeasure = .count; sleep.weeklyHours = 2; sleep.symbol = "moon"
    sleep.why = "Early starts only work when the night before goes right."
    let goals = [startup, exam, gym, sleep]
    env.selectedDate = now
    // (day, start hour, hours, title, goal)
    let plan: [(Int, Double, Double, String, Int)] = [
      (0, 9, 1.5, "Networking practice questions", 1), (0, 17.5, 1, "Gym: upper body", 2),
      (1, 9, 2, "Cold call 20 barbershops", 0), (1, 13.5, 1.5, "Mock exam 2", 1), (1, 21, 0.75, "Plan tomorrow, phone away", 3),
      (2, 15, 1.5, "Rebuild the pricing page", 0), (2, 21, 0.75, "Read, phone in the kitchen", 3),
      (3, 20.5, 0.75, "Evening walk, no phone", 3),
      (4, 9, 1.5, "Mock exam 3", 1), (4, 16, 1, "Set up card payments", 0),
      (2, 6, 1, "Gym: legs", 2), (2, 9.5, 1.5, "Fix the double-booking bug", 0),  // running now, so its end asks what’s next
    ]
    var made: [Block] = []
    env.store.mutate { data in
      data.settings.onboardingCompleted = true
      data.settings.userName = DemoWorkspace.firstName
      data.settings.ai.enabled = true
      data.seasons = [season]; data.goals = goals
      for (d, h, len, title, g) in plan {
        let start = at(d, h), done = start.addingTimeInterval(len * 3600) < now
        var task = TaskItem(title: title, goalId: goals[g].id, estimateMinutes: Int(len * 60), dueDate: start, topThingDay: nil)
        if done { task.completedAt = start.addingTimeInterval(len * 3600) }
        data.tasks.append(task)
        let b = Block(title: title, taskId: task.id, goalId: goals[g].id, start: start, end: start.addingTimeInterval(len * 3600), completedAt: task.completedAt)
        data.blocks.append(b); made.append(b)
      }
      var top = TaskItem(title: "Send Nadia the monthly numbers", goalId: goals[0].id, estimateMinutes: 30, topThingDay: now)
      top.dueDate = now
      data.tasks.append(top)
      data.tasks += [("Reply to the payment provider", 30), ("Renew the web domain", 10), ("Pick a headline for the landing page", 45)].map { TaskItem(title: $0.0, estimateMinutes: $0.1) }
      var overdue = TaskItem(title: "File the company return", estimateMinutes: 60); overdue.dueDate = week.addingTimeInterval(-86400)
      data.tasks.append(overdue)
      for day in 0..<5 {
        let title = ["Cold email batch", "Security notes", "Plan the training week", "Evening reading", "Customer call notes"][day]
        var session = FocusSession(title: title, goalId: goals[day % 4].id, start: at(day % 2, 6.5 + Double(day) * 1.5), plannedMinutes: 50)
        // The third one stopped early and the second was paused, so interruptions show.
        session.end = session.start.addingTimeInterval(day == 2 ? 1900 : 3000)
        session.pausedSeconds = day == 1 ? 240 : 0
        session.score = FocusScore(score: 78 + day * 3, onPlanSeconds: day == 2 ? 1500 : 2600, offPlanSeconds: 180, idleSeconds: 130, unknownSeconds: 90, onPlanApps: ["Preview", "Notes"], offPlanApps: ["Messages"])
        data.sessions.append(session)
      }
      data.reflections = [Reflection(kind: .daily, date: at(1, 21), text: "Seven points better than the last mock. Tomorrow starts with the ones I dropped."), Reflection(kind: .weekly, date: week.addingTimeInterval(-86400), text: "Four new customers, four gym sessions and one honest talk with Theo about price.")]
    }
    Round5bDemo.seed(env, goals: goals, week: week, now: now)
    let meetings: [(Int, Double, Double, String, String)] = [
      (0, 11.5, 1, "Monday numbers", "Work"), (1, 12, 1, "Investor call with Nadia", "Work"), (2, 12, 0.75, "Co-founder sync", "Work"),
      (3, 13, 3, "Barbershop visits", "Work"), (1, 16, 0.75, "Cloud study group", "Study")]
    for (i, m) in meetings.enumerated() {
      env.events.append(ExternalEvent(id: "m\(i)", calendarId: m.4 == "Study" ? "study" : "work", calendarTitle: m.4, title: m.3, start: at(m.0, m.1), end: at(m.0, m.1 + m.2), isAllDay: false, isPrivate: false))
    }
    env.events.append(ExternalEvent(id: "p0", calendarId: "personal", calendarTitle: "Personal", title: "Busy", start: at(0, 14.5), end: at(0, 15.5), isAllDay: false, isPrivate: true))
    var leave = ExternalEvent(id: "leave", calendarId: "work", calendarTitle: "Work", title: "Founders’ day in Manchester", start: at(5, 0), end: at(6, 0), isAllDay: true, isPrivate: false)
    leave.busyAllDay = true
    env.events.append(leave)
    // Pending coach plan: dashed proposed blocks + one move.
    let security = Block(title: "Revise security", goalId: goals[1].id, start: at(3, 9), end: at(3, 11.5))
    let numbers = Block(title: "Send Nadia the monthly numbers", goalId: goals[0].id, start: at(2, 13.75), end: at(2, 14.75))
    let training = Block(title: "Gym: full body", goalId: goals[2].id, start: at(4, 6), end: at(4, 7))
    var moved = made[9]; moved.start = at(4, 14.5); moved.end = at(4, 15.5)
    env.store.propose(ChangeSet(source: .ai, title: "Plan for this week", ops: [
      ChangeOp(kind: .add, before: nil, after: numbers, reason: "Your Top Thing has no time yet"),
      ChangeOp(kind: .add, before: nil, after: security, reason: "Your lowest-rated topic, and the morning is free"),
      ChangeOp(kind: .add, before: nil, after: training, reason: "Your third session this week"),
      ChangeOp(kind: .move, before: made[9], after: moved, reason: "Friday morning is for the mock exam"),
    ]))
    env.focusBlock = made[5]
    Round5Demo.seed(env, goals: goals, blocks: made, week: week, now: now)
  }
}
