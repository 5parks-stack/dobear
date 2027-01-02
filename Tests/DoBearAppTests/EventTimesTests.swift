import DoBearCore
import SwiftUI
import XCTest
@testable import DoBear

/// One calendar that can be written to. It only remembers what was created.
private final class FakeEventCalendar: CalendarService, @unchecked Sendable {
  var created: [EventDraft] = []
  func calendarAccess() -> AccessState { .granted }
  func requestCalendarAccess() async -> Bool { true }
  func calendars() -> [CalendarInfo] { [CalendarInfo(id: "dobear", title: "DoBear", sourceTitle: "", colorHex: "#4A90E2", isWritable: true)] }
  func ensureDoBearCalendar(existingId: String?) throws -> String { "dobear" }
  func events(in interval: DateInterval, calendarIds: Set<String>?, privateCalendarIds: Set<String>) -> [ExternalEvent] { [] }
  func upsertMirror(of block: Block, calendarId: String) throws -> String { "m" }
  func deleteMirror(eventId: String) throws {}
  func onChange(_ handler: @escaping @Sendable () -> Void) {}
  func createEvent(_ draft: EventDraft) throws -> String { created.append(draft); return "ev\(created.count)" }
}

/// The times shown when a sheet opens are the times it was opened with.
@MainActor final class EventTimesTests: XCTestCase {
  private func world() -> AppEnvironment {
    AppEnvironment(store: DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), buildTag: nil))
  }
  private func window(_ view: some View, _ env: AppEnvironment) -> NSWindow {
    let w = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 520, height: 520), styleMask: [.titled], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = NSHostingView(rootView: view.environmentObject(env).environmentObject(env.store))
    w.orderBack(nil)
    return w
  }
  private func pickers(_ view: NSView?) -> [NSDatePicker] {
    guard let view else { return [] }
    return (view as? NSDatePicker).map { [$0] } ?? view.subviews.flatMap { pickers($0) }
  }
  private func click(_ w: NSWindow) {
    let middle = NSPoint(x: w.contentView!.bounds.midX, y: w.contentView!.bounds.midY)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      w.sendEvent(NSEvent.mouseEvent(with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
    }
  }
  private func at(_ hour: Int, _ env: AppEnvironment) -> Date {
    let cal = env.calendar, day = cal.date(byAdding: .day, value: 3, to: cal.startOfDay(for: AppClock.now))!
    return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day)!
  }

  func testADraggedEventKeepsItsEnd() async throws {
    let env = world(), w = window(NewEventSheet(seed: NewEventSeed(day: at(13, env), start: at(13, env), end: at(14, env))), env)
    defer { w.close() }
    try await Task.sleep(for: .milliseconds(600))
    let times = pickers(w.contentView).filter { $0.datePickerElements.contains(.hourMinute) }.map(\.dateValue)
    XCTAssertEqual(times, [at(13, env), at(14, env)])
  }

  func testANewEventIsOneHour() async throws {
    let env = world(), w = window(NewEventSheet(seed: NewEventSeed()), env)
    defer { w.close() }
    try await Task.sleep(for: .milliseconds(600))
    let times = pickers(w.contentView).filter { $0.datePickerElements.contains(.hourMinute) }.map(\.dateValue)
    XCTAssertEqual(times.count, 2)
    XCTAssertEqual(try XCTUnwrap(times.last).timeIntervalSince(try XCTUnwrap(times.first)), 3600, accuracy: 1)
  }

  /// After 23:00 the next whole hour is tomorrow's, so the event must land tomorrow, not at the start of today.
  func testANewEventLateAtNightIsTomorrow() async throws {
    for (hour, minute, startsTomorrow) in [(23, 30, true), (23, 0, true), (22, 30, false), (0, 30, false)] {
      let env = world(), calendar = FakeEventCalendar(), cal = env.calendar
      env.calendarService = calendar
      env.calendars = calendar.calendars()
      let today = cal.date(byAdding: .day, value: 3, to: cal.startOfDay(for: Date()))!
      AppClock.override = cal.date(bySettingHour: hour, minute: minute, second: 0, of: today)!
      defer { AppClock.override = nil }
      let w = window(NewEventSheet(seed: NewEventSeed()), env)
      defer { w.close() }
      try await Task.sleep(for: .milliseconds(500))
      let title = try XCTUnwrap(fields(w.contentView).first { $0.placeholderString == "Title" })
      w.makeFirstResponder(title)
      (title.currentEditor() as? NSTextView)?.insertText("Call", replacementRange: NSRange(location: 0, length: 0))
      try await Task.sleep(for: .milliseconds(300))
      let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: w.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
      _ = w.performKeyEquivalent(with: enter)
      try await Task.sleep(for: .milliseconds(200))
      let saved = try XCTUnwrap(calendar.created.first, "nothing was saved at \(hour):\(minute)")
      let day = startsTomorrow ? cal.date(byAdding: .day, value: 1, to: today)! : today
      XCTAssertEqual(saved.start, cal.date(bySettingHour: (hour + 1) % 24, minute: 0, second: 0, of: day)!, "\(hour):\(minute)")
      XCTAssertEqual(saved.end.timeIntervalSince(saved.start), 3600)
    }
  }
  private func fields(_ view: NSView?) -> [NSTextField] {
    guard let view else { return [] }
    return (view as? NSTextField).map { [$0] } ?? view.subviews.flatMap { fields($0) }
  }

  func testMovingTheStartKeepsTheLength() async throws {
    let env = world(), w = window(NewEventSheet(seed: NewEventSeed(day: at(13, env), start: at(13, env), end: at(15, env))), env)
    defer { w.close() }
    try await Task.sleep(for: .milliseconds(600))
    let times = { self.pickers(w.contentView).filter { $0.datePickerElements.contains(.hourMinute) } }
    let start = try XCTUnwrap(times().first)
    start.dateValue = at(16, env)
    start.sendAction(start.action, to: start.target)
    try await Task.sleep(for: .milliseconds(300))
    XCTAssertEqual(times().map(\.dateValue), [at(16, env), at(18, env)])
  }

  func testAnExistingEventKeepsItsTimes() async throws {
    let env = world()
    let event = ExternalEvent(id: "e", calendarId: "c", calendarTitle: "Work", title: "Call", start: at(10, env), end: at(12, env), isAllDay: false, isPrivate: false)
    let w = window(NewEventSheet(seed: .edit(event)), env)
    defer { w.close() }
    try await Task.sleep(for: .milliseconds(600))
    let times = pickers(w.contentView).filter { $0.datePickerElements.contains(.hourMinute) }.map(\.dateValue)
    XCTAssertEqual(times, [at(10, env), at(12, env)])
  }

  func testEditTimeOpensAtTheSuggestedTime() async throws {
    let env = world(), block = Block(title: "Call", start: at(15, env), end: at(16, env))
    let plan = ChangeSet(source: .user, title: "Plan", ops: [ChangeOp(kind: .add, before: nil, after: block, reason: "")])
    let w = window(ProposalTimeControl(block: block, plan: plan) { _ in }, env)
    defer { w.close() }
    try await Task.sleep(for: .milliseconds(300))
    let before = Set(NSApp.windows.map(\.windowNumber))
    click(w)
    try await Task.sleep(for: .milliseconds(800))
    let popover = NSApp.windows.filter { !before.contains($0.windowNumber) }
    let times = popover.flatMap { pickers($0.contentView) }.map(\.dateValue)
    popover.forEach { $0.close() }
    XCTAssertEqual(times, [at(15, env), at(16, env)])
  }
}
