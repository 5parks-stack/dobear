@testable import DoBearCore
@testable import DoBearAI
import DoBearPlanner
import DoBearFocus
import SwiftUI
import XCTest
@testable import DoBear

@MainActor final class NewcomerTests: XCTestCase {
  private let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  private let sampleTitle = "अभ्यास 👩🏿‍💻 مرحبا بالعالم " + String(repeating: "じ", count: 120)
  private var url: URL { root.appendingPathComponent("store.json") }
  override func setUp() async throws {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }
  override func tearDown() async throws {
    AppClock.override = nil
    try FileManager.default.removeItem(at: root)
  }
  private func open(_ file: URL) -> AppEnvironment {
    let e = AppEnvironment(store: DataStore(fileURL: file, buildTag: nil))
    e.calendarService = nil
    e.remindersService = nil
    e.sync.notesService = nil
    return e
  }

  func testDuplicateGoalOnDisk() throws {
    let g = Goal(title: "Read")
    let s = open(url).store
    s.mutate { $0.goals = [g, g] }
    s.saveNow()
    let e = open(url)
    // Coach preparation calls trajectories(), which requires unique keys.
    XCTAssertEqual(Set(e.store.goals.map(\.id)).count, e.store.goals.count)
  }

  func testDamage() throws {
    let bytes = Data("{bad".utf8)
    try bytes.write(to: url)
    let s = open(url).store
    XCTAssertNotNil(s.safeMode)
    s.updateSettings { $0.userName = sampleTitle }
    s.saveNow()
    XCTAssertEqual(try Data(contentsOf: url), bytes)
    let blocked = open(url.appendingPathComponent("blocked.json")).store
    blocked.updateSettings { $0.userName = sampleTitle }
    blocked.saveNow()
    XCTAssertNotNil(blocked.saveProblem)
  }

  func testChains() {
    var seed: UInt64 = 1721
    func pick(_ n: Int) -> Int {
      seed = seed &* 6364136223846793005 &+ 1
      return Int(seed >> 32) % n
    }
    let now = Date()
    for chain in 0..<300 {
      let file = root.appendingPathComponent("\(chain).json")
      var e = open(file)
      AppClock.override = now
      for i in 0..<30 {
        let s = e.store
        let tasks = s.tasks
        let action = tasks.isEmpty ? 0 : pick(18)
        let t = tasks.isEmpty ? nil : tasks[pick(tasks.count)]
        switch action {
        case 0, 1:
          s.upsert(TaskItem(title: "\(sampleTitle) \(i)", estimateMinutes: 30, dueDate: now.addingTimeInterval(86400)), in: \.tasks)
        case 2, 3: Actions.toggle(t!, store: s)
        case 4: s.delete(t!.id, in: \.tasks)
        case 5: s.undo()
        case 6: s.redo()
        case 7:
          let before = s.blocks
          e.present(e.planner.plan(.week(now), .pick))
          XCTAssertEqual(before, s.blocks)
        case 8: if let p = s.pendingChangeSet { e.accept(p, kept: true) }
        case 9: s.propose(nil)
        case 10: s.updateSettings { $0.planner.avoidsMeals.toggle() }
        case 11: e.screen = AppEnvironment.Screen.allCases[pick(AppEnvironment.Screen.allCases.count)]
        case 12: _ = InboxSorting.apply(tasks, sort: "due", filter: "مرحبا", env: e)
        case 13:
          s.saveNow()
          e = open(file)
          XCTAssertEqual(e.store.tasks.map(\.title), tasks.map(\.title), "chain \(chain) step \(i)")
          XCTAssertEqual(e.store.blocks.map(\.id), s.blocks.map(\.id))
        case 14:
          var b = s.blocks.first ?? Block(title: t!.title, taskId: t!.id, start: now, end: now.addingTimeInterval(1800))
          b.start.addTimeInterval(900)
          b.end.addTimeInterval(1800)
          s.upsert(b, in: \.blocks)
        case 15:
          e.engine.start(FocusSession(title: "Read", plannedMinutes: 25))
          e.engine.cancel()
          XCTAssertNil(e.engine.session)
        case 16:
          let parsed = QuickCaptureParser.parse("Read 25m tomorrow", goals: s.goals, now: AppClock.now, calendar: e.calendar)
          s.upsert(QuickCaptureView.draft(parsed), in: \.tasks)
        default: AppClock.override = now.addingTimeInterval(Double(pick(3)-1)*86400)
        }
        XCTAssertEqual(Set(s.tasks.map(\.id)).count, s.tasks.count)
        XCTAssertTrue(s.blocks.allSatisfy { $0.end > $0.start })
      }
      e.store.saveNow()
    }
  }

