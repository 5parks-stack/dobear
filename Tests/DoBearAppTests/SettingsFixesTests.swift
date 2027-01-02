import AppKit
import SwiftUI
import XCTest

@testable import DoBear
@testable import DoBearCore
@testable import DoBearFocus
import DoBearAI

/// Faults found while going through Settings on a fresh install.
@MainActor final class SettingsFixesTests: XCTestCase {
  private func environment() -> AppEnvironment {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("store.json")
    return AppEnvironment(store: DataStore(fileURL: url, buildTag: nil))
  }

  func testErasedFocusCannotReturnAtTheNextCheckpointOrFinish() throws {
    for locked in [false, true] {
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: dir) }
      let store = DataStore(fileURL: dir.appendingPathComponent("store.json"), buildTag: nil)
      let engine = FocusEngine(chime: { _ in })
      let env = AppEnvironment(store: store, engine: engine)
      env.wireFocusSaving()
      let old = FocusSession(title: "Erase this", plannedMinutes: 25, blocking: .off, locked: locked, sound: .off)
      engine.start(old)
      XCTAssertEqual(store.sessions.first?.id, old.id)
      SetupReset.erase(env, removeEvents: false)
      XCTAssertEqual(engine.session != nil, locked)
      engine.pause()
      XCTAssertTrue(store.data.sessions.isEmpty)
      XCTAssertTrue(store.data.activity.isEmpty)
      engine.endBecauseWorkDone()
      let next = FocusSession(title: "New planner", plannedMinutes: 25, blocking: .off, sound: .off)
      engine.start(next)
      engine.complete()
      store.saveNow()
      XCTAssertNil(store.saveProblem)
      let reopened = DataStore(fileURL: store.fileURL, buildTag: nil)
      XCTAssertEqual(reopened.data.sessions.map(\.id), [next.id])
      XCTAssertNil(reopened.data.activity[old.id])
    }
  }

  func testNameCanBeTypedNextToThePictureWithNoSeason() throws {
    let env = environment()
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = NSHostingView(rootView: ProfileHeader().environmentObject(env).environmentObject(env.store))
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    func fields(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? v.subviews.flatMap(fields) }
    let field = try XCTUnwrap(fields(window.contentView!).first { $0.isEditable })
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.insertText("Sam", replacementRange: NSRange(location: NSNotFound, length: 0))
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(env.store.settings.userName, "Sam")
  }

  func testMenuBarBearIsAPicture() throws {
    XCTAssertEqual(MenuBarLabel.bear.size, NSSize(width: 18, height: 18))
    let bitmap = try XCTUnwrap(MenuBarLabel.bear.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
    let middle = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
    XCTAssertGreaterThan(middle.alphaComponent, 0.9)
  }

  func testSettingsOpensInTheMiddle() {
    let screen = NSRect(x: 0, y: 80, width: 1440, height: 800)
    XCTAssertEqual(CentredWindow.origin(size: NSSize(width: 800, height: 600), in: screen), NSPoint(x: 320, y: 180))
    XCTAssertEqual(CentredWindow.origin(size: NSSize(width: 800, height: 900), in: screen).y, -20, "a tall window keeps its title bar on screen")
  }

  func testNewUserDefaults() {
    var s = AppSettings()
    Defaults.newUserSettings(&s, calendar: AppCalendar.current)
    XCTAssertEqual(s.planner.meals?.map(\.minute), [13 * 60, 20 * 60])
    s.planner.hours = WorkHours(startMinute: 11 * 60, endMinute: 60)
    XCTAssertEqual(s.planner.workDayShiftMinutes, 0, "days change at midnight unless asked")
    XCTAssertFalse(Defaults.hideWeekends)
  }

  func testNudgeIsAnsweredWithoutFocus() throws {
    let env = environment(), now = AppClock.now
    let task = TaskItem(title: "Reply to Sam", estimateMinutes: 30)
    let block = Block(title: task.title, taskId: task.id, start: now.addingTimeInterval(-3600), end: now.addingTimeInterval(-1800))
    env.store.mutate { $0.tasks = [task]; $0.blocks = [block] }
    let card = try XCTUnwrap(NudgeRules.evaluate(CoachProactive.shared.context(env)).first { $0.kind == .missedBlock })
    CoachProactive.shared.perform(.markDone, card, env: env)
    XCTAssertNotNil(env.store.block(block.id)?.completedAt)
    XCTAssertEqual(env.store.task(task.id)?.isDone, true)
    XCTAssertTrue(env.store.sessions.allSatisfy { $0.credited == true }, "credited as done, never as focus")
  }

  func testBriefingComesWithTheFirstOpenOfAWorkMorning() {
    let cal = AppCalendar.current
    func at(_ d: Int, _ h: Double) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d))!.addingTimeInterval(h * 3600) }
    var p = PlannerPreferences()   // Mon to Fri, 9 to 18; the 18th is a Wednesday
    func start(_ now: Date) -> Date? { CoachProactive.briefingWindow(at: now, planner: p, calendar: cal)?.start }
    XCTAssertEqual(start(at(18, 6)), at(18, 9), "opened early")
    XCTAssertEqual(start(at(18, 11.5)), at(18, 9), "opened late")
    XCTAssertNil(start(at(18, 2)))
    XCTAssertNil(start(at(18, 15)))
    XCTAssertNil(start(at(21, 9)), "a Saturday off")
    p.hours = WorkHours(startMinute: 22 * 60, endMinute: 6 * 60)
    XCTAssertEqual(start(at(18, 20)), at(18, 22), "a night shift's morning is the evening")
    XCTAssertEqual(start(at(19, 1)), at(18, 22), "still the same shift after midnight")
  }

  func testNotesSyncSwitchesItselfOffWhenMacOSRefuses() async throws {
    let env = environment()
    env.sync.notesService = RefusedNotes()
    env.sync.setNotesSync(true)
    for _ in 0..<50 where env.sync.notesAccess != .denied { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(env.sync.notesAccess, .denied)
    XCTAssertEqual(env.store.settings.syncAppleNotes, false, "never shown as on while it can't work")
  }

  func testBlocksMadeBeforeCalendarAccessAreWrittenOnceItIsGiven() async throws {
    let env = environment(), calendar = LateCalendar()
    env.calendarService = calendar
    let start = Date().addingTimeInterval(3600)
    env.store.mutate { $0.blocks = [Block(title: "Before access", start: start, end: start.addingTimeInterval(1800))] }
    env.sync.reconcileMirror()
    XCTAssertTrue(calendar.written.isEmpty)
    await env.connectCalendar()
    XCTAssertEqual(calendar.written, ["Before access"])
    env.sync.reconcileMirror()
    XCTAssertEqual(calendar.written.count, 1, "written once")
  }

  func testAMoveAppleCalendarRefusedIsKeptAndTriedAgain() {
    let env = environment(), calendar = LateCalendar()
    calendar.access = .granted
    env.calendarService = calendar
    env.store.updateSettings { $0.doBearCalendarId = "dobear" }
    let start = Date().addingTimeInterval(3600), later = start.addingTimeInterval(7200)
    let block = Block(title: "Moves", start: start, end: start.addingTimeInterval(1800))
    env.store.mutate { $0.blocks = [block] }
    env.sync.reconcileMirror()
    XCTAssertEqual(calendar.times[block.id.uuidString]?.start, start)
    calendar.refuses = true
    env.store.mutate { $0.blocks[0].start = later; $0.blocks[0].end = later.addingTimeInterval(1800) }
    env.sync.reconcileMirror()
    env.sync.pullMirrorTimes()
    XCTAssertEqual(env.store.blocks.first?.start, later, "the old time in Calendar never undoes the move")
    calendar.refuses = false
    env.sync.pullMirrorTimes()
    XCTAssertEqual(calendar.times[block.id.uuidString]?.start, later, "tried again")
    calendar.times[block.id.uuidString] = DateInterval(start: start, duration: 1800)
    env.sync.pullMirrorTimes()
    XCTAssertEqual(env.store.blocks.first?.start, start, "a later move in Calendar still counts")
  }

  func testAMoveJustMadeIsNotUndoneByACalendarChange() {
    let env = environment(), calendar = LateCalendar()
    calendar.access = .granted
    env.calendarService = calendar
    env.store.updateSettings { $0.doBearCalendarId = "dobear" }
    let start = Date().addingTimeInterval(3600), later = start.addingTimeInterval(7200)
    let block = Block(title: "Moves", start: start, end: start.addingTimeInterval(1800))
    env.store.mutate { $0.blocks = [block] }
    env.sync.reconcileMirror()
    env.store.mutate { $0.blocks[0].start = later; $0.blocks[0].end = later.addingTimeInterval(1800) }
    env.sync.pullMirrorTimes()
    XCTAssertEqual(env.store.blocks.first?.start, later)
    XCTAssertEqual(calendar.times[block.id.uuidString]?.start, later)
  }

  func testStartFreshNeedsACompleteBackup() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("store.json"), store = DataStore(fileURL: url, buildTag: nil)
    store.upsert(TaskItem(title: "Saved"), in: \.tasks)
    try SetupReset.backUp(store)
    let copies = try FileManager.default.contentsOfDirectory(atPath: folder.appendingPathComponent("backups").path)
    XCTAssertEqual(copies.count, 1)
    let other = DataStore(fileURL: url, buildTag: nil)
    other.upsert(TaskItem(title: "Elsewhere"), in: \.tasks)
    other.saveNow()
    store.upsert(TaskItem(title: "Not saved yet"), in: \.tasks)
    XCTAssertThrowsError(try SetupReset.backUp(store), "the file misses the latest change")
  }

  func testHabitRemindersFollowTheHabitNotItsTicks() {
    var habit = Habit(title: "Stretch", schedule: .weekdays, weekdays: [6, 2], reminderMinute: 480)
    let first = HabitReminders.Wanted(habit)
    XCTAssertEqual(first?.days, [2, 6])
    habit.completions = [AppCalendar.current.startOfDay(for: Date()): 1]
    XCTAssertEqual(HabitReminders.Wanted(habit, now: Date().addingTimeInterval(-86_400 * 3)), first, "a tick on another day books nothing again")
    habit.title = "Stretch more"
    XCTAssertNotEqual(HabitReminders.Wanted(habit), first)
    habit.deletedAt = Date()
    XCTAssertNil(HabitReminders.Wanted(habit))
    habit.deletedAt = nil
    habit.archived = true
    XCTAssertNil(HabitReminders.Wanted(habit))
  }

  func testTheLatestMoveWinsWhenCalendarWasOutOfReach() {
    let env = environment(), calendar = LateCalendar()
    calendar.access = .granted
    env.calendarService = calendar
    env.store.updateSettings { $0.doBearCalendarId = "dobear" }
    let start = Date().addingTimeInterval(3600), old = start.addingTimeInterval(7200)
    let block = Block(title: "Moved offline", start: start, end: start.addingTimeInterval(1800), calendarEventId: "x")
    env.store.mutate { $0.blocks = [block] }
    env.sync.start()  // the block already has an event, so launch writes nothing
    XCTAssertTrue(calendar.written.isEmpty)
    calendar.times = ["x": DateInterval(start: old, duration: 1800)]
    calendar.modified = block.updatedAt.addingTimeInterval(-60)
    env.sync.pullMirrorTimes()
    XCTAssertEqual(env.store.blocks.first?.start, start)
    XCTAssertEqual(calendar.written, ["Moved offline"])
    calendar.modified = Date().addingTimeInterval(60)
    calendar.times = [env.store.blocks[0].calendarEventId!: DateInterval(start: old, duration: 1800)]
    env.sync.pullMirrorTimes()
    XCTAssertEqual(env.store.blocks.first?.start, old, "moved in Calendar afterwards")
  }
}

