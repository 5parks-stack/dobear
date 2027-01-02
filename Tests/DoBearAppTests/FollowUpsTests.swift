import DoBearCore
import XCTest

@testable import DoBear

/// The "Any follow-ups?" row: Return adds and stays open, Done closes for good, and a later event never takes over mid-answer.
@MainActor final class FollowUpsTests: XCTestCase {
  private var folder: URL!
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-follow-ups-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    AppClock.override = now
  }
  override func tearDown() async throws {
    AppClock.override = nil
    try? FileManager.default.removeItem(at: folder)
  }

  private func event(_ id: String, endedAgo minutes: Double) -> ExternalEvent {
    let end = now.addingTimeInterval(-minutes * 60)
    return ExternalEvent(id: id, calendarId: "work", calendarTitle: "Work", title: id, start: end.addingTimeInterval(-1800), end: end,
                         isAllDay: false, isPrivate: false)
  }
  private func environment(_ events: [ExternalEvent]) -> AppEnvironment {
    let env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.store.updateSettings {
      $0.followUpCalendars = ["work"]
      $0.focus.showFloatingWidget = false
      $0.focus.defaultBlocking = .off
    }
    env.events = events
    env.followUps.refresh(env)
    return env
  }

  func testReturnAddsAndDoneCloses() {
    let env = environment([event("sync", endedAgo: 5)])
    let f = env.followUps
    XCTAssertEqual(f.event?.id, "sync")
    f.draft = "Send the notes"; f.add(env)
    XCTAssertEqual(f.event?.id, "sync", "ready for another")
    XCTAssertEqual(f.draft, "")
    f.draft = "Book the room"; f.done(env)
    XCTAssertEqual(env.store.tasks.map(\.title), ["Send the notes", "Book the room"], "a line left in the field is kept")
    XCTAssertNil(f.event)
    f.refresh(env)
    XCTAssertNil(f.event)
  }

  func testALaterEventWaitsWhileTyping() {
    let env = environment([event("first", endedAgo: 20)])
    let f = env.followUps
    f.draft = "Send"; f.typed()
    env.events.append(event("second", endedAgo: 0))
    f.refresh(env)
    XCTAssertEqual(f.event?.id, "first")
    f.done(env)
    XCTAssertEqual(f.event?.id, "second")
    XCTAssertEqual(f.draft, "")
    f.done(env)
    XCTAssertNil(f.event)
    XCTAssertEqual(env.store.tasks.count, 1, "Done with nothing typed adds nothing")
  }

  func testHiddenDuringFocusAndKeepsTheDraft() {
    let env = environment([event("sync", endedAgo: 5)])
    let f = env.followUps
    f.draft = "Send"; f.typed()
    let block = Block(title: "Essay", start: now, end: now.addingTimeInterval(1800))
    env.store.mutate(undoable: false) { $0.blocks = [block] }
    XCTAssertNotNil(env.startSession(for: block))
    f.refresh(env)
    XCTAssertNil(f.event)
    env.engine.cancel()
    f.refresh(env)
    XCTAssertEqual(f.event?.id, "sync")
    XCTAssertEqual(f.draft, "Send")
  }

  func testSwitchingTheCalendarOffRemovesIt() {
    let env = environment([event("sync", endedAgo: 5)])
    env.followUps.draft = "Send"; env.followUps.typed()
    env.store.updateSettings { $0.followUpCalendars = nil }
    env.followUps.refresh(env)
    XCTAssertNil(env.followUps.event)
  }
}