  func testYear() {
    let s = open(url).store
    let today = Date()
    s.mutate { d in
      for i in 0..<2000 {
        let at = today.addingTimeInterval(Double(i-1900)*15768)
        d.tasks.append(TaskItem(title: "\(sampleTitle) \(i)", estimateMinutes: 30, dueDate: at))
        d.blocks.append(Block(title: "Busy \(i)", start: at, end: at.addingTimeInterval(1800)))
      }
    }
    func time<T>(_ op: String, _ body: () -> T) -> T {
      let start = CFAbsoluteTimeGetCurrent()
      let result = body()
      let elapsed = CFAbsoluteTimeGetCurrent() - start
      print("YEAR", op, elapsed)
      if let budget = ProcessInfo.processInfo.environment["NEWCOMER_BUDGET"].flatMap(Double.init) {
        XCTAssertLessThanOrEqual(elapsed, budget, op)
      }
      return result
    }
    time("save") { s.saveNow() }
    let e = time("open") { open(url) }
    XCTAssertEqual(e.store.tasks.count, 2000)
    _ = time("search") { InboxSorting.apply(e.store.tasks, sort: "due", filter: "مرحبا", env: e) }
    time("tick") { Actions.toggle(e.store.tasks[0], store: e.store) }
    _ = time("plan") { e.planner.plan(.week(today), .pick) }
    e.store.saveNow()
  }
}

extension NewcomerTests {
  func testReturnToSetup() async {
    let e = open(url)
    let f = OnboardingFlow()
    f.attach(e)
    e.store.updateSettings { $0.userName = "   " }
    XCTAssertFalse(f.canContinue)
    e.store.updateSettings { $0.userName = sampleTitle }
    f.journey.welcomed = true
    f.advance()
    f.journey.coachChosen = true
    f.journey.ramble = sampleTitle
    f.back()
    f.advance()
    await f.connectCalendar()
    XCTAssertNotNil(f.notice)
    f.notice = nil
    await f.connectReminders()
    XCTAssertNotNil(f.notice)
    e.store.saveNow()
    let reopened = open(url)
    let resumed = OnboardingFlow()
    resumed.attach(reopened)
    XCTAssertEqual(resumed.journey.ramble, sampleTitle)
    resumed.setUpLater()
    XCTAssertEqual(reopened.screen, .week)
    XCTAssertTrue(reopened.store.settings.onboardingCompleted)
    reopened.store.saveNow()
  }

  func testShortSeason() throws {
    let e = open(url)
    let f = OnboardingFlow()
    f.attach(e)
    let start = AppCalendar.today()
    let end = try XCTUnwrap(e.calendar.date(byAdding: .day, value: 1, to: start))
    f.journey.start = start
    f.journey.weeks = 1
    f.journey.span = .init(start: start, end: end, weeks: 1)
    f.journey.goals = [DraftGoal(title: "Read", weeklyHours: 20)]
    f.commitSeason()
    f.planFirstWeek()
    XCTAssertTrue(f.keepPlan())
    XCTAssertEqual(e.store.data.seasons.first?.end, end)
    XCTAssertFalse(e.store.blocks.isEmpty)
    XCTAssertTrue(e.store.blocks.allSatisfy { $0.end <= end })
    e.store.saveNow()
  }

