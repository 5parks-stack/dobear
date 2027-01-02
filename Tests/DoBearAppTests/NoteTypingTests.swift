import DoBearAI
import DoBearCore
import SwiftUI
import XCTest
@testable import DoBear

/// What is typed in the Notes tab is kept, and never put back over a newer version. In an off-screen window.
@MainActor final class NoteTypingTests: XCTestCase {
  private var folder: URL!
  private var env: AppEnvironment!
  private var window: NSWindow!
  private var store: DataStore { env.store }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1000, height: 700),
                      styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
  }
  override func tearDown() async throws {
    Workspace.shared.selectedNote = nil
    window.close(); window = nil
    store.saveNow()
    env = nil
    try FileManager.default.removeItem(at: folder)
  }

  private func settle(_ seconds: Double = 0.2) {
    window.layoutIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
  }
  private func show(_ id: UUID) {
    Workspace.shared.selectedNote = id
    window.contentView = NSHostingView(rootView: NotesView().environmentObject(store).environmentObject(env).frame(width: 1000, height: 700))
    window.orderBack(nil)
    settle()
  }
  private func leave() { window.contentView = NSView(); settle(0.5) }
  private func type(_ text: String) throws {
    func find(_ v: NSView) -> LiveNSTextView? { (v as? LiveNSTextView) ?? v.subviews.lazy.compactMap(find).first }
    let view = try XCTUnwrap(find(window.contentView!))
    window.makeFirstResponder(view)
    view.insertText(text, replacementRange: NSRange(location: view.string.utf16.count, length: 0))
  }
  private func text(_ id: UUID) -> String? { store.notes.first { $0.id == id }?.text }

  func testANewerVersionIsNotPutBack() throws {
    var note = Note(text: "Plan\nold")
    store.upsert(note, in: \.noteList)
    show(note.id)
    note.text = "Plan\nnewer, from another window"
    store.upsert(note, in: \.noteList)
    settle()
    leave()
    XCTAssertEqual(text(note.id), "Plan\nnewer, from another window")
  }
  func testTypingGoesOnFromTheNewerVersion() throws {
    var note = Note(text: "Plan\nold")
    store.upsert(note, in: \.noteList)
    show(note.id)
    note.text = "Plan\nnewer"
    store.upsert(note, in: \.noteList)
    settle()
    try type("!")
    settle(0.8)
    XCTAssertEqual(text(note.id), "Plan\nnewer!")
  }
  func testANewNoteLeftRightAfterTypingIsKept() throws {
    let other = Note(text: "Other"), new = Note(text: "")
    store.upsert(other, in: \.noteList); store.upsert(new, in: \.noteList)
    show(new.id)
    try type("Buy milk")
    settle(0.1)
    Workspace.shared.selectedNote = other.id
    settle(1)
    XCTAssertEqual(text(new.id)?.trimmingCharacters(in: .whitespacesAndNewlines), "Buy milk")
  }
  func testLeavingNotesRightAfterTypingKeepsIt() throws {
    let new = Note(text: "")
    store.upsert(new, in: \.noteList)
    show(new.id)
    try type("Buy milk")
    settle(0.1)
    leave()
    XCTAssertEqual(text(new.id)?.trimmingCharacters(in: .whitespacesAndNewlines), "Buy milk")
  }
  func testQuittingRightAfterTypingKeepsIt() throws {
    let note = Note(text: "Plan\n")
    store.upsert(note, in: \.noteList)
    show(note.id)
    try type("call Sam")
    settle(0.1)
    NoteTyping.keep()
    XCTAssertEqual(text(note.id), "Plan\ncall Sam")
  }
  func testABlankNewNoteIsStillDropped() throws {
    let new = Note(text: "")
    store.upsert(new, in: \.noteList)
    show(new.id)
    leave()
    XCTAssertNil(text(new.id))
  }

  // MARK: The block card

  private func card(_ block: Block) {
    window.contentView = NSHostingView(rootView: BlockInspector(block: block) {}.environmentObject(store).environmentObject(env))
    window.orderBack(nil)
    settle()
  }
  private func block(taskId: UUID? = nil, goalId: UUID? = nil) -> Block {
    let start = AppClock.now.addingTimeInterval(3600)
    let block = Block(title: "Work", taskId: taskId, goalId: goalId, start: start, end: start.addingTimeInterval(1800))
    store.upsert(block, in: \.blocks)
    return block
  }
  func testChoosingATaskOnItsCardKeepsTheTasksNotes() {
    let goal = Goal(title: "Thesis"), task = TaskItem(title: "Chapter 1", goalId: goal.id, notes: "Call Sam first")
    store.upsert(goal, in: \.goals); store.upsert(task, in: \.tasks)
    var b = block(goalId: goal.id)
    card(b)
    b.taskId = task.id
    store.upsert(b, in: \.blocks)
    settle()
    leave()
    XCTAssertEqual(store.task(task.id)?.notes, "Call Sam first")
  }
  func testNotesChangedElsewhereAreNotPutBackByTheCard() {
    var task = TaskItem(title: "Chapter 1", notes: "old")
    store.upsert(task, in: \.tasks)
    card(block(taskId: task.id))
    task.notes = "newer"
    store.upsert(task, in: \.tasks)
    settle()
    leave()
    XCTAssertEqual(store.task(task.id)?.notes, "newer")
  }

  // MARK: Reviews and the season letter

  private func typeIn(_ placeholderOrText: String, _ words: String) throws {
    func fields(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? v.subviews.flatMap(fields) }
    let field = try XCTUnwrap(fields(window.contentView!).first {
      $0.isEditable && ($0.placeholderString == placeholderOrText || $0.placeholderAttributedString?.string == placeholderOrText || $0.stringValue == placeholderOrText)
    })
    window.makeFirstResponder(field)
    let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
    editor.insertText(words, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    settle()
  }
  private func screen(_ view: some View) {
    window.contentView = NSHostingView(rootView: view.environmentObject(store).environmentObject(env).frame(width: 1000, height: 700))
    window.orderBack(nil)
    settle()
  }
  private func shown(_ words: String) -> Bool {
    func fields(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? v.subviews.flatMap(fields) }
    return fields(window.contentView!).contains { $0.stringValue == words }
  }
  func testAReviewClosedByMistakeKeepsItsWords() throws {
    screen(DailyReviewView())
    try typeIn("A win, a blocker, a lesson…", "Finished the draft")
    leave()
    screen(DailyReviewView())
    XCTAssertTrue(shown("Finished the draft"))
    XCTAssertTrue(store.reflections.isEmpty)
    leave()
    screen(WeeklyReviewView())
    XCTAssertFalse(shown("Finished the draft"))
  }
  func testAnUnsignedLetterClosedByMistakeStaysADraft() throws {
    let start = AppCalendar.current.startOfDay(for: AppClock.now)
    let season = Season(title: "Spring", start: start, end: start.addingTimeInterval(84 * 86_400))
    store.upsert(season, in: \.seasons)
    screen(ManifestoView())
    leave()
    XCTAssertEqual(store.data.seasons.first?.manifesto.body, "", "Only opened")
    screen(ManifestoView())
    try typeIn(ManifestoWriter.fallback(data: store.data, seasonID: season.id).title, "My spring")
    leave()
    XCTAssertEqual(store.data.seasons.first?.manifesto.title, "My spring")
    XCTAssertEqual(store.data.seasons.first?.manifesto.isSigned, false)
  }
  func testNextSeasonsName() {
    XCTAssertEqual(RecapStory.next(after: "Season 2", number: 1), "Season 3")
    XCTAssertEqual(RecapStory.next(after: "Autumn 2026", number: 3), "Season 4")
    XCTAssertEqual(RecapStory.next(after: "Big 9223372036854775807", number: 1), "Season 2")
  }
  func testATaskDroppedOnTodayWaitsForTheMeetingThatIsOn() {
    let now = AppClock.now
    let on = ExternalEvent(id: "m", calendarId: "c", calendarTitle: "Work", title: "Standup", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(3000), isAllDay: false, isPrivate: false)
    env.events = [on]
    XCTAssertEqual(ScheduleTodayDrop.nextSlot(env: env, store: store), on.end)
    var free = on; free.available = true
    env.events = [free]
    XCTAssertLessThan(ScheduleTodayDrop.nextSlot(env: env, store: store), on.end)
  }
}
