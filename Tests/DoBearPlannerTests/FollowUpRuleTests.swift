import DoBearCore
import XCTest

@testable import DoBearPlanner

/// Which event "Any follow-ups?" asks about, that it asks once, and how the typed tasks are linked.
@MainActor final class FollowUpRuleTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func event(_ id: String = "e", calendar: String = "work", title: String = "Weekly sync", endedAgo minutes: Double = 5,
                     length: Double = 30) -> ExternalEvent {
    let end = now.addingTimeInterval(-minutes * 60)
    return ExternalEvent(id: id, calendarId: calendar, calendarTitle: calendar, title: title, start: end.addingTimeInterval(-length * 60),
                         end: end, isAllDay: false, isPrivate: false)
  }
  private func data(on calendars: Set<String>? = ["work"]) -> AppData {
    var d = AppData()
    d.settings.followUpCalendars = calendars
    return d
  }
  private func next(_ events: [ExternalEvent], _ d: AppData, at date: Date? = nil, focusing: Bool = false) -> String? {
    FollowUpRule.next(events: events, data: d, now: date ?? now, focusing: focusing)?.id
  }

  func testOffByDefaultAndPerCalendar() {
    XCTAssertNil(next([event()], AppData()))
    XCTAssertNil(next([event()], data(on: ["home"])))
    XCTAssertEqual(next([event("h", calendar: "home"), event("w")], data()), "w")
  }

  func testHiddenCalendarIsNotAsked() {
    var d = data()
    d.settings.hiddenCalendarIds = ["work"]
    XCTAssertNil(next([event()], d))
  }

  func testNotForAllDayDeclinedCancelledOrDayLongEvents() {
    var allDay = event(); allDay.isAllDay = true
    var declined = event(); declined.declinedOrCancelled = true
    XCTAssertNil(next([allDay, declined, event(length: 24 * 60), event(length: 0)], data()))
  }

  func testNotForDoBearsOwnCalendarOrBlocks() {
    var d = data(on: ["dobear", "home"])
    d.settings.doBearCalendarId = "dobear"
    var own = event(calendar: "dobear"); own.calendarTitle = Defaults.calendarName
    XCTAssertNil(next([own], d))
    var block = event(calendar: "home"); block.url = URL(string: "dobear://block/\(UUID().uuidString)")
    XCTAssertNil(next([block], d))
    // Blocks written to a personal calendar: the user's own events there still count.
    d.settings.doBearCalendarId = "home"
    XCTAssertEqual(next([event(calendar: "home")], d), "e")
  }

  func testOnlyBetweenTheEndAndTheWindow() {
    let e = event(endedAgo: 0)
    XCTAssertNil(next([e], data(), at: e.end.addingTimeInterval(-1)))
    XCTAssertEqual(next([e], data(), at: e.end), "e")
    XCTAssertEqual(next([e], data(), at: e.end.addingTimeInterval(FollowUpRule.window - 1)), "e")
    XCTAssertNil(next([e], data(), at: e.end.addingTimeInterval(FollowUpRule.window)))
  }

  func testNothingDuringAFocusSession() {
    XCTAssertNil(next([event()], data(), focusing: true))
  }

  func testSeveralEventsAskOnceAboutTheLatest() {
    let events = [event("a", endedAgo: 90), event("b", endedAgo: 10), event("c", endedAgo: 40)]
    var d = data()
    XCTAssertEqual(next(events, d), "b")
    FollowUpRule.close(events[1], events: events, in: &d, now: now)
    XCTAssertNil(next(events, d), "the older ones don't queue up")
    let later = event("d", endedAgo: -30)
    XCTAssertEqual(next(events + [later], d, at: later.end), "d")
  }

  func testClosingAnOlderOneKeepsTheNewerOne() {
    let events = [event("a", endedAgo: 40), event("b", endedAgo: 10)]
    var d = data()
    FollowUpRule.close(events[0], events: events, in: &d, now: now)
    XCTAssertEqual(next(events, d), "b")
  }

  func testAfterSleepOnlyARecentEventIsAsked() {
    let morning = (0..<5).map { event("m\($0)", endedAgo: 300 + Double($0) * 45) }
    XCTAssertNil(next(morning, data()), "hours away: all let go")
    XCTAssertEqual(next(morning + [event("last", endedAgo: 60)], data()), "last")
  }

  func testClosedStaysClosedWhenTheEventIsExtendedAndOldEntriesArePruned() {
    var d = data()
    d.followUpsClosed = ["old": now.addingTimeInterval(-30 * 86400)]
    FollowUpRule.close(event(endedAgo: 10), events: [], in: &d, now: now)
    XCTAssertEqual(d.followUpsClosed.map { Array($0.keys) }, ["e"])
    XCTAssertNil(next([event(endedAgo: 0)], d))
  }

  func testTasksShareOneNoteLinkedToTheEvent() throws {
    var d = data()
    let e = event()
    let a = try XCTUnwrap(FollowUpRule.add("Send the notes", to: e, in: &d, now: now))
    let b = try XCTUnwrap(FollowUpRule.add("Book the room tomorrow", to: e, in: &d, now: now))
    XCTAssertNil(FollowUpRule.add("  ", to: e, in: &d, now: now))
    XCTAssertEqual(d.tasks.map(\.title), ["Send the notes", "Book the room"])
    XCTAssertNotNil(d.tasks[1].dueDate)
    XCTAssertEqual(d.noteList.count, 1)
    XCTAssertEqual(d.noteList[0].links, [.event("e"), .task(a), .task(b)])
    XCTAssertEqual(d.noteList[0].eventId, "e")
    XCTAssertEqual(d.noteList[0].subjectTitle, "Weekly sync")
  }

  func testTheUsersOwnNoteOnTheEventIsLeftAlone() {
    var d = data()
    let own = Note(text: "Agenda", eventId: "e")
    d.noteList = [own]
    FollowUpRule.add("Send the notes", to: event(), in: &d, now: now)
    XCTAssertEqual(d.noteList.count, 2)
    XCTAssertEqual(d.noteList[0], own)
  }

  func testPrivateEventLeavesNoTitleAndPrivateTasks() {
    var d = data()
    d.settings.ai.privateCalendarIds = ["work"]
    FollowUpRule.add("Ring back", to: event(title: "Clinic"), in: &d, now: now)
    XCTAssertTrue(d.tasks[0].isPrivate)
    XCTAssertNil(d.noteList[0].subjectTitle)
    XCTAssertFalse(d.noteList[0].text.contains("Clinic"))
  }

  // MARK: Stored

  private func scratch() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("follow-ups-\(UUID()).json") }

  func testClosedSurvivesARestartAndUndo() {
    let url = scratch()
    defer { try? FileManager.default.removeItem(at: url) }
    let e = event()
    let store = DataStore(fileURL: url, buildTag: nil)
    store.updateSettings { $0.followUpCalendars = ["work"] }
    store.mutate { FollowUpRule.add("Send the notes", to: e, in: &$0, now: now) }
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    store.mutate { FollowUpRule.add("Book the room", to: e, in: &$0, now: now) }
    store.mutate(undoable: false) { FollowUpRule.close(e, events: [e], in: &$0, now: now) }
    store.undo()
    XCTAssertEqual(store.tasks.map(\.title), ["Send the notes"])
    XCTAssertEqual(store.notes.first?.links.count, 2, "the link goes with the task")
    XCTAssertNil(next([e], store.data), "undo doesn't ask again")
    store.undo()
    XCTAssertTrue(store.tasks.isEmpty)
    XCTAssertTrue(store.notes.isEmpty)
    store.redo()
    store.saveNow()
    let reopened = DataStore(fileURL: url, buildTag: nil)
    XCTAssertEqual(reopened.settings.followUpCalendars, ["work"])
    XCTAssertNil(next([e], reopened.data))
    XCTAssertEqual(reopened.notes.first?.eventId, "e")
  }

  func testRenamingATaskKeepsTheEventsTitleOnTheNote() {
    let url = scratch()
    defer { try? FileManager.default.removeItem(at: url) }
    let store = DataStore(fileURL: url, buildTag: nil)
    store.mutate { FollowUpRule.add("Send notes", to: event(), in: &$0, now: now) }
    store.mutate { $0.tasks[0].title = "Send the notes to Theo" }
    XCTAssertEqual(store.notes.first?.subjectTitle, "Weekly sync")
  }

  func testAnOlderPlannerStillOpens() throws {
    var old = data(on: ["work"])
    old.followUpsClosed = ["e": now]
    old.tasks = [TaskItem(title: "Essay")]
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
    json["followUpsClosed"] = nil
    var settings = try XCTUnwrap(json["settings"] as? [String: Any])
    XCTAssertNotNil(settings["followUpCalendars"])
    settings["followUpCalendars"] = nil
    json["settings"] = settings
    let opened = try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: json))
    XCTAssertEqual(opened.tasks.map(\.title), ["Essay"])
    XCTAssertNil(opened.settings.followUpCalendars)
    XCTAssertNil(next([event()], opened))
  }
}