  func testFakeCoach() async {
    let e = open(url)
    e.store.updateSettings {
      $0.userName = sampleTitle
      $0.ai.enabled = true
      $0.ai.provider = .claudeCode
      $0.ai.providerChosen = true
    }
    let f = OnboardingFlow()
    f.attach(e)
    f.journey.welcomed = true
    f.advance()
    f.journey.coachChosen = true
    f.journey.ramble = "Write a book"
    f.journey.approveSending(to: .claudeCode)
    let before = e.store.data
    for message in ["not logged in", "command not found", "invalid JSON"] {
      f.notice = nil
      f.answer = { preview in
        try await Task.sleep(nanoseconds: 25_000_000)
        if message == "invalid JSON" {
          let log = AIRequestLogEntry(skill: "test", provider: .claudeCode, sharedSummary: [], characterCount: 0, outcome: "Fake")
          return try SkillValidator.decode("not JSON at all", preview: preview, log: log)
        }
        throw NSError(domain: "Fake", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
      }
      f.scan(force: true)
      for _ in 0..<100 where f.busySkill != nil { try? await Task.sleep(nanoseconds: 5_000_000) }
      XCTAssertNil(f.busySkill)
      XCTAssertNotNil(f.notice)
      XCTAssertEqual(e.store.data.tasks, before.tasks)
      XCTAssertEqual(e.store.data.goals, before.goals)
      XCTAssertEqual(e.store.data.blocks, before.blocks)
    }
    e.store.saveNow()
  }
}

extension NewcomerTests {
  func testScreens() throws {
    guard let path = ProcessInfo.processInfo.environment["NEWCOMER_IMAGES"] else {
      throw XCTSkip("Set NEWCOMER_IMAGES to a scratch folder for manual review")
    }
    let output = URL(fileURLWithPath: path)
    let motion = DS.motionEnabled, style = TimeFormat.styleOverride
    let defaults = UserDefaults.standard, startKey = AppCalendar.weekStartKey
    let weekday = defaults.object(forKey: startKey)
    DS.motionEnabled = false
    defer {
      DS.motionEnabled = motion
      TimeFormat.styleOverride = style
      defaults.set(weekday, forKey: startKey)
    }
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let env = open(url)
    let store = env.store
    store.updateSettings { $0.onboardingCompleted = true; $0.userName = sampleTitle; $0.ai.enabled = false }
    env.showOnboarding = false
    var scheme = "light"
    var frames: [URL] = []
    // DoBearSnapshots/Snapshots.swift, scaled down for the audit.
    func render<V: View>(_ name: String, _ view: V, size: CGSize = CGSize(width: 1360, height: 850)) throws {
      // Names that already carry a -dark/-light suffix (onboarding) pick their own scheme.
      let explicit = name.hasSuffix("-dark") ? "dark" : name.hasSuffix("-light") ? "light" : nil
      let scheme = explicit ?? scheme
      let name = explicit == nil ? name + "-" + scheme : name
      let content = view.environment(\.dynamicTypeSize, .accessibility2).doBearAppearance().environment(\.colorScheme, scheme == "dark" ? .dark : .light).environmentObject(env).environmentObject(store)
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
      let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 0.65), pixelsHigh: Int(size.height * 0.65), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
      rep.size = size
      host.cacheDisplay(in: host.bounds, to: rep)
      guard let bytes = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
      try bytes.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
      frames.append(output.appendingPathComponent(name + ".png"))
      print(name)
    }
    for n in [0, 1, 40] {
      let now = AppCalendar.today().addingTimeInterval(9 * 3600)
      store.mutate { d in
        d.goals = (0..<n).map { Goal(title: "\($0) " + sampleTitle) }
        d.notes = (0..<n).map { Note(text: "\($0) " + sampleTitle) }
        d.habits = (0..<n).map { Habit(title: "\($0) " + sampleTitle) }
        d.tasks = (0..<n).map { TaskItem(title: "\($0) " + sampleTitle, dueDate: now) }
        d.reflections = (0..<n).map { Reflection(kind: .note, text: "\($0) " + sampleTitle) }
        d.blocks = (0..<n).map { i in
          let start = now.addingTimeInterval(Double(i) * 900)
          return Block(title: sampleTitle, start: start, end: start.addingTimeInterval(2700))
        }
      }
      for mode in ["light", "dark"] {
        scheme = mode
        for size in [CGSize(width: 1100, height: 720), CGSize(width: 1440, height: 900)] {
          TimeFormat.styleOverride = size.width == 1100 ? .twelve : .twentyFour
          defaults.set(size.width == 1100 ? 1 : 2, forKey: startKey)
          frames.removeAll()
          let prefix = "\(n)-\(Int(size.width))-"
          func shot(_ label: String) throws {
            try autoreleasepool { try render(prefix + label, RootView(), size: size) }
          }
          env.screen = .week
          for p in CalendarPeriod.allCases {
            env.period = p
            try shot(p.rawValue)
          }
          for screen in AppEnvironment.Screen.allCases where screen != .today && screen != .week {
            env.screen = screen
            try shot(screen.rawValue)
          }
          try render(prefix + "settings", SettingsView(), size: CGSize(width: 860, height: 640))
          // One contact sheet per configuration, in the same order as the render calls.
          let sheet = NSImage(size: NSSize(width: 1200, height: 800))
          sheet.lockFocus()
          for (index, file) in frames.enumerated() {
            let cell = NSRect(x: index % 4 * 300, y: 600 - index / 4 * 200, width: 298, height: 198)
            NSImage(contentsOf: file)?.draw(in: cell)
          }
          sheet.unlockFocus()
          let rep = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(sheet.tiffRepresentation)))
          let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
          try png.write(to: output.appendingPathComponent(prefix + "sheet-" + mode + ".png"))
        }
      }
    }
    store.saveNow()
  }
}

