import DoBearCore
import XCTest
@testable import DoBearFocus

final class SessionQualityRatingTests: XCTestCase {
  let now = Date(timeIntervalSince1970: 2_000_000)
  func session() -> FocusSession {
    var s = FocusSession(title: "Write chapter", blockId: UUID(), taskId: UUID(), goalId: UUID(), plannedMinutes: 25, now: now)
    s.end = now
    return s
  }

  func testMappingAndTagRoundTrip() {
    XCTAssertEqual((1...5).map(SessionQualityRating.feedbackRating), [.didntWork, .didntWork, .okay, .workedWell, .workedWell])
    for n in 1...5 {
      let f = TaskFeedback(title: "x", titleKey: "x", rating: .okay, tags: ["Morning", SessionQualityRating.tag(n)])
      XCTAssertEqual(SessionQualityRating.value(of: f), n)
    }
    XCTAssertNil(SessionQualityRating.value(of: TaskFeedback(title: "x", titleKey: "x", rating: .okay, tags: ["Rated 9/5", "Morning"])))
    XCTAssertEqual(SessionQualityRating.accessibilityValue(nil), "Not rated")
    XCTAssertEqual(SessionQualityRating.accessibilityValue(4), "4 of 5")
  }

  func testRatingCreatesOneSessionFeedbackAndUpdatesInPlace() {
    let s = session()
    var list: [TaskFeedback] = []
    SessionQualityRating.apply(4, session: s, titleKey: "write chapter", to: &list, now: now)
    XCTAssertEqual(list.count, 1)
    XCTAssertEqual(list[0].sessionId, s.id)
    XCTAssertEqual(list[0].blockId, s.blockId)
    XCTAssertEqual(list[0].taskId, s.taskId)
    XCTAssertEqual(list[0].goalId, s.goalId)
    XCTAssertEqual(list[0].rating, .workedWell)
    XCTAssertEqual(list[0].tags, ["Rated 4/5"])
    SessionQualityRating.apply(2, session: s, titleKey: "write chapter", to: &list, now: now.addingTimeInterval(5))
    XCTAssertEqual(list.count, 1)
    XCTAssertEqual(list[0].rating, .didntWork)
    XCTAssertEqual(SessionQualityRating.current(sessionId: s.id, in: list), 2)
    XCTAssertEqual(list[0].updatedAt, now.addingTimeInterval(5))
  }

  func testKeepsNoteAndTagsOfExistingFeedback() {
    let s = session()
    var list = [TaskFeedback(sessionId: s.id, title: s.title, titleKey: "write chapter", rating: .okay, note: "Phone away helped",
                             tags: ["Morning"], now: now)]
    SessionQualityRating.apply(5, session: s, titleKey: "write chapter", to: &list, now: now)
    XCTAssertEqual(list.count, 1)
    XCTAssertEqual(list[0].note, "Phone away helped")
    XCTAssertEqual(list[0].tags, ["Rated 5/5", "Morning"])
    // Clearing removes only the rating; the user's own feedback stays.
    SessionQualityRating.apply(nil, session: s, titleKey: "write chapter", to: &list, now: now)
    XCTAssertEqual(list[0].tags, ["Morning"])
    XCTAssertNil(list[0].deletedAt)
    XCTAssertNil(SessionQualityRating.current(sessionId: s.id, in: list))
  }

  func testClearingRatingOnlyRecordTombstonesIt() {
    let s = session()
    var list: [TaskFeedback] = []
    SessionQualityRating.apply(3, session: s, titleKey: "k", to: &list, now: now)
    SessionQualityRating.apply(nil, session: s, titleKey: "k", to: &list, now: now)
    XCTAssertNotNil(list[0].deletedAt)
    XCTAssertNil(SessionQualityRating.record(sessionId: s.id, in: list))
    // Rating again after a clear starts a fresh record rather than reviving the tombstone.
    SessionQualityRating.apply(1, session: s, titleKey: "k", to: &list, now: now)
    XCTAssertEqual(list.filter { !$0.isDeleted }.count, 1)
    XCTAssertEqual(SessionQualityRating.current(sessionId: s.id, in: list), 1)
  }

