import Foundation
import DoBearCore
import XCTest

@testable import DoBearPlanner

final class SearchTests: XCTestCase {
  var cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/London")!
    c.firstWeekday = 2
    return c
  }()
  /// Wednesday 25 Nov 2026, 10:30.
  var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 30))! }
  func day(_ d: Int, _ h: Int = 9) -> Date { cal.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h))! }

  // MARK: Token parsing

  func testParsesNaturalTokens() {
    let (f, tokens) = SearchQuery.parse("release due:tomorrow #deep is:done has:note type:event goal:writing notes", now: now, calendar: cal)
    XCTAssertEqual(f.text, "release notes")
    XCTAssertEqual(f.due, .tomorrow)
    XCTAssertEqual(f.tags, ["deep"])
    XCTAssertEqual(f.statuses, [.done])
    XCTAssertEqual(f.hasNotes, true)
    XCTAssertEqual(f.kinds, [.event])
    XCTAssertEqual(f.goalTerms, ["writing"])
    XCTAssertEqual(tokens.count, 6)
  }

  func testWeekdayTokensReuseCaptureParser() {
    let (f, _) = SearchQuery.parse("due<fri on:mon", now: now, calendar: cal)
    XCTAssertEqual(f.due, .onOrBefore(cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: day(27)))!))
    XCTAssertEqual(f.scheduled, .day(cal.startOfDay(for: day(30))))
    let (g, _) = SearchQuery.parse("due<=fri", now: now, calendar: cal)
    XCTAssertEqual(g.due, .onOrBefore(cal.startOfDay(for: day(27))))
  }

  func testCustomRangeOverdueAndDuration() {
    let (f, _) = SearchQuery.parse("due:2026-11-20..2026-11-22 dur<30 is:overdue energy:draining", now: now, calendar: cal)
    XCTAssertEqual(f.due, .between(cal.startOfDay(for: day(20)), cal.startOfDay(for: day(22))))
    XCTAssertEqual(f.maxMinutes, 30)
    XCTAssertEqual(f.statuses, [.overdue])
    XCTAssertEqual(f.energy, .draining)
  }

  func testUnknownTokensStayInText() {
    let (f, tokens) = SearchQuery.parse("due:someday is:weird http://x.com", now: now, calendar: cal)
    XCTAssertTrue(tokens.isEmpty)
    XCTAssertEqual(f.text, "due:someday is:weird http://x.com")
  }

  // MARK: Filters

  func sample() -> (AppData, [ExternalEvent]) {
    var d = AppData()
    let writing = Goal(title: "Writing", colorIndex: 0)
    let run = Goal(title: "Charity ride", colorIndex: 2)
    d.goals = [writing, run]
    var overdue = TaskItem(title: "Council tax form", estimateMinutes: 60, dueDate: day(23))
    overdue.tags = ["admin"]
    let tomorrow = TaskItem(title: "Draft chapter 3", goalId: writing.id, estimateMinutes: 90, dueDate: day(26), energy: .energizing)
    var done = TaskItem(title: "Easy jog", goalId: run.id, estimateMinutes: 30, dueDate: day(24))
    done.completedAt = day(24, 18)
    var reminder = TaskItem(title: "Book sports massage", estimateMinutes: 10, reminderId: "EK-1")
    reminder.notes = "Ask about knee"
    d.tasks = [overdue, tomorrow, done, reminder]
    d.blocks = [Block(title: "Draft chapter 3", taskId: tomorrow.id, goalId: writing.id, start: day(30, 9), end: day(30, 11))]
    d.notes = [Note(text: "# Outline\n- [ ] intro **hook**", pinned: true, taskId: tomorrow.id)]
    d.feedback = [TaskFeedback(taskId: done.id, goalId: run.id, title: "Easy jog", titleKey: TitleKey.make("Easy jog"), rating: .workedWell, note: "Ran before work")]
    let events = [ExternalEvent(id: "e1", calendarId: "w", calendarTitle: "Work", title: "Planning meeting", start: day(25, 12), end: day(25, 13), isAllDay: false, isPrivate: false, location: "Room 4"),
                  ExternalEvent(id: "e2", calendarId: "p", calendarTitle: "Personal", title: "Therapy", start: day(25, 15), end: day(25, 16), isAllDay: false, isPrivate: true)]
    return (d, events)
  }

  func run(_ q: String, sort: SearchSort = .relevance) -> [SearchItem] {
    let (d, events) = sample()
    let items = SearchIndex.build(data: d, events: events)
    return SearchIndex.search(q, items: items, goals: d.goals, now: now, calendar: cal, sort: sort)
  }

  func testOverdueAndDueFilters() {
    XCTAssertEqual(run("is:overdue").map(\.title), ["Council tax form"])
    XCTAssertEqual(run("due:overdue").map(\.title), ["Council tax form"])
    XCTAssertEqual(run("due:tomorrow type:task").map(\.title), ["Draft chapter 3"])
    XCTAssertEqual(Set(run("due:none type:task").map(\.title)), ["Book sports massage"])
  }

  func testGoalTagStatusAndCombination() {
    XCTAssertEqual(Set(run("goal:writ").map(\.kind)), [.goal, .task, .block, .note])
    XCTAssertEqual(run("#admin").map(\.title), ["Council tax form"])
    XCTAssertEqual(run("is:done type:task").map(\.title), ["Easy jog"])
    XCTAssertEqual(run("is:unscheduled is:open type:task").map(\.title).sorted(), ["Book sports massage", "Council tax form"])
    // Notes/feedback in the fixture carry the real creation time, so on a real Monday they match too.
    XCTAssertEqual(run("on:mon").map(\.kind).filter { $0 == .task || $0 == .block }, [.task, .block])
    XCTAssertEqual(run("has:reminder").map(\.title), ["Book sports massage"])
    XCTAssertEqual(Set(run("has:note type:task").map(\.title)), ["Draft chapter 3", "Book sports massage"])
    XCTAssertEqual(run("dur<=15").map(\.title), ["Book sports massage"])
    XCTAssertEqual(run("energy:energizing type:task").map(\.title), ["Draft chapter 3"])
  }

  func testTextSearchAcrossKindsAndPrivacy() {
    XCTAssertEqual(run("knee").map(\.title), ["Book sports massage"])
    XCTAssertEqual(run("outline").first?.kind, .note)
    XCTAssertEqual(run("before work").first?.kind, .feedback)
    XCTAssertEqual(run("room").first?.title, "Planning meeting")
    XCTAssertTrue(run("therapy").isEmpty, "private event titles are never indexed")
    XCTAssertEqual(run("type:reminder").map(\.title), ["Book sports massage"])
    XCTAssertTrue(run("type:task").contains { $0.kind == .reminder })
  }

  func testSortOptions() {
    XCTAssertEqual(run("type:task", sort: .due).map(\.title).first, "Council tax form")
    XCTAssertEqual(run("type:task", sort: .duration).map(\.title).first, "Book sports massage")
    XCTAssertEqual(run("type:task", sort: .goal).map(\.title).first, "Draft chapter 3")
  }

  // MARK: Title keys and feedback recall

  func testTitleKeyMatching() {
    XCTAssertEqual(TitleKey.make("Mix episode 2"), "mix")
    XCTAssertTrue(TitleKey.matches("Mix episode 2", "mix ep. 3"))
    XCTAssertTrue(TitleKey.matches("Écrire le chapitre", "ecrire LE chapitre!"))
    XCTAssertTrue(TitleKey.matches("Weekly review — week 47", "Weekly review"))
    XCTAssertFalse(TitleKey.matches("Mix episode 2", "Record episode 2"))
    XCTAssertEqual(TitleKey.make("Record the 9–5 interview"), "record interview")
    XCTAssertFalse(TitleKey.matches("", ""))
  }

  func testFeedbackRecallPrefersSameTitleThenGoal() {
    let goal = UUID()
    let old = TaskFeedback(title: "Mix episode 1", titleKey: TitleKey.make("Mix episode 1"), rating: .didntWork, note: "Evening, too tired", date: day(10))
    let recent = TaskFeedback(title: "Mix episode 2", titleKey: TitleKey.make("Mix episode 2"), rating: .workedWell, note: "Did it before lunch, phone in other room", date: day(17))
    let sameGoal = TaskFeedback(goalId: goal, title: "Record trailer", titleKey: TitleKey.make("Record trailer"), rating: .okay, date: day(20))
    let all = [old, recent, sameGoal]
    let history = FeedbackRecall.history(title: "Mix episode 3", goalId: goal, in: all)
    XCTAssertEqual(history.map(\.id), [recent.id, old.id, sameGoal.id])
    XCTAssertEqual(FeedbackRecall.line(history[0]), "Did it before lunch, phone in other room: worked well")
    XCTAssertEqual(FeedbackRecall.lastTime(title: "Something new", goalId: goal, in: all)?.id, sameGoal.id)
    XCTAssertNil(FeedbackRecall.lastTime(title: "Something new", goalId: nil, in: all))
  }

  // MARK: On this day and streak

  func testOnThisDay() {
    struct E { let id: Int; let date: Date }
    let today = day(25, 20)
    let items = [E(id: 1, date: day(18, 21)), E(id: 2, date: cal.date(from: DateComponents(year: 2026, month: 10, day: 25, hour: 8))!),
                 E(id: 3, date: cal.date(from: DateComponents(year: 2026, month: 8, day: 25, hour: 22))!), E(id: 4, date: day(19)),
                 E(id: 5, date: day(25))]
    let hits = OnThisDay.match(items, date: \.date, today: today, calendar: cal)
    XCTAssertEqual(hits.map(\.span), [.week, .month, .season])
    XCTAssertEqual(hits.map { $0.items.map(\.id) }, [[1], [2], [3]])
    XCTAssertTrue(OnThisDay.match([E(id: 9, date: day(24))], date: \.date, today: today, calendar: cal).isEmpty)
  }

  func testGentleStreak() {
    XCTAssertEqual(JournalStreak.current([day(22), day(23), day(24)], today: now, calendar: cal), 3, "today not written yet still counts")
    XCTAssertEqual(JournalStreak.current([day(23), day(24), day(25)], today: now, calendar: cal), 3)
    XCTAssertEqual(JournalStreak.current([day(20)], today: now, calendar: cal), 0)
    XCTAssertEqual(JournalStreak.best([day(1), day(2), day(3), day(10)], calendar: cal), 3)
  }

  func testPromptsAreDeterministic() {
    XCTAssertEqual(JournalPrompts.bank.count, 15)
    XCTAssertEqual(Set(JournalPrompts.bank).count, 15, "no repeats")
    XCTAssertEqual(JournalPrompts.prompt(for: now, calendar: cal), JournalPrompts.prompt(for: day(25, 22), calendar: cal))
    XCTAssertNotEqual(JournalPrompts.prompt(for: now, calendar: cal), JournalPrompts.prompt(for: now, offset: 1, calendar: cal))
  }

  /// QA: the index groups blocks by task once. Scheduling fields must match the per-task scan it replaced.
  func testIndexSchedulingWithManyBlocks() {
    var (d, events) = sample()
    let t = d.tasks[1]
    var past = Block(title: t.title, taskId: t.id, start: day(20, 9), end: day(20, 10)); past.completedAt = day(20, 10)
    let early = Block(title: t.title, taskId: t.id, start: day(27, 9), end: day(27, 10))
    var gone = Block(title: t.title, taskId: t.id, start: day(26, 9), end: day(26, 10)); gone.deletedAt = now
    d.blocks += [past, early, gone]
    let items = SearchIndex.build(data: d, events: events)
    let item = items.first { $0.refId == t.id && $0.kind == .task }
    XCTAssertEqual(item?.scheduled, day(27, 9))
    XCTAssertEqual(item?.isScheduled, true)
    let other = items.first { $0.refId == d.tasks[0].id && $0.kind == .task }
    XCTAssertNil(other?.scheduled)
    XCTAssertEqual(other?.isScheduled, false)
  }

  func testLastTimeShowsTheNoteFromTheResultCard() {
    let goal = UUID()
    var first = FocusSession(title: "Gym session 1", start: day(20, 9), plannedMinutes: 40)
    first.goalId = goal; first.end = day(20, 10); first.note = "Do back next"
    func recall(_ title: String, _ goalId: UUID?, _ f: [TaskFeedback]) -> FeedbackRecall.Recall? {
      FeedbackRecall.recall(title: title, goalId: goalId, feedback: f, sessions: [first])
    }
    // Never rated: the note alone, under the next session's name or another task of the goal.
    XCTAssertEqual(recall("Gym session 2", nil, []), .init(text: "Do back next", rating: nil, date: day(20, 10)))
    XCTAssertEqual(recall("Stretch", goal, [])?.text, "Do back next")
    XCTAssertNil(recall("Stretch", nil, []))
    var fb = TaskFeedback(sessionId: first.id, goalId: goal, title: "Gym session 1", titleKey: "gym session", rating: .workedWell, date: day(20, 10))
    XCTAssertEqual(recall("Gym session 2", nil, [fb])?.text, "Do back next: worked well")
    fb.note = "Good chest"
    XCTAssertEqual(recall("Gym session 2", nil, [fb])?.text, "Do back next · Good chest: worked well")
  }
}