private final class NewcomerServices: CalendarService, RemindersService, @unchecked Sendable {
  var access: AccessState = .denied
  var visible = true
  func calendarAccess() -> AccessState { access }
  func remindersAccess() -> AccessState { access }
  func requestCalendarAccess() async -> Bool { access == .granted }
  func requestRemindersAccess() async -> Bool { access == .granted }
  func calendars() -> [CalendarInfo] { lists() }
  func lists() -> [CalendarInfo] {
    visible && access == .granted ? [CalendarInfo(id: "work", title: "仕事", sourceTitle: "Test", colorHex: "#000000", isWritable: true)] : []
  }
  func ensureDoBearCalendar(existingId: String?) throws -> String { "work" }
  func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] {
    guard !lists().isEmpty else { return [] }
    return (0..<400).map { i in
      let start = interval.start.addingTimeInterval(3600 * Double(i))
      return ExternalEvent(id: "\(start)", calendarId: "work", calendarTitle: "仕事", title: "Busy", start: start,
                           end: start.addingTimeInterval(3500), isAllDay: false, isPrivate: false)
    }
  }
  func upsertMirror(of block: Block, calendarId: String) throws -> String { "fake" }
  func deleteMirror(eventId: String) throws {}
  func onChange(_ handler: @escaping @Sendable () -> Void) {}
  func sync(tasks: [TaskItem], listId: String?) async throws -> [TaskItem] {
    if !tasks.isEmpty { return tasks }
    return (0..<2000).map { i in
      var t = TaskItem(title: "仕事 \(i)")
      t.reminderId = "r\(i)"
      return t
    }
  }
  func sync(tasks: [TaskItem], listId: String?, review: SyncDeletionReview) async throws -> (tasks: [TaskItem], review: SyncDeletionReview) {
    (try await sync(tasks: tasks, listId: listId), review)
  }
}

