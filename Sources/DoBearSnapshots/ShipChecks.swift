import AppKit
import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// New-user ship checks: `DoBearSnapshots --ship-checks <output dir>`.
/// 1. A brand-new store in a temp folder: renders every main screen empty (light/dark, smallest and a large window).
/// 2. Drives the real setup flow (`OnboardingFlow`) with AI off from the first screen to "Start my season", then
///    checks what landed in the store and renders the screens a new user sees next.
/// 3. Renders the same screens with the generic demo workspace.
/// Never touches the user's store, services or permissions; exits 1 when a check fails.
@MainActor enum ShipChecks {
  static var failures: [String] = []
  static func check(_ ok: Bool, _ what: String) {
    print((ok ? "PASS " : "FAIL ") + what)
    if !ok { failures.append(what) }
  }

  static func run(output: URL) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: output, withIntermediateDirectories: true)
    DS.motionEnabled = false
    AppClock.override = nil

    // 1. Empty store.
    let emptyDir = fm.temporaryDirectory.appendingPathComponent("ship-empty-" + UUID().uuidString)
    try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: emptyDir) }
    let empty = DataStore(fileURL: emptyDir.appendingPathComponent("store.json"), buildTag: nil)
    check(empty.safeMode == nil, "fresh store opens normally")
    check(empty.data.looksEmpty, "fresh store has no content")
    check(!empty.settings.ai.enabled, "AI is off for a new user")
    check(empty.settings.userName.isEmpty, "no user name is preset")
    check(empty.settings.planner.workDays == Defaults.workDays(calendar: AppCalendar.current), "work days follow the local weekend")
    let emptyEnv = AppEnvironment(store: empty)
    emptyEnv.calendarService = nil
    emptyEnv.remindersService = nil
    emptyEnv.sync.notesService = nil
    // RootView shows setup until it is finished; the main screens with zero data are what's left after setup or
    // after Settings › Data › Delete everything.
    empty.updateSettings { $0.onboardingCompleted = true }
    if CommandLine.arguments.contains("--starter-checks") {
      let cal = AppCalendar.current
      let week = cal.dateInterval(of: .weekOfYear, for: Date())!
      let now = cal.date(byAdding: .day, value: 5, to: week.start)!
      AppClock.override = now
      defer { AppClock.override = nil }
      for (key, title) in [("exam", "Pass my statistics exam"), ("project", "Build a portfolio website"), ("habit", "Run a 10k")] {
        let flow = OnboardingFlow(fixture: true)
        flow.attach(emptyEnv)
        flow.journey.step = .goals
        flow.journey.goals = JourneyFallbacks.goals(from: title)
        flow.journey.questions = JourneyFallbacks.questions(for: flow.journey.goals)
        flow.draftPlan()
        let marks = flow.journey.milestones
        check(marks.count == 3 && marks.allSatisfy { (3...5).contains($0.tasks.count) }, "skipped answers for \(title)")
        flow.journey.goals[0].why = "It is the first step towards the work I want."
        flow.journey.goals[0].obstacles = [
          GoalObstacle(obstacle: "I don’t know where to start", plan: "I open the outline and begin with the part worth the most"),
          GoalObstacle(obstacle: "I’m stuck on one part for 30 minutes", plan: "I write down the exact question, ask someone who can help, and move to the next part")
        ]
        let page = OnboardingPage(flow: flow, compact: false, openMilestones: Set(marks.map(\.id)))
        try render("setup-\(key)", ScrollView { page.padding(32) }.environment(\.onboardingStatic, true), env: emptyEnv,
                   scheme: "light", size: CGSize(width: 704, height: 1500), output: output)
      }
      let tight = OnboardingFlow(fixture: true)
      tight.attach(emptyEnv)
      tight.journey.step = .goals
      tight.journey.weeks = 6
      tight.journey.freeHours = 60
      var gym = DraftGoal(title: "Go to the gym 23 times", colour: 1), study = DraftGoal(title: "Pass my physics exam", colour: 2, weeklyHours: 12, kind: .outcome)
      gym.measure = .count; gym.target = 23; gym.unit = "sessions"
      study.outlook = GoalOutlook(level: .tight, why: "Four weeks is short for the whole syllabus.", saferHours: 18)
      study.judged = tight.journey.judged(study)
      var pitch = DraftGoal(title: "Run a half marathon", colour: 3, weeklyHours: 4, kind: .stretch)
      pitch.weekSessions = 0
      pitch.outlook = GoalOutlook(level: .unlikely, why: "Six weeks is too soon from a standing start.", saferPlan: "Aim for a 10k, or move the race to spring.")
      pitch.judged = tight.journey.judged(pitch)
      tight.journey.goals = [gym, study, pitch]
      for scheme in ["light", "dark"] {
        try render("setup-tight-goals", ScrollView { OnboardingPage(flow: tight, compact: false).padding(32) }.environment(\.onboardingStatic, true),
                   env: emptyEnv, scheme: scheme, size: CGSize(width: 704, height: 1000), output: output)
      }
      let flow = OnboardingFlow(fixture: true)
      flow.attach(emptyEnv)
      let exam = DraftGoal(title: "Physics exam", kind: .outcome)
      flow.journey.goals = [exam]
      flow.journey.questions = JourneyFallbacks.questions(for: [exam])
      let date = cal.date(byAdding: .day, value: 28, to: flow.journey.start)!
      let f = DateFormatter()
      f.locale = Locale(identifier: "en_GB")
      f.calendar = cal
      f.dateFormat = "d MMMM yyyy"
      flow.journey.notes[flow.journey.questions[0].prompt] = f.string(from: date)
      flow.journey.choices[flow.journey.questions[1].prompt] = "Mostly revising"
      flow.draftPlan()
      check(flow.journey.milestones.first?.title.contains("past paper") == true, "progress answer independent of date")
      check(flow.journey.milestones.last?.dueWeek == 4, "rehearsal before exam")
      var edited = flow.journey.goals[0]
      edited.doneDefinition = "Score 80% on the final paper"
      edited.routine = "Study with the group for 25 minutes"
      flow.updateDraftGoal(edited)
      check(flow.journey.milestones.last?.title == edited.doneDefinition && flow.journey.milestones.first?.tasks.first?.minutes == 25,
            "custom answers replace defaults")
      flow.journey.milestones[0].title = "My own milestone"
      edited.sessionLength = 40
      flow.updateDraftGoal(edited)
      check(flow.journey.milestones[0].title == "My own milestone", "preserve edited plans")
      let tasks = ["Read notes", "Check exercises"].map { TaskItem(title: $0, completedAt: now.addingTimeInterval(-3600)) }
      let goal = Goal(title: "Pass my statistics exam")
      empty.mutate(undoable: false) { data in
        data.tasks = tasks
        data.goals = [goal]
        for i in 0..<4 {
          let start = week.start.addingTimeInterval(Double(9 + 24 * i) * 3600)
          let task = i < tasks.count ? tasks[i] : nil
          data.blocks.append(Block(title: task?.title ?? goal.title, taskId: task?.id, goalId: goal.id,
                                   start: start, end: start.addingTimeInterval(5400),
                                   completedAt: i < 3 ? start.addingTimeInterval(5400) : nil))
        }
      }
      let digest = ReviewDigest(env: emptyEnv, store: empty, period: week, weekly: true)
      check(digest.summary.verdict == "2 tasks, 1 session done, 1 missed" && digest.completion == 0.75,
            "ship check 2, 75% completion and \(digest.summary.verdict)")
      try render("weekly-review", WeeklyReviewView(), env: emptyEnv, scheme: "light",
                 size: CGSize(width: 800, height: 760), output: output)
      if !failures.isEmpty { exit(1) }
      return
    }
    if CommandLine.arguments.contains("--ui-only") {
      let page = OnboardingPage(flow: OnboardingFlow(), compact: false)
      check(page.fitLabel(21 + 50.0 / 60) == "21 h 50 min over · Fit to my week", "weekly overrun")
      let now = Date()
      let season = Season(title: "Spring", start: now, end: now.addingTimeInterval(84 * 86400))
      empty.upsert(season, in: \.seasons)
      emptyEnv.selectedSeasonID = season.id
      emptyEnv.screen = .coach
      for (i, title) in ["Learn Spanish", "Run a 10K", "Read six books", "Play piano", "Build a website", "Grow herbs", "Study design"].enumerated() {
        empty.upsert(Goal(seasonId: season.id, title: title, colorIndex: i), in: \.goals)
      }
      check(GoalMetrics.summary(empty.goals, env: emptyEnv) == "Not started", "initial Today summary")
      for scheme in ["light", "dark"] {
        for bottom in [false, true] {
          let panel = HStack(spacing: 0) {
            Sidebar(initialAnchor: bottom ? .bottom : .top)
            Hairline(vertical: true)
            CoachView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.surface)
          }
          try render("coach-\(scheme)-\(bottom ? "last" : "first")-1100x720", panel, env: emptyEnv, scheme: scheme, output: output)
        }
        try render("settings-coach-\(scheme)", SettingsView(pane: "Coach"), env: emptyEnv, scheme: scheme,
                   size: CGSize(width: 860, height: 640), output: output)
      }
      check(empty.settings.ai.needsSetup, "the default provider is not a choice")
      emptyEnv.coachSetupDismissed = true
      check(AppEnvironment(store: empty).coachSetupDismissed == false && empty.settings.ai.needsSetup, "dismissal lasts one session")
      for provider in AIProviderKind.allCases {
        emptyEnv.prepareCoach(provider)
        check(empty.settings.ai.provider == provider && !empty.settings.ai.enabled, "select \(provider.setupName) without enabling")
      }
      check(!empty.settings.ai.needsSetup, "remember an explicit provider choice")
      check(ReleaseVersion.label(info: ["CFBundleShortVersionString": "1.0", "DoBearReleaseChannel": "beta"]) == "1.0 beta", "beta label")
      if !failures.isEmpty { exit(1) }
      return
    }
    try renderScreens(prefix: "empty", env: emptyEnv, output: output)

    // 2. Setup with AI off, through the real flow.
    let setupDir = fm.temporaryDirectory.appendingPathComponent("ship-setup-" + UUID().uuidString)
    try fm.createDirectory(at: setupDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: setupDir) }
    let store = DataStore(fileURL: setupDir.appendingPathComponent("store.json"), buildTag: nil)
    let env = AppEnvironment(store: store)
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    let flow = OnboardingFlow()
    flow.attach(env)
    check(flow.journey.mode == .firstTime && flow.journey.step == .start, "setup opens on Start in first-time mode")
    check(flow.welcoming, "a new user sees the welcome page first")
    for scheme in ["light", "dark"] {
      try render("setup-00-welcome-\(scheme)", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: scheme, output: output)
    }
    // "Look around first": the app opens blank and offers to continue.
    let skipDir = fm.temporaryDirectory.appendingPathComponent("ship-skip-" + UUID().uuidString)
    try fm.createDirectory(at: skipDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: skipDir) }
    let skipEnv = AppEnvironment(store: DataStore(fileURL: skipDir.appendingPathComponent("store.json"), buildTag: nil))
    skipEnv.calendarService = nil
    skipEnv.remindersService = nil
    skipEnv.sync.notesService = nil
    let skipping = OnboardingFlow()
    skipping.attach(skipEnv)
    skipping.setUpLater()
    check(skipEnv.setupWaiting && skipEnv.store.data.looksEmpty, "skipping setup opens a blank app that offers to continue")
    for scheme in ["light", "dark"] {
      let shell = HStack(spacing: 0) {
        Sidebar()
        Hairline(vertical: true)
        CalendarView().frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.surface)
      }
      try render("setup-later-app-\(scheme)", shell, env: skipEnv, scheme: scheme, output: output)
    }
    flow.journey.welcomed = true
    try render("setup-01-start", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: "light", output: output)
    check(!flow.canContinue, "Start needs a name before continuing")
    store.updateSettings { $0.userName = DemoWorkspace.firstName }
    check(flow.canContinue, "Start continues once a name is typed")
    flow.advance()
    check(flow.journey.step == .dream, "Start → Big picture")
    // "Plan without AI" does exactly this (OnboardingSteps).
    store.updateSettings { $0.ai.enabled = false }
    flow.journey.coachChosen = true
    flow.journey.ramble = "Pass my statistics exam in March. Run a 10k. Finish the side project website."
    check(flow.continueTitle == "Continue", "AI off: the Big picture button reads Continue (not Ask me questions)")
    try render("setup-02-dream", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: "light", output: output)
    flow.advance()
    check(flow.journey.step == .questions, "Big picture → Questions")
    check(!flow.journey.goals.isEmpty, "AI off: goals are found in the typed text (\(flow.journey.goals.map(\.title)))")
    check(!flow.journey.questions.isEmpty, "AI off: local questions are offered (\(flow.journey.questions.count))")
    try render("setup-03-questions", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: "light", output: output)
    flow.advance()
    check(flow.journey.step == .week, "Questions → Your week")
    try render("setup-04-week", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: "light", output: output)
    flow.advance()
    check(flow.journey.step == .goals, "Your week → Goals")
    check(flow.journey.planned || !flow.journey.milestones.isEmpty, "AI off: a local plan is drafted")
    check(flow.journey.focusGoals.allSatisfy { !flow.journey.milestones(for: $0.id).isEmpty },
          "AI off: every goal gets at least one milestone")
    try render("setup-05-goals", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: "light", output: output)
    flow.advance()
    check(flow.journey.step == .promise, "Goals → Promise")
    check(!(flow.journey.letterBody ?? "").isEmpty && !flow.journey.identity.isEmpty, "AI off: a letter is written locally")
    let letter = (flow.journey.identity + " " + (flow.journey.letterBody ?? "")).lowercased()
    check(!["lorem", "todo", "placeholder", "optional("].contains { letter.contains($0) }, "letter has no placeholder text")
    flow.journey.drawSignature = false
    flow.journey.signature = DemoWorkspace.firstName
    try render("setup-06-promise", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: "light", output: output)
    flow.advance()
    check(flow.journey.step == .launch, "Promise → Week one")
    try render("setup-07-launch", OnboardingView(flow: flow).environment(\.onboardingStatic, true), env: env, scheme: "light", output: output)
    flow.advance()
    check(store.settings.onboardingCompleted, "Start my season finishes setup")
    check(!store.settings.ai.enabled, "AI is still off after setup")
    let season = store.data.seasons.first { !$0.isDeleted }
    check(season != nil, "a season was created")
    check(season?.manifesto.signedName == DemoWorkspace.firstName, "the season letter is signed with the typed name")
    check(store.goals.count >= 2, "goals were created (\(store.goals.map(\.title)))")
    check(!store.milestones.isEmpty, "milestones were created (\(store.milestones.count))")
    let p = store.settings.planner
    let cal = AppCalendar.current
    let blocks = store.blocks.filter { $0.kind == .task || $0.kind == .routine }
    print("INFO first week: \(blocks.count) blocks, \(store.tasks.count) tasks")
    for b in blocks {
      let day = p.anchorDay(containing: b.start, calendar: cal)
      let window = p.hours.window(on: day, calendar: cal)
      check(p.workDays.contains(cal.component(.weekday, from: day)), "block \(b.title) on a work day")
      check(b.start >= window.start && b.end <= window.end, "block \(b.title) inside work hours")
    }
    let sorted = store.blocks.filter { !$0.kind.isReservation }.sorted { $0.start < $1.start }
    check(zip(sorted, sorted.dropFirst()).allSatisfy { $0.end <= $1.start }, "first week has no double-booked blocks")
    check(!fm.fileExists(atPath: setupDir.appendingPathComponent("season-setup.json").path), "setup draft file is removed at the end")
    AppClock.override = nil
    try renderScreens(prefix: "after-setup", env: env, output: output)

    // The first week lived: the user ticks their first three blocks from the calendar, then opens the weekly review.
    let firstThree = store.blocks.filter { ($0.kind == .task || $0.kind == .routine) && $0.completedAt == nil }
      .sorted { $0.start < $1.start }.prefix(3)
    for b in firstThree { store.mutate { CompletionFlow.setBlockDone(b.id, done: true, in: &$0, now: b.end) } }
    let lastEnd = firstThree.map(\.end).max() ?? Date()
    AppClock.override = lastEnd.addingTimeInterval(3600)
    let week = AppCalendar.current.dateInterval(of: .weekOfYear, for: lastEnd)!
    let digest = ReviewDigest(env: env, store: store, period: week, weekly: true)
    let tickedHours = firstThree.filter { week.contains($0.start) }.reduce(0) { $0 + $1.duration / 3600 }
    let verdict = digest.summary.verdict
    print(String(format: "INFO weekly review: done %.2fh of %.2fh planned, ticked %.2fh, wins %d, slipped %d, verdict \"%@\"",
                 digest.doneHours, digest.plannedHours, tickedHours, digest.wins.count, digest.slipped.count, verdict))
    check(digest.doneHours <= digest.plannedHours + 0.01, "review: done never exceeds planned")
    check(digest.doneHours + 0.01 >= tickedHours, "review: every ticked hour is counted as done")
    check(digest.completion.map { $0 > 0 } ?? false, "review: completion reflects the ticked blocks")
    let taskTicks = firstThree.filter { $0.taskId != nil }.count
    check(taskTicks == 0 || digest.wins.count > 0, "review: ticked task blocks show as wins")
    if digest.doneHours > 0 && digest.wins.isEmpty {
      print("INFO review headline says \"\(verdict)\" while \(String(format: "%.1f", digest.doneHours))h are done (goal-only blocks)")
    }
    try render("after-week-weekly-review-light", WeeklyReviewView(), env: env, scheme: "light", size: CGSize(width: 760, height: 640), output: output)
    AppClock.override = nil

    // 3. Generic demo workspace.
    let demoDir = fm.temporaryDirectory.appendingPathComponent("ship-demo-" + UUID().uuidString)
    try fm.createDirectory(at: demoDir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: demoDir) }
    let demo = DataStore(fileURL: demoDir.appendingPathComponent("store.json"), buildTag: nil)
    DemoWorkspace.seed(demo, now: Date())
    DemoWorkspace.history(demo, now: Date())
    let demoEnv = AppEnvironment(store: demo)
    demoEnv.calendarService = nil
    demoEnv.remindersService = nil
    demoEnv.sync.notesService = nil
    try renderScreens(prefix: "demo", env: demoEnv, output: output)

    print(failures.isEmpty ? "SHIP CHECKS PASS" : "SHIP CHECKS FAILED: \(failures.count)")
    if !failures.isEmpty { exit(1) }
  }

  static func renderScreens(prefix: String, env: AppEnvironment, output: URL) throws {
    for scheme in ["light", "dark"] {
      for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
        let tag = "\(scheme)-\(Int(size.width))"
        env.screen = .week
        for period in [CalendarPeriod.today, .week, .month] {
          env.period = period
          try render("\(prefix)-calendar-\(period.rawValue.lowercased())-\(tag)", RootView(), env: env, scheme: scheme, size: size, output: output)
        }
        for screen in AppEnvironment.Screen.allCases where screen != .week && screen != .today {
          env.screen = screen
          try render("\(prefix)-\(screen.rawValue)-\(tag)", RootView(), env: env, scheme: scheme, size: size, output: output)
        }
        env.screen = .week
        env.period = .today
      }
    }
    try render("\(prefix)-daily-review-light", DailyReviewView(), env: env, scheme: "light", size: CGSize(width: 760, height: 640), output: output)
    try render("\(prefix)-weekly-review-light", WeeklyReviewView(), env: env, scheme: "light", size: CGSize(width: 760, height: 640), output: output)
    try render("\(prefix)-settings-light", SettingsView(), env: env, scheme: "light", size: CGSize(width: 860, height: 640), output: output)
  }

  static func render<V: View>(_ name: String, _ view: V, env: AppEnvironment, scheme: String,
                              size: CGSize = CGSize(width: 1100, height: 720), output: URL) throws {
    let content = view.doBearAppearance().environment(\.colorScheme, scheme == "dark" ? .dark : .light)
      .environmentObject(env).environmentObject(env.store)
      .frame(width: size.width, height: size.height).background(Theme.canvas)
      .transaction { $0.disablesAnimations = true }
    let host = NSHostingView(rootView: content)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
    window.contentView = host
    host.frame = CGRect(origin: .zero, size: size)
    window.displayIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.12))
    host.layoutSubtreeIfNeeded()
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    window.contentView = nil
    guard let bytes = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try bytes.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
  }
}