private final class RefusedNotes: AppleNotesService, @unchecked Sendable {
  func automationAccess(ask: Bool) -> AccessState { .denied }
  func fetchNotes() throws -> [AppleNote] { [] }
  func createNote(text: String) throws -> AppleNote { throw CocoaError(.featureUnsupported) }
  func updateNote(id: String, text: String) throws -> AppleNote { throw CocoaError(.featureUnsupported) }
  func deleteNote(id: String) throws {}
}

private final class LateCalendar: CalendarService, @unchecked Sendable {
  var access = AccessState.notDetermined
  var written: [String] = []
  var refuses = false
  var times: [String: DateInterval] = [:]
  var modified: Date?
  func calendarAccess() -> AccessState { access }
  func requestCalendarAccess() async -> Bool { access = .granted; return true }
  func calendars() -> [CalendarInfo] { [] }
  func ensureDoBearCalendar(existingId: String?) throws -> String { "dobear" }
  func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] { [] }
  func upsertMirror(of block: Block, calendarId: String) throws -> String {
    if refuses { throw CocoaError(.featureUnsupported) }
    written.append(block.title)
    times[block.id.uuidString] = DateInterval(start: block.start, end: block.end)
    return block.id.uuidString
  }
  func mirrorTimes(eventIds: [String]) -> [String: MirrorTime] {
    times.filter { eventIds.contains($0.key) }.mapValues { MirrorTime($0, modified: modified) }
  }
  func deleteMirror(eventId: String) throws { times[eventId] = nil }
  func onChange(_ handler: @escaping @Sendable () -> Void) {}
}

