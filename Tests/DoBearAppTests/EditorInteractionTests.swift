import DoBearCore
import DoBearPlanner
import SwiftUI
import XCTest
@testable import DoBear

/// Exercise the controls in an off-screen window with a temporary planner.
@MainActor final class EditorInteractionTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var window: NSWindow!

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 600, height: 740),
                      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }

  override func tearDown() async throws {
    window.close()
    window = nil
    env.store.saveNow()
    env = nil
    try FileManager.default.removeItem(at: folder)
  }

  private func show(_ view: some View) {
    let host = NSHostingView(rootView: view.environmentObject(env.store).environmentObject(env))
    window.contentView = host
    window.setContentSize(host.fittingSize)
    window.orderBack(nil)
    settle()
  }

  private func settle() {
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
  }

  private func typeName(_ name: String) throws {
    func fields(_ view: NSView) -> [NSTextField] {
      (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields)
    }
    let field = try XCTUnwrap(fields(window.contentView!).first { $0.isEditable })
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.insertText(name, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    settle()
    XCTAssertEqual(editor.string, name)
  }

  // Compare only the sheet heading, away from the field, caret and changing controls.
  private func heading() throws -> Data {
    let view = try XCTUnwrap(window.contentView)
    let rect = NSRect(x: 18, y: view.isFlipped ? 14 : view.bounds.height - 52, width: 140, height: 38)
    let image = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: rect))
    view.cacheDisplay(in: rect, to: image)
    return try XCTUnwrap(image.representation(using: .png, properties: [:]))
  }

  func testNewHabitKeepsHeadingWhileTyping() throws {
    show(HabitEditor(habit: Habit(title: "")) { _ in })
    let initial = try heading()
    try typeName("R")
    XCTAssertEqual(try heading(), initial)
  }

  func testNewGoalKeepsHeadingAfterFirstMilestone() throws {
    var goal = Goal(title: "")
    show(GoalEditor(goal: goal))
    let initial = try heading()
    try typeName("G")
    XCTAssertEqual(try heading(), initial)
    // Adding a milestone saves the draft goal before the sheet is closed.
    goal.title = "G"
    env.store.upsert(goal, in: \.goals)
    env.store.upsert(Milestone(goalId: goal.id, title: "First"), in: \.milestones)
    settle()
    XCTAssertEqual(try heading(), initial)
  }

  /// Hours typed, then Save straight away: by click and by Return.
  func testNumberTypedJustBeforeSaveIsKept() throws {
    for byReturn in [false, true] {
      var goal = Goal(title: "Run"); goal.weeklyHours = 3
      env.store.upsert(goal, in: \.goals)
      show(GoalEditor(goal: goal))
      func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
      let field = try XCTUnwrap(fields(window.contentView!).first { $0.isEditable && $0.stringValue == "3" })
      XCTAssertTrue(window.makeFirstResponder(field))
      let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
      editor.insertText("12", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      settle()
      if byReturn {
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        settle()
      }
      let view = window.contentView!
      // Save sits in the bottom right corner.
      try click(NSPoint(x: view.bounds.maxX - 40, y: view.isFlipped ? view.bounds.maxY - 30 : 30))
      settle()
      XCTAssertEqual(env.store.goal(goal.id)?.weeklyHours, 12, byReturn ? "Return" : "click")
    }
  }

  /// Types in the field with this text or prompt, then clicks Save without Return.
  private func type(_ text: String, inFieldAsking prompt: String) throws {
    func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
    let field = try XCTUnwrap(fields(window.contentView!).first { $0.isEditable && ($0.placeholderString ?? $0.placeholderAttributedString?.string) == prompt }, prompt)
    XCTAssertTrue(window.makeFirstResponder(field))
    try XCTUnwrap(field.currentEditor() as? NSTextView).insertText(text, replacementRange: NSRange(location: 0, length: 0))
    settle()
  }
  private func clickSave() throws {
    let view = window.contentView!
    try click(NSPoint(x: view.bounds.maxX - 40, y: view.isFlipped ? view.bounds.maxY - 30 : 30))
    settle()
  }

  /// A milestone, topic or exam still in its field when Save is clicked was lost.
  func testAMilestoneAndExamTypedJustBeforeSaveAreKept() throws {
    let plain = Goal(title: "Launch")
    env.store.upsert(plain, in: \.goals)
    show(GoalEditor(goal: plain))
    try type("Beta out", inFieldAsking: "Add a milestone")
    try clickSave()
    XCTAssertEqual(env.store.milestones.filter { $0.goalId == plain.id }.map(\.title), ["Beta out"])

    var study = Goal(title: "Physics"); study.kind = .outcome
    env.store.upsert(study, in: \.goals)
    show(GoalEditor(goal: study))
    try type("Waves", inFieldAsking: "Add a topic")
    try type("Paper 1", inFieldAsking: "Add an exam")
    try clickSave()
    let marks = env.store.milestones.filter { $0.goalId == study.id }
    XCTAssertEqual(Set(marks.map(\.title)), ["Waves", "Paper 1"])
    XCTAssertEqual(marks.first { $0.title == "Paper 1" }?.isPinned, true)
  }

  /// "Then I do 30 min after lunch" with no "if" shows in reviews and "I’m stuck", so Save keeps it.
  func testAPlanWithoutItsIfIsKept() throws {
    var goal = Goal(title: "Run")
    var half = GoalObstacle.newPlan(); half.plan = "I run after lunch"
    goal.obstacles = [half, .newPlan()]
    env.store.upsert(goal, in: \.goals)
    show(GoalEditor(goal: goal))
    try clickSave()
    XCTAssertEqual(env.store.goal(goal.id)?.obstacles?.map(\.plan), ["I run after lunch"])
  }

  /// Private only in Coach’s own list: saving another change must not open the goal to Coach.
  func testSavingAGoalKeepsItPrivate() throws {
    let goal = Goal(title: "Health")
    env.store.upsert(goal, in: \.goals)
    env.store.updateSettings { $0.ai.privateGoalIds.insert(goal.id) }
    show(GoalEditor(goal: goal))
    try clickSave()
    XCTAssertEqual(env.store.goal(goal.id)?.isPrivate, true)
  }

  /// "Learned…" and "Shipped…" have no button. Closing without Return lost the line.
  func testLearnedAndShippedAreKeptOnClosing() throws {
    var goal = Goal(title: "App"); goal.kind = .project
    env.store.upsert(goal, in: \.goals)
    let session = FocusSession(title: "Build", goalId: goal.id, plannedMinutes: 25)
    show(SessionKindRow(session: session, store: env.store))
    try type("Ship small", inFieldAsking: "Learned…")
    window.contentView = NSView(); settle()
    XCTAssertEqual(env.store.notes.map(\.text), ["Learned: Ship small"])

    let week = DateInterval(start: Date().addingTimeInterval(-86400), duration: 7 * 86400)
    show(GoalKindReviewRow(goal: goal, period: week))
    try type("Beta", inFieldAsking: "Shipped…")
    window.contentView = NSView(); settle()
    XCTAssertEqual(env.store.data.goalLogList.map(\.text), ["Beta"])
  }

  /// A part still in its field when the task is closed was lost.
  func testAPartTypedJustBeforeClosingIsKept() throws {
    let task = TaskItem(title: "Essay")
    env.store.upsert(task, in: \.tasks)
    show(TaskPanel(task: task, width: 360, dismiss: {}))
    try type("Outline", inFieldAsking: "Add part")
    window.contentView = NSView(); settle()
    XCTAssertEqual(env.store.task(task.id)?.subtasks.map(\.title), ["Outline"])
  }

  /// The cursor only resting in the title: a new name and tags from another window or Reminders are not put back.
  func testAnOpenTaskPanelKeepsChangesMadeElsewhere() throws {
    func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
    for typed in [false, true] {
      let task = TaskItem(title: "Old name", notes: "Old words", tags: ["old"])
      env.store.mutate { $0.tasks = [task] }
      show(TaskPanel(task: task, width: 320) {}.frame(height: 700))
      let title = try XCTUnwrap(fields(window.contentView!).first { $0.stringValue == "Old name" })
      XCTAssertTrue(window.makeFirstResponder(title))
      settle()
      if typed {
        let editor = try XCTUnwrap(title.currentEditor() as? NSTextView)
        editor.insertText("Typed here", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
        settle()
      }
      var other = try XCTUnwrap(env.store.task(task.id))
      other.title = "New name"; other.notes = "New words"; other.tags = ["new"]
      env.store.upsert(other, in: \.tasks)
      settle()
      show(Text("Closed"))
      let now = try XCTUnwrap(env.store.task(task.id))
      XCTAssertEqual(now.title, typed ? "Typed here" : "New name")
      XCTAssertEqual(now.notes, "New words")
      XCTAssertEqual(now.tags, ["new"])
    }
  }

  /// A website still in the field when Save is clicked was never blocked.
  func testAWebsiteTypedJustBeforeSaveIsBlocked() throws {
    let list = BlockPreset(name: "Social", domains: ["reddit.com"])
    env.store.updateSettings { $0.focus.presets = [list] }
    var renamed = list; renamed.name = "Socials"   // so a click that missed Save can't pass for a lost website
    show(PresetEditor(preset: renamed))
    try type("https://www.youtube.com/feed", inFieldAsking: "example.com")
    // On a busy Mac, drawing the app icons for the first time can hold everything up and swallow the click.
    RunLoop.main.run(until: Date().addingTimeInterval(1.5))
    try clickSave()
    XCTAssertEqual(env.store.settings.focus.presets.first?.name, "Socials", "Save was not clicked")
    XCTAssertEqual(env.store.settings.focus.presets.first?.domains, ["reddit.com", "youtube.com"])
  }

  private func click(_ point: NSPoint) throws {
    let view = try XCTUnwrap(window.contentView)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      window.sendEvent(event)
      settle()
    }
  }

  private func clickCentre() throws {
    let view = try XCTUnwrap(window.contentView)
    let point = NSPoint(x: view.bounds.midX, y: view.bounds.midY)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
      window.sendEvent(event)
    }
    settle()
  }

  func testCoachRulesOpensFromTheWords() throws {
    show(CoachRulesEditor().fixedSize())
    let view = try XCTUnwrap(window.contentView)
    let height = view.fittingSize.height
    try clickCentre()
    XCTAssertGreaterThan(view.fittingSize.height, height)
  }

  /// A note typed under a task, then another task picked, or the card closed by clicking away.
  func testAQuickNoteIsKeptOnTheTaskItWasTypedFor() throws {
    let a = TaskItem(title: "Call Sam"), b = TaskItem(title: "Post parcel")
    env.store.mutate { $0.tasks = [a, b] }
    show(NotesSection(taskId: a.id, title: a.title).id(a.id).frame(width: 300))
    try type("Ask about Friday", inFieldAsking: "Add a note")
    XCTAssertTrue(env.store.notes.isEmpty)
    window.contentView = NSHostingView(rootView: NotesSection(taskId: b.id, title: b.title).id(b.id).environmentObject(env.store))
    settle()
    XCTAssertEqual(env.store.notes.map(\.text), ["Ask about Friday"])
    XCTAssertEqual(env.store.notes.first?.links, [.task(a.id)])
  }

  private func numberField(_ shown: String) throws -> NSTextView {
    func fields(_ view: NSView) -> [NSTextField] { (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap(fields) }
    let field = try XCTUnwrap(fields(window.contentView!).first { $0.isEditable && $0.stringValue == shown }, "no field showing \(shown)")
    XCTAssertTrue(window.makeFirstResponder(field))
    return try XCTUnwrap(field.currentEditor() as? NSTextView)
  }

  /// Ticked in another window while its editor is open.
  func testSavingAHabitKeepsATickMadeMeanwhile() throws {
    let habit = Habit(title: "Read", schedule: .daily, now: Date())
    env.store.upsertHabit(habit)
    let store = env.store
    show(HabitEditor(habit: habit) { if let h = $0 { store.upsertHabit(h) } })
    env.toggleHabitToday(habit)
    XCTAssertEqual(store.habits.first?.completions.values.reduce(0, +), 1)
    try typeName("Read more")
    try clickSave()
    XCTAssertEqual(store.habits.first?.title, "Read more")
    XCTAssertEqual(store.habits.first?.completions.values.reduce(0, +), 1)
  }

  /// A weight typed in its chip, then Save or Cancel without Return.
  func testAWeightTypedJustBeforeSaveIsKept() throws {
    for save in [true, false] {
      let goal = Goal(title: "Launch")
      var mark = Milestone(goalId: goal.id, title: "Beta"); mark.weight = 25
      env.store.upsert(goal, in: \.goals)
      env.store.upsert(mark, in: \.milestones)
      let editor = GoalEditor(goal: goal)
      show(editor)
      editor.typedWeights.values[mark.id] = .some(40)
      try save ? clickSave() : click(NSPoint(x: window.contentView!.bounds.maxX - 110, y: window.contentView!.isFlipped ? window.contentView!.bounds.maxY - 30 : 30))
      settle()
      XCTAssertEqual(env.store.milestones.first { $0.id == mark.id }?.weight, save ? 40 : 25)
    }
  }

  func testAWeightStillInItsChipIsReported() throws {
    var typed: [Double??] = [], values: [Double?] = []
    show(WeightChip(value: 25, isSet: true, typing: { typed.append($0) }) { values.append($0) }.frame(width: 90, height: 44))
    try clickCentre()
    try typeName("40")
    XCTAssertEqual(typed.last, .some(.some(40)))
    XCTAssertTrue(values.isEmpty)
    try XCTUnwrap(window.firstResponder as? NSTextView).insertNewline(nil)
    settle()
    XCTAssertEqual(values, [40])
    XCTAssertEqual(typed.last, .some(.none))
  }

  func testAPercentTypedJustBeforeClosingIsKept() throws {
    var task = TaskItem(title: "Essay", estimateMinutes: 60); task.progress = 0.25
    env.store.upsert(task, in: \.tasks)
    show(ProgressEditor(task: task))
    try numberField("25").insertText("40", replacementRange: NSRange(location: 0, length: 2))
    settle()
    show(Text("closed"))
    XCTAssertEqual(env.store.task(task.id)?.progress ?? 0, 0.4, accuracy: 0.001)
  }

  /// Ticked, deleted or changed elsewhere while the popover was open, with nothing typed in it.
  func testClosingAnUntouchedPercentChangesNothing() throws {
    let done = Date(timeIntervalSinceReferenceDate: 700_000_000)
    let changes: [(String, (inout TaskItem) -> Void)] = [
      ("ticked", { $0.completedAt = done; $0.status = .done }), ("deleted", { $0.deletedAt = done }), ("changed", { $0.progress = 0.7 }),
    ]
    for (name, change) in changes {
      var task = TaskItem(title: "Essay", estimateMinutes: 60); task.progress = 0.5
      env.store.upsert(task, in: \.tasks)
      show(ProgressEditor(task: task))
      env.store.mutate { d in d.tasks.indices.filter { d.tasks[$0].id == task.id }.forEach { change(&d.tasks[$0]) } }
      let before = env.store.task(task.id)
      show(Text("closed"))
      XCTAssertEqual(env.store.task(task.id), before, name)
    }
  }

  /// Minutes typed over an interrupted session's, then "Log focus" straight away.
  func testMinutesTypedForAnInterruptedSessionAreLogged() throws {
    for (worked, shown) in [(25.0, "25"), (0.5, "0")] {
      var session = FocusSession(title: "Essay", plannedMinutes: 50)
      session.start = Date().addingTimeInterval(-7200)
      session.end = session.start.addingTimeInterval(worked * 60)
      env.store.mutate(undoable: false) { $0.interruptedSessions = [session]; $0.sessions = [] }
      show(InterruptedRow(session: session))
      try numberField(shown).insertText("40", replacementRange: NSRange(location: 0, length: shown.count))
      settle()
      let view = window.contentView!
      try click(NSPoint(x: view.bounds.maxX - 50, y: view.isFlipped ? view.bounds.maxY - 30 : 30))
      settle()
      let saved = try XCTUnwrap(env.store.data.sessions.first, "not logged from \(shown)")
      XCTAssertEqual(saved.end!.timeIntervalSince(saved.start) / 60, 40, accuracy: 0.01, "from \(shown)")
    }
  }

  /// Nothing stops two areas having one name, or one called "Unassigned".
  func testAreasWithTheSameNameDraw() throws {
    let areas = ["Work", "Work", "Unassigned"].enumerated().map { LifeArea(name: $1, colorIndex: $0, order: $0) }
    env.store.updateSettings { $0.lifeAreas = areas }
    env.store.mutate { d in
      for (i, area) in (areas.map(\.id) + [UUID()]).enumerated() {
        var goal = Goal(title: "Goal \(i)"); goal.areaId = area
        var session = FocusSession(title: "Work", goalId: goal.id, plannedMinutes: 30)
        session.start = Date().addingTimeInterval(-3600 * Double(i + 2)); session.end = session.start.addingTimeInterval(1800)
        d.goals.append(goal); d.sessions.append(session)
      }
    }
    show(InsightsAreasSection().frame(width: 900))
    XCTAssertGreaterThan(window.contentView!.fittingSize.height, 200)
  }

  /// ⌘Z in a form that saves at the end took back the last saved change behind it.
  func testUndoStaysInsideAnOpenForm() throws {
    let habit = Habit(title: "Read", schedule: .daily, now: Date())
    env.store.upsertHabit(habit)
    XCTAssertFalse(DraftUndo.send(undo: true), "nothing open: saved data")
    for form in [AnyView(HabitEditor(habit: habit) { _ in }), AnyView(SeasonEditor()), AnyView(AreasEditor {}),
                 AnyView(JournalEditor(entry: Reflection(kind: .note, date: Date(), text: ""))), AnyView(WaitingSheet(task: TaskItem(title: "Post")) {})] {
      show(form)
      XCTAssertTrue(DraftUndo.send(undo: true))
      window.contentView = NSView(); settle()
      XCTAssertFalse(DraftUndo.send(undo: true), "closed again")
    }
  }

  func testEscapeClosesTheSessionCard() throws {
    var closed = 0
    let session = FocusSession(title: "Essay", plannedMinutes: 25)
    show(SessionResult(session: session, score: Analytics.focusScore(spans: []), feedback: { _ in }, close: { closed += 1 }))
    let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
      windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
    XCTAssertTrue(window.performKeyEquivalent(with: escape))
    settle()
    XCTAssertEqual(closed, 1)
  }

  func testMilestoneWeightAcceptsDecimalComma() throws {
    var values: [Double?] = []
    show(WeightChip(value: 25, isSet: true) { values.append($0) }.frame(width: 90, height: 44))
    try clickCentre()
    try typeName("12,5")
    let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
    editor.insertNewline(nil)
    settle()
    XCTAssertEqual(values, [12.5])
  }
}