  func testSkipAndInvalidValuesChangeNothing() {
    let s = session()
    var list: [TaskFeedback] = []
    SessionQualityRating.apply(nil, session: s, titleKey: "k", to: &list, now: now)
    SessionQualityRating.apply(0, session: s, titleKey: "k", to: &list, now: now)
    SessionQualityRating.apply(6, session: s, titleKey: "k", to: &list, now: now)
    XCTAssertTrue(list.isEmpty)
    // Other sessions' feedback is untouched.
    let other = TaskFeedback(sessionId: UUID(), title: "other", titleKey: "other", rating: .okay, tags: ["Rated 3/5"], now: now)
    list = [other]
    SessionQualityRating.apply(nil, session: s, titleKey: "k", to: &list, now: now)
    XCTAssertEqual(list, [other])
  }

  // MARK: Feedback turned off

  func testFeedbackOffNeitherShowsNorSaves() {
    XCTAssertTrue(SessionQualityRating.allowed(.always))
    XCTAssertTrue(SessionQualityRating.allowed(.focusOnly))
    XCTAssertFalse(SessionQualityRating.allowed(.never))
    let s = session()
    var list: [TaskFeedback] = []
    SessionQualityRating.apply(4, session: s, titleKey: "k", mode: .never, to: &list, now: now)
    XCTAssertTrue(list.isEmpty)
    SessionQualityRating.apply(4, session: s, titleKey: "k", mode: .focusOnly, to: &list, now: now)
    XCTAssertEqual(SessionQualityRating.current(sessionId: s.id, in: list), 4)
    // Turning feedback off later never clears or edits what was saved.
    SessionQualityRating.apply(nil, session: s, titleKey: "k", mode: .never, to: &list, now: now)
    XCTAssertEqual(SessionQualityRating.current(sessionId: s.id, in: list), 4)
  }

  // MARK: Editing in the feedback editor

  func rated(_ n: Int, rating: FeedbackRating, note: String = "", tags: [String] = []) -> TaskFeedback {
    TaskFeedback(sessionId: UUID(), title: "t", titleKey: "t", rating: rating, note: note, tags: tags + [SessionQualityRating.tag(n)], now: now)
  }

  func testCompatibleEditKeepsExactStars() {
    // 4 stars, then the editor adds a tag and a note and keeps "worked well": the 4 stays, first, with everything else.
    var f = rated(4, rating: .workedWell, note: "Phone away", tags: ["Morning", "Custom thing"])
    SessionQualityRating.reconcile(&f)
    XCTAssertEqual(f.tags, ["Rated 4/5", "Morning", "Custom thing"])
    XCTAssertEqual(f.note, "Phone away")
    XCTAssertEqual(SessionQualityRating.consistentValue(of: f), 4)
    // 1 and 2 both fit "didn't work".
    var g = rated(1, rating: .didntWork)
    SessionQualityRating.reconcile(&g)
    XCTAssertEqual(SessionQualityRating.value(of: g), 1)
  }

  func testIncompatibleEditClearsExactInsteadOfInventing() {
    // 5 stars, then the owner changes the broad rating to "okay": no exact score is kept or made up.
    var f = rated(5, rating: .okay, note: "Ran long", tags: ["Evening"])
    SessionQualityRating.reconcile(&f)
    XCTAssertEqual(f.rating, .okay)
    XCTAssertNil(SessionQualityRating.value(of: f))
    XCTAssertEqual(f.tags, ["Evening"])
    XCTAssertEqual(f.note, "Ran long")
    // A record with no exact score never gains one.
    var plain = TaskFeedback(title: "t", titleKey: "t", rating: .workedWell, tags: ["Morning"])
    SessionQualityRating.reconcile(&plain)
    XCTAssertEqual(plain.tags, ["Morning"])
  }

  func testStaleInconsistentTagShowsNoStarsAndReratingFixesIt() {
    let s = session()
    var stale = TaskFeedback(sessionId: s.id, title: s.title, titleKey: "k", rating: .didntWork, note: "n",
                             tags: ["Rated 5/5", "Rated 2/5", "Morning"], now: now)
    XCTAssertNil(SessionQualityRating.current(sessionId: s.id, in: [stale]))
    var list = [stale]
    SessionQualityRating.apply(5, session: s, titleKey: "k", to: &list, now: now)
    XCTAssertEqual(list.count, 1)
    XCTAssertEqual(list[0].rating, .workedWell)
    XCTAssertEqual(list[0].tags, ["Rated 5/5", "Morning"])
    XCTAssertEqual(list[0].note, "n")
    SessionQualityRating.reconcile(&stale)
    XCTAssertEqual(stale.tags, ["Morning"], "the exact value (5) contradicts didn't work, so every rating tag goes")
    XCTAssertEqual(stale.note, "n")
  }