extension NewcomerTests {
  func testAccess() async {
    let e = open(url)
    let fake = NewcomerServices()
    e.remindersService = fake
    e.calendarService = fake
    e.store.updateSettings { $0.onboardingCompleted = true; $0.syncReminders = true }
    await e.syncReminders()
    XCTAssertTrue(e.store.tasks.isEmpty)
    fake.access = .granted
    let start = CFAbsoluteTimeGetCurrent()
    await e.syncReminders()
    print("SYNC", CFAbsoluteTimeGetCurrent()-start)
    await e.syncReminders()
    XCTAssertEqual(e.store.tasks.count, 2000)
    e.refreshEvents()
    for _ in 0..<100 where e.events.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertFalse(e.events.isEmpty)
    fake.visible = false
    e.refreshEvents()
    for _ in 0..<100 where !e.events.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
    XCTAssertTrue(e.events.isEmpty)
    fake.access = .denied
    e.sync.refreshAccess()
    await e.syncReminders()
    XCTAssertTrue(e.calendars.isEmpty)
    XCTAssertEqual(e.store.tasks.count, 2000)
    e.store.saveNow()
  }

  func testYearSeason() {
    let e = open(url)
    let f = OnboardingFlow()
    f.attach(e)
    let start = AppCalendar.today()
    let end = e.calendar.date(byAdding: .year, value: 1, to: start)!
    f.journey.start = start
    f.journey.weeks = 53
    f.journey.span = .init(start: start, end: end, weeks: 53)
    f.journey.goals = [DraftGoal(title: sampleTitle, weeklyHours: 80), DraftGoal(title: "Read", weeklyHours: 0.5)]
    f.commitSeason()
    f.planFirstWeek()
    XCTAssertTrue(f.keepPlan())
    XCTAssertTrue(f.keepPlan())
    XCTAssertEqual(e.store.data.seasons.first?.end, end)
    XCTAssertFalse(e.store.blocks.isEmpty)
    XCTAssertEqual(Set(e.store.blocks.map(\.id)).count, e.store.blocks.count)
    e.store.saveNow()
  }
}

extension NewcomerTests {
  func testRevokedListPicker() {
    let e = open(url)
    let service = NewcomerServices()
    e.remindersService = service
    service.access = .granted
    e.lists = service.lists()
    XCTAssertEqual(e.lists.count, 1)
    service.access = .denied
    e.sync.refreshAccess()
    // ReminderSettings lists these rows even when the new fetch is empty.
    XCTAssertTrue(e.lists.isEmpty)
  }
}

extension NewcomerTests {
  func testResumeOnLastDay() throws {
    let e = open(url)
    let f = OnboardingFlow()
    f.attach(e)
    f.journey.weeks = 2
    f.journey.goals = [DraftGoal(title: "Read", weeklyHours: 20)]
    f.commitSeason()
    f.setUpLater()
    e.store.saveNow()
    let end = try XCTUnwrap(e.store.data.seasons.first?.end)
    AppClock.override = end.addingTimeInterval(-12 * 3600)
    let reopened = open(url)
    let resumed = OnboardingFlow()
    resumed.attach(reopened)
    XCTAssertEqual(resumed.journey.end, end)
    resumed.planFirstWeek()
    XCTAssertTrue(resumed.keepPlan())
    let late = reopened.store.blocks.filter { $0.end > end }
    XCTAssertEqual(late.count, 0)
    reopened.store.saveNow()
  }
}