extension SearchTests {
  func testFractionalHourFiltersWithDecimalComma() {
    for hours in ["1,5", "1.5"] {
      let (f, tokens) = SearchQuery.parse("dur:\(hours)h 📚", now: now, calendar: cal)
      XCTAssertEqual(f.minMinutes, 90)
      XCTAssertEqual(f.maxMinutes, 90)
      XCTAssertEqual(f.text, "📚")
      XCTAssertEqual(tokens.count, 1)
    }
  }
}

extension SearchTests {
  func testSavedLeapDayTokenSurvivesCalendarAndLocaleChanges() throws {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = .current
    let leapDay = try XCTUnwrap(gregorian.date(from: DateComponents(year: 2028, month: 2, day: 29)))
    let query = "due:" + DateRange.day(leapDay).token
    for id: Calendar.Identifier in [.gregorian, .buddhist, .japanese, .hebrew] {
      for locale in ["ar_EG", "hi_IN", "de_DE", "ja_JP", "tr_TR"] {
        var calendar = Calendar(identifier: id)
        calendar.timeZone = gregorian.timeZone
        calendar.locale = Locale(identifier: locale)
        let result = SearchQuery.parse(query, now: now, calendar: calendar)
        XCTAssertEqual(result.filter.due, .day(leapDay), "\(id) \(locale)")
      }
    }
  }
}

extension SearchTests {
  func testJournalRunIncludesBothSidesOfAMissingMidnight() throws {
    cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Havana"))
    let entries = (6...10).map { day in
      cal.date(from: DateComponents(year: 2026, month: 3, day: day, hour: 12))!
    }
    XCTAssertEqual(JournalStreak.current(entries, today: entries.last!, calendar: cal), 5)
    XCTAssertEqual(JournalStreak.best(entries, calendar: cal), 5)
  }
}

extension SearchTests {
  func testCombinedDueScheduleDurationAndWorkFilters() {
    let terms = ["type:task", "is:open", "is:scheduled", "has:note", "goal:writ", "on:mon",
                 "dur>=1h", "dur<=1,5h", "due:tomorrow", "energy:energizing", "chapter"]
    for query in [terms, Array(terms.reversed())] {
      XCTAssertEqual(run(query.joined(separator: " ")).map(\.title), ["Draft chapter 3"])
    }
    for extra in ["#admin", "is:done", "is:unscheduled", "has:reminder", "knee"] {
      XCTAssertTrue(run((terms + [extra]).joined(separator: " ")).isEmpty, extra)
    }
  }
}