  func testClearingWithNoteNeverLosesData() {
    let s = session()
    var list = [TaskFeedback(sessionId: s.id, title: s.title, titleKey: "k", rating: .workedWell, note: "Deep work before lunch",
                             tags: ["Rated 4/5"], now: now)]
    SessionQualityRating.apply(nil, session: s, titleKey: "k", mode: .always, to: &list, now: now)
    XCTAssertEqual(list.count, 1)
    XCTAssertNil(list[0].deletedAt)
    XCTAssertEqual(list[0].note, "Deep work before lunch")
    XCTAssertEqual(list[0].rating, .workedWell)
    XCTAssertEqual(list[0].tags, [])
    // Whitespace-only notes don't count as content.
    var blank = [TaskFeedback(sessionId: s.id, title: s.title, titleKey: "k", rating: .okay, note: "  \n", tags: ["Rated 3/5"], now: now)]
    SessionQualityRating.apply(nil, session: s, titleKey: "k", to: &blank, now: now)
    XCTAssertNotNil(blank[0].deletedAt)
  }

  // MARK: One card

  private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
  private func session(hour: Int, note: String?) -> FocusSession {
    let start = utc.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: hour))!
    var s = FocusSession(title: "Gym session 1", start: start, plannedMinutes: 40)
    s.end = start.addingTimeInterval(2400)
    s.note = note
    return s
  }

  func testStarsFillInTheTimeOfDayAndTheNote() {
    let s = session(hour: 9, note: " very good, do back next. ")
    var list = [TaskFeedback]()
    SessionQualityRating.rate(5, session: s, titleKey: "gym session", mode: .always, to: &list, calendar: utc)
    XCTAssertEqual(list.first?.tags, ["Rated 5/5", "Morning"])
    XCTAssertEqual(list.first?.note, "very good, do back next.")
    // A later change of stars keeps one time tag, and clearing leaves nothing behind.
    SessionQualityRating.rate(3, session: s, titleKey: "gym session", mode: .always, to: &list, calendar: utc)
    XCTAssertEqual(list.first?.tags, ["Rated 3/5", "Morning"])
    SessionQualityRating.rate(nil, session: s, titleKey: "gym session", mode: .always, to: &list, calendar: utc)
    XCTAssertEqual(list.filter { !$0.isDeleted }.count, 0)
    SessionQualityRating.rate(5, session: s, titleKey: "gym session", mode: .never, to: &list, calendar: utc)
    XCTAssertEqual(list.filter { !$0.isDeleted }.count, 0)
  }

  func testTheNoteFollowsEditsButNeverOverwritesOtherWords() {
    let s = session(hour: 23, note: nil)
    var list = [TaskFeedback]()
    SessionQualityRating.rate(4, session: s, titleKey: "gym session", mode: .always, to: &list, calendar: utc)
    XCTAssertEqual(list[0].tags.last, "Late")
    SessionQualityRating.noteChanged(from: nil, to: "Do back next", sessionId: s.id, in: &list)
    XCTAssertEqual(list[0].note, "Do back next")
    SessionQualityRating.noteChanged(from: "Do back next", to: "Do legs next", sessionId: s.id, in: &list)
    XCTAssertEqual(list[0].note, "Do legs next")
    list[0].note = "Good chest"
    SessionQualityRating.noteChanged(from: "Do legs next", to: "Rest", sessionId: s.id, in: &list)
    XCTAssertEqual(list[0].note, "Good chest")
    SessionQualityRating.toggle("Home", sessionId: s.id, in: &list)
    XCTAssertTrue(list[0].tags.contains("Home"))
    SessionQualityRating.toggle("Home", sessionId: s.id, in: &list)
    XCTAssertFalse(list[0].tags.contains("Home"))
  }
}