extension NewcomerTests {
  func testOfflineEveryChapter() throws {
    var e = open(url)
    e.store.updateSettings { $0.ai.enabled = false; $0.userName = sampleTitle }
    var flow = OnboardingFlow()
    flow.attach(e)
    flow.journey.welcomed = true
    for step in OnboardingStep.allCases {
      XCTAssertEqual(flow.journey.step, step)
      if step == .dream {
        flow.journey.coachChosen = true
        flow.journey.ramble = "  \n "
        XCTAssertFalse(flow.canContinue)
        flow.journey.ramble = "Run a 10k. Build a portfolio website. Learn Spanish basics"
      }
      if step == .promise {
        flow.journey.identity = "I keep promises"
        flow.journey.drawSignature = false
        flow.journey.signature = "署名"
      }
      e.store.saveNow()
      e = open(url)
      flow = OnboardingFlow()
      flow.attach(e)
      XCTAssertEqual(flow.journey.step, step)
      if step != .start {
        flow.back()
        flow.advance()
        XCTAssertEqual(flow.journey.step, step)
      }
      guard flow.canContinue else { return XCTFail("Stuck at \(step)") }
      flow.advance()
    }
    XCTAssertTrue(e.store.settings.onboardingCompleted)
    XCTAssertEqual(e.screen, .week)
    XCTAssertFalse(e.store.blocks.isEmpty)
    XCTAssertEqual(e.store.data.seasons.count, 1)
    e.store.saveNow()
  }
}

extension NewcomerTests {
  func testClockAndRegion() throws {
    let e = open(url)
    let cal = e.calendar
    let midnight = try XCTUnwrap(cal.date(from: DateComponents(year: 2028, month: 2, day: 29)))
    let style = TimeFormat.styleOverride
    defer { TimeFormat.styleOverride = style }
    for (id, locale) in [(Calendar.Identifier.buddhist, "th_TH"), (.islamic, "ar_SA"), (.japanese, "ja_JP")] {
      var system = Calendar(identifier: id)
      system.locale = Locale(identifier: locale)
      let c = AppCalendar.counting(system)
      XCTAssertEqual(c.component(.year, from: midnight), 2028)
      for format in [TimeFormat.Style.twelve, .twentyFour] {
        TimeFormat.styleOverride = format
        XCTAssertFalse(TimeFormat.longDate(midnight, year: true, calendar: c).isEmpty)
        XCTAssertNotEqual(TimeFormat.time(midnight, calendar: c), TimeFormat.time(midnight.addingTimeInterval(43200), calendar: c))
      }
    }
    e.period = .today
    for delta in [-60.0, 60, 43200, -43200, 86400] {
      let now = midnight.addingTimeInterval(delta)
      AppClock.override = now
      XCTAssertTrue(cal.isDate(e.shownDay, inSameDayAs: now))
      XCTAssertEqual(e.todayWorkDay, AppCalendar.today(now: now))
    }
    e.store.saveNow()
  }

  func testLateCoachAfterBack() async {
    let e = open(url)
    e.store.updateSettings {
      $0.userName = "A"
      $0.ai.enabled = true
      $0.ai.provider = .claudeCode
      $0.ai.providerChosen = true
    }
    let f = OnboardingFlow()
    f.attach(e)
    f.journey.welcomed = true
    f.advance()
    f.journey.coachChosen = true
    f.journey.ramble = "Run a marathon"
    f.journey.approveSending(to: .claudeCode)
    f.answer = { _ in
      try await Task.sleep(nanoseconds: 100_000_000)
      throw CancellationError()
    }
    f.advance()
    XCTAssertNotNil(f.busySkill)
    f.back()
    f.journey.ramble = sampleTitle
    try? await Task.sleep(nanoseconds: 180_000_000)
    XCTAssertEqual(f.journey.ramble, sampleTitle)
    XCTAssertEqual(f.journey.step, .dream)
    XCTAssertNil(f.busySkill)
    XCTAssertNil(f.pendingPreview)
    XCTAssertTrue(e.store.goals.isEmpty && e.store.tasks.isEmpty && e.store.blocks.isEmpty)
    e.store.saveNow()
  }
}