extension EditorInteractionTests {
  func testClosingASecondTaskPanelKeepsTheOtherWindowsCondition() throws {
    var task = TaskItem(title: "Print")
    let first = TaskItem(title: "Approve")
    env.store.upsert(first, in: \.tasks)
    task.dependsOn = [first.id]
    task.conditionNote = "Old condition"
    env.store.upsert(task, in: \.tasks)
    let host = NSHostingView(rootView: AnyView(TaskPanel(task: task, width: 360, dismiss: {})
      .environmentObject(env.store).environmentObject(env)))
    window.contentView = host
    window.orderBack(nil)
    settle()
    var changed = task
    changed.conditionNote = "New condition"
    changed.title = "Print tomorrow"
    TaskFlow.save([changed], store: env.store)
    settle()
    host.rootView = AnyView(EmptyView())
    settle()
    let saved = try XCTUnwrap(env.store.task(task.id))
    XCTAssertEqual(saved.title, changed.title)
    XCTAssertEqual(saved.conditionNote, changed.conditionNote)
  }
}

extension EditorInteractionTests {
  func testDeletedSearchTargetsShowTheMissingSheetUntilUndo() {
    let goal = Goal(title: "Read")
    let task = TaskItem(title: "Chapter", goalId: goal.id)
    let store = env.store
    store.mutate { $0.goals = [goal]; $0.tasks = [task] }
    func size(_ target: DetailTarget) -> NSSize {
      NSHostingView(rootView: ItemDetailSheet(target: target).environmentObject(store).environmentObject(env)).fittingSize
    }
    let missing = size(.task(UUID()))
    store.mutate { $0.tasks[0].deletedAt = Date(); $0.goals[0].deletedAt = Date() }
    XCTAssertEqual(size(.task(task.id)), missing)
    XCTAssertEqual(size(.goal(goal.id)), missing)
    _ = store.undo()
    XCTAssertNotEqual(size(.task(task.id)), missing)
    XCTAssertNotEqual(size(.goal(goal.id)), missing)
  }
}