extension SettingsFixesTests {
  private final class IncomingNotes: AppleNotesService, @unchecked Sendable {
    func automationAccess(ask: Bool) -> AccessState { .granted }
    func fetchNotes() throws -> [AppleNote] { [AppleNote(id: "one", text: "Old note", modifiedAt: Date())] }
    func createNote(text: String) throws -> AppleNote { throw CocoaError(.featureUnsupported) }
    func updateNote(id: String, text: String) throws -> AppleNote { throw CocoaError(.featureUnsupported) }
    func deleteNote(id: String) throws {}
  }

  func testLateNotesCannotRepopulateAnErasedPlanner() async throws {
    let env = environment(), store = env.store
    let folder = store.fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    env.calendarService = nil; env.remindersService = nil; env.sync.notesService = IncomingNotes()
    store.updateSettings { $0.onboardingCompleted = true; $0.syncAppleNotes = true }
    env.sync.syncNotes()
    XCTAssertTrue(env.sync.notesBusy)
    store.eraseAll()
    for _ in 0..<100 where env.sync.notesBusy { try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertFalse(env.sync.notesBusy)
    XCTAssertTrue(store.notes.isEmpty)
    store.saveNow()
    XCTAssertTrue(DataStore(fileURL: store.fileURL, buildTag: nil).notes.isEmpty)
  }

  func testEraseKeepingCalendarEventsLeavesThemAloneAfterReconnecting() throws {
    let env = environment(), store = env.store, calendar = LateCalendar()
    let folder = store.fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    calendar.access = .granted
    env.calendarService = calendar; env.remindersService = nil; env.sync.notesService = nil
    env.sync.ensureDoBearCalendar()
    let start = Date().addingTimeInterval(3600)
    let b = Block(title: "Keep", start: start, end: start.addingTimeInterval(1800))
    store.mutate { $0.blocks = [b] }
    env.sync.reconcileMirror()
    XCTAssertNotNil(calendar.times[b.id.uuidString])
    store.eraseAll()
    env.sync.ensureDoBearCalendar()
    env.sync.reconcileMirror()
    XCTAssertNotNil(calendar.times[b.id.uuidString])
    store.saveNow()
  }

  func testFreshStartBackupRestoresTheWholeExport() throws {
    let env = environment(), store = env.store
    let folder = store.fileURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    env.calendarService = nil; env.remindersService = nil; env.sync.notesService = nil
    let season = Season(title: "Winter", start: Date(), end: Date().addingTimeInterval(86400))
    let goal = Goal(seasonId: season.id, title: "Read", isPrivate: true, archived: true)
    let task = TaskItem(title: "Pages", goalId: goal.id)
    var habit = Habit(title: "Walk")
    habit.archived = true
    habit.completions = [AppCalendar.current.startOfDay(for: Date()): 1]
    store.mutate {
      $0.seasons = [season]; $0.goals = [goal]; $0.tasks = [task]; $0.habits = [habit]
      $0.reflections = [Reflection(kind: .weekly, text: "A week", goalRatings: [goal.id: .solid])]
      $0.notes = [Note(text: "First line\n📚")]
    }
    let original = try store.exportJSON()
    try SetupReset.backUp(store)
    store.eraseAll()
    XCTAssertFalse(store.canUndo || store.canRedo)
    XCTAssertTrue(DataStore(fileURL: store.fileURL, buildTag: nil).data.looksEmpty)
    let backups = try FileManager.default.contentsOfDirectory(at: folder.appendingPathComponent("backups"), includingPropertiesForKeys: nil)
    let copy = try XCTUnwrap(backups.first { $0.lastPathComponent.hasPrefix("store-before-fresh-start-") })
    let restored = folder.appendingPathComponent("restored.json")
    try FileManager.default.copyItem(at: copy, to: restored)
    XCTAssertEqual(try DataStore(fileURL: restored, buildTag: nil).exportJSON(), original)
  }
}
