import Foundation
import XCTest
import DoBearCore
import DoBearPlanner
@testable import DoBearAI

/// Ship checks from a new user's point of view: four people living a week in DoBear through the same entry points
/// the app uses (PlannerService, ChangeSetAcceptance + DataStore.apply, CompletionFlow, store.mutate, undo, nudges).
/// Each journey asserts what the person would notice: blocks inside their hours and never on days off, nothing
/// double-booked, undo restoring exactly, one tick showing everywhere, capped nudges, a sensible Top Thing.
@MainActor
final class ShipCheckJourneyTests: XCTestCase {

    // MARK: - Harness

    /// One user's store on a temp file, their calendar and a clock the test moves forward.
    @MainActor final class Journey {
        let store: DataStore
        var cal: Calendar
        var now: Date
        var events: [ExternalEvent] = []
        let url: URL

        init(tz: String = "Europe/London", firstWeekday: Int = 2, locale: String = "en_GB", now: (Int, Int, Int, Int, Int)) {
            var c = Calendar(identifier: .gregorian)
            c.timeZone = TimeZone(identifier: tz)!
            c.firstWeekday = firstWeekday
            c.locale = Locale(identifier: locale)
            cal = c
            url = FileManager.default.temporaryDirectory.appendingPathComponent("ship-\(UUID().uuidString)/store.json")
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            store = DataStore(fileURL: url, buildTag: nil)
            self.now = c.date(from: DateComponents(year: now.0, month: now.1, day: now.2, hour: now.3, minute: now.4))!
        }
        deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
            cal.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
        }
        func advance(days: Int = 0, to hour: Int, _ minute: Int = 0) {
            let day = cal.date(byAdding: .day, value: days, to: cal.startOfDay(for: now))!
            now = cal.date(bySettingHour: hour, minute: minute, second: 0, of: day)!
        }

        /// The same snapshot AppEnvironment.input builds.
        func input(_ range: DateInterval) -> PlanningInput {
            var p = PlanningInput(interval: range, now: now, calendar: cal, preferences: store.settings.planner,
                                  tasks: store.tasks, goals: store.data.goals, blocks: store.blocks, events: events,
                                  sessions: store.sessions)
            p.milestones = store.data.milestones
            p.habits = store.habits
            return p
        }
        var planner: PlannerService {
            PlannerService(preferences: store.settings.planner, calendar: cal, now: now) { [unowned self] in self.input($0) }
        }
        /// "Keep" on a proposal: conflicts are checked like AppEnvironment.accept, then one undoable apply.
        @discardableResult func keep(_ result: PlanResult) -> ChangeSet {
            let cs = BlockLength.enforce(result.changeSet, tasks: store.data.tasks)
            let verdict = ChangeSetAcceptance.evaluate(cs.ops, source: cs.source, blocks: store.data.blocks, events: events, data: store.data)
            store.apply(cs, only: verdict.acceptedIds)
            return cs
        }
        func goal(_ title: String) -> Goal { store.goals.first { $0.title == title }! }
        func task(_ title: String) -> TaskItem { store.tasks.first { $0.title == title }! }
        func blocks(of taskId: UUID) -> [Block] { store.blocks.filter { $0.taskId == taskId } }
        var season: Season { store.data.seasons.first { !$0.isDeleted }! }

        func trajectory(_ g: Goal) -> Trajectory {
            let week = cal.dateInterval(of: .weekOfYear, for: now)!
            return Analytics.trajectory(goal: g, season: season, milestones: store.milestones, blocks: store.blocks, week: week,
                                        today: now, calendar: cal, sessions: store.sessions, tasks: store.tasks,
                                        restDays: store.settings.planner.restDays ?? [], log: store.data.goalLogList)
        }
    }

    /// What a user sees on their calendar: every planned work block on a work day that isn't a rest day, inside work
    /// hours, and no two work blocks (or a work block and an event or hold) at the same time.
    func assertCalendarMakesSense(_ j: Journey, since: Date, file: StaticString = #filePath, line: UInt = #line) {
        let p = j.store.settings.planner
        let work = j.store.blocks.filter { [.task, .routine].contains($0.kind) && $0.completedAt == nil && $0.start >= since }
        for b in work {
            let day = p.anchorDay(containing: b.start, calendar: j.cal)
            let window = p.hours.window(on: day, calendar: j.cal)
            XCTAssertTrue(p.workDays.contains(j.cal.component(.weekday, from: day)), "\(b.title) on a day off (\(b.start))", file: file, line: line)
            XCTAssertFalse((p.restDays ?? []).contains(j.cal.startOfDay(for: day)), "\(b.title) on a rest day", file: file, line: line)
            XCTAssertTrue(b.start >= window.start && b.end <= window.end, "\(b.title) outside work hours: \(b.start)–\(b.end)", file: file, line: line)
        }
        var busy = j.store.blocks.filter { [.task, .routine, .focus, .hold].contains($0.kind) && $0.start >= since }
            .map { ($0.title, DateInterval(start: $0.start, end: $0.end)) }
        busy += j.events.filter { !$0.isAllDay }.map { ($0.title, DateInterval(start: $0.start, end: $0.end)) }
        busy.sort { $0.1.start < $1.1.start }
        for (a, b) in zip(busy, busy.dropFirst()) {
            XCTAssertLessThanOrEqual(a.1.end, b.1.start, "double-booked: \(a.0) and \(b.0)", file: file, line: line)
        }
    }

    // MARK: - 1. Student with two exams

    func testStudentWithTwoExams() throws {
        let j = Journey(now: (2027, 1, 11, 8, 0))   // Monday 11 Jan 2027, 08:00
        let s = j.store
        let season = Season(title: "Spring term", start: j.date(2027, 1, 4), end: j.date(2027, 3, 29))
        var stats = Goal(seasonId: season.id, title: "Statistics exam", now: j.now)
        stats.kind = .outcome; stats.targetText = "70%"; stats.weeklyHours = 6
        var bio = Goal(seasonId: season.id, title: "Biology exam", priority: .worth, now: j.now)
        bio.kind = .outcome; bio.targetText = "B"; bio.weeklyHours = 4
        var statsExam = Milestone(goalId: stats.id, title: "Statistics paper", dueDate: j.date(2027, 1, 22, 9), isPinned: true, now: j.now)
        statsExam.weight = 0
        let bioExam = Milestone(goalId: bio.id, title: "Biology paper", dueDate: j.date(2027, 1, 29, 9), isPinned: true, now: j.now)
        var topics: [Milestone] = []
        for (i, (t, c)) in [("Probability", 2), ("Regression", 3), ("Hypothesis tests", 4)].enumerated() {
            var m = Milestone(goalId: stats.id, title: t, order: i + 1, now: j.now); m.confidence = c; topics.append(m)
        }
        for (i, t) in ["Cells", "Genetics"].enumerated() { topics.append(Milestone(goalId: bio.id, title: t, order: i + 1, now: j.now)) }
        s.mutate(undoable: false) { d in
            d.settings.onboardingCompleted = true
            d.seasons = [season]; d.goals = [stats, bio]; d.milestones = [statsExam, bioExam] + topics
        }

        // Plan revision: drafts for the statistics exam, weakest topic first, a past paper two days out, a light
        // review the day before, nothing on exam day.
        let drafts = RevisionPlanner.propose(goal: stats, milestones: s.milestones, tasks: s.tasks, sessions: s.sessions, now: j.now, calendar: j.cal)
        XCTAssertFalse(drafts.isEmpty)
        let examDay = j.cal.startOfDay(for: statsExam.dueDate!)
        XCTAssertFalse(drafts.contains { j.cal.isDate($0.due, inSameDayAs: examDay) }, "nothing is due on exam day")
        XCTAssertEqual(drafts.first { $0.title.hasPrefix("Past paper") }.map { j.cal.startOfDay(for: $0.due) }, j.cal.date(byAdding: .day, value: -2, to: examDay))
        XCTAssertEqual(drafts.first { $0.title.hasPrefix("Final review") }?.minutes, 45)
        let perTopic = Dictionary(grouping: drafts.compactMap(\.milestoneId), by: { $0 }).mapValues(\.count)
        XCTAssertGreaterThanOrEqual(perTopic[topics[0].id] ?? 0, perTopic[topics[2].id] ?? 0, "the weakest topic gets at least as many sessions")
        let revision = RevisionPlanner.tasks(drafts, goal: stats, now: j.now)
        s.mutate { $0.tasks += revision }
        s.mutate { $0.tasks.append(TaskItem(title: "Read Genetics chapter", goalId: bio.id, milestoneId: topics[4].id, estimateMinutes: 60, dueDate: j.date(2027, 1, 27), now: j.now)) }

        // Plan the week.
        let before = s.data.blocks
        j.keep(j.planner.plan(.week(j.now), .fill))
        XCTAssertGreaterThan(s.blocks.count, before.count, "the week plan books revision")
        assertCalendarMakesSense(j, since: j.now)
        // No revision block on or after exam day.
        for b in s.blocks where b.goalId == stats.id && b.kind == .task {
            XCTAssertLessThan(b.start, examDay, "\(b.title) is planned on or after the exam")
        }
        // Undo restores exactly.
        s.undo()
        XCTAssertEqual(s.data.blocks, before, "undo after Keep restores the calendar exactly")
        s.redo()
        XCTAssertGreaterThan(s.blocks.count, before.count)

        // Monday: finish the first revision block from the calendar. The task, its list row and the topic all agree.
        let first = s.blocks.filter { $0.kind == .task && $0.goalId == stats.id }.min { $0.start < $1.start }!
        j.now = first.end
        s.mutate { CompletionFlow.setBlockDone(first.id, done: true, in: &$0, now: j.now) }
        let task = s.task(first.taskId)!
        XCTAssertTrue(task.isDone, "ticking the block ticks the task")
        XCTAssertTrue(j.blocks(of: task.id).allSatisfy { $0.completedAt != nil || $0.start > j.now }, "every past block of the task shows done")
        XCTAssertFalse(SearchIndex.search("is:open", items: SearchIndex.build(data: s.data, events: []), goals: s.goals, now: j.now, calendar: j.cal)
            .contains { $0.refId == task.id }, "search no longer lists the done task as open")

        // Scores: two mocks in 30 days replace readiness for status.
        s.mutate { d in
            d.goalLog = [GoalLogEntry.score("50/90", goalId: stats.id, date: j.date(2027, 1, 12), now: j.now)!,
                         GoalLogEntry.score("81%", goalId: stats.id, date: j.date(2027, 1, 14), now: j.now)!]
        }
        j.advance(days: 4, to: 10)   // Friday 15 Jan
        let t = j.trajectory(s.goal(stats.id)!)
        XCTAssertEqual(Readiness.mockAverage(goal: stats.id, log: s.data.goalLogList, now: j.now) ?? 0, (50.0 / 90 * 100 + 81) / 2, accuracy: 0.1)
        XCTAssertNotEqual(t.status, .notStarted, "with two scores the exam goal has a real status")
        XCTAssertFalse(t.explanation.isEmpty)

        // After the exam, the planner never books statistics revision again.
        j.advance(days: 8, to: 10)   // Saturday 23 Jan, after the paper
        XCTAssertTrue(OutcomeTimeline.blocksPlanning(goal: s.goal(stats.id)!, milestones: s.milestones, now: j.now, calendar: j.cal))
        let late = j.planner.plan(.week(j.now), .fill).changeSet.ops.compactMap(\.after).filter { $0.goalId == stats.id }
        XCTAssertTrue(late.isEmpty, "no statistics revision after the exam")
    }

    // MARK: - 2. Freelancer: a missed day and Replan

    func testFreelancerMissesADayAndReplans() throws {
        let j = Journey(now: (2027, 2, 1, 8, 30))   // Monday 1 Feb 2027
        let s = j.store
        let season = Season(title: "Q1", start: j.date(2027, 1, 4), end: j.date(2027, 3, 29))
        var client = Goal(seasonId: season.id, title: "Bakery redesign", now: j.now)
        client.kind = .project; client.weeklyHours = 10; client.targetHours = 40
        var site = Goal(seasonId: season.id, title: "Portfolio site", priority: .worth, now: j.now)
        site.kind = .project; site.weeklyHours = 3
        let tasks = [
            TaskItem(title: "Wireframes", goalId: client.id, estimateMinutes: 120, dueDate: j.date(2027, 2, 3), now: j.now),
            TaskItem(title: "Style guide", goalId: client.id, estimateMinutes: 90, dueDate: j.date(2027, 2, 4), now: j.now),
            TaskItem(title: "Client call notes", goalId: client.id, estimateMinutes: 30, dueDate: j.date(2027, 2, 2), now: j.now),
            TaskItem(title: "Case study draft", goalId: site.id, estimateMinutes: 60, now: j.now),
            TaskItem(title: "Invoice January", estimateMinutes: 20, dueDate: j.date(2027, 2, 2), now: j.now),
        ]
        j.events = [ExternalEvent(id: "e1", calendarId: "work", calendarTitle: "Work", title: "Stand-up", start: j.date(2027, 2, 2, 10),
                                  end: j.date(2027, 2, 2, 10, 30), isAllDay: false, isPrivate: false)]
        s.mutate(undoable: false) { d in
            d.settings.onboardingCompleted = true
            d.seasons = [season]; d.goals = [client, site]; d.tasks = tasks
        }
        j.keep(j.planner.plan(.week(j.now), .fill))
        assertCalendarMakesSense(j, since: j.now)
        XCTAssertTrue(s.tasks.allSatisfy { !j.blocks(of: $0.id).isEmpty }, "every task got a slot this week")
        for t in s.tasks where t.dueDate != nil {
            let due = j.cal.dateInterval(of: .day, for: t.dueDate!)!.end
            XCTAssertTrue(j.blocks(of: t.id).allSatisfy { $0.end <= due }, "\(t.title) is planned before it's due")
        }

        // Top Thing: with nothing picked, the suggestion is a task the user can do today, from a Core goal or due soon.
        let suggestion = TopThingSuggester.suggest(goals: s.goals, milestones: s.milestones, tasks: s.tasks,
                                                   progress: [client.id: (0, 0.1), site.id: (0, 0)], today: j.now, freeMinutes: 480,
                                                   calendar: j.cal, blocks: s.blocks)
        let pick = suggestion.flatMap { s.task($0.taskId) }
        XCTAssertNotNil(pick)
        XCTAssertTrue(pick?.goalId == client.id || pick?.dueDate != nil, "Top Thing comes from the Core goal or a dated task: \(pick?.title ?? "-")")

        // Tuesday is lost: nothing gets ticked. Wednesday 09:00, Replan.
        j.advance(days: 2, to: 9)
        let missed = s.blocks.filter { $0.kind == .task && $0.end <= j.now && $0.completedAt == nil }
        XCTAssertFalse(missed.isEmpty, "some blocks were missed")
        let beforeReplan = s.data.blocks
        let replan = j.planner.plan(.today, .replan)
        XCTAssertFalse(replan.changeSet.isEmpty, "Replan proposes moves for the missed day")
        j.keep(replan)
        for b in missed {
            let now = s.block(b.id)
            XCTAssertTrue(now == nil || now!.start >= j.now || s.task(b.taskId)?.isDone == true, "\(b.title) moved out of the past")
        }
        assertCalendarMakesSense(j, since: j.now)
        let moved = s.blocks.filter { ($0.moveCount ?? 0) > 0 }
        XCTAssertFalse(moved.isEmpty)
        s.undo()
        XCTAssertEqual(s.data.blocks, beforeReplan, "undoing Replan puts every block back")
        s.redo()

        // Nudges for the missed day: sensible kinds, no duplicates, the daily cap holds.
        let nudges = NudgeRules.evaluate(NudgeContext(data: s.data, events: j.events, now: j.now, calendar: j.cal))
        XCTAssertEqual(Set(nudges.map(\.id)).count, nudges.count, "no nudge appears twice")
        for n in nudges {
            XCTAssertFalse(n.title.isEmpty); XCTAssertFalse(n.detail.isEmpty)
            XCTAssertFalse(n.title.contains("nil") || n.detail.contains("nil") || n.detail.contains("Optional("), "dev text in a nudge: \(n.detail)")
            if let slot = n.slot {
                let day = s.settings.planner.anchorDay(containing: slot.start, calendar: j.cal)
                let window = s.settings.planner.hours.window(on: day, calendar: j.cal)
                XCTAssertTrue(slot.start >= window.start && slot.end <= window.end, "a nudge offers a slot outside work hours: \(n.detail)")
            }
        }
        var ledger = NudgeLedger()
        let settings = ProactiveSettings()
        var shown = 0
        for hour in [9, 11, 13, 15, 17] {
            j.advance(to: hour)
            let many = NudgeRules.evaluate(NudgeContext(data: s.data, events: j.events, now: j.now, calendar: j.cal))
            shown += ledger.admit(many, settings: settings, now: j.now, calendar: j.cal).fresh.count
        }
        XCTAssertLessThanOrEqual(shown, settings.maxPerDay, "at most \(settings.maxPerDay) new nudges a day")
    }

    // MARK: - 3. Fitness and sleep

    func testFitnessHabitAndSleepKeepUp() throws {
        let j = Journey(now: (2027, 3, 1, 7, 0))   // Monday 1 Mar 2027
        let s = j.store
        let season = Season(title: "Spring", start: j.date(2027, 3, 1), end: j.date(2027, 5, 24))
        var sleep = Goal(seasonId: season.id, title: "Sleep 7–8 hours", now: j.now)
        sleep.kind = .keepUp; sleep.bandMin = 7; sleep.bandMax = 8; sleep.unit = "h"
        var gym = Habit(title: "Gym", schedule: .timesPerWeek, timesPerWeek: 3, now: j.now)
        gym.durationMinutes = 45
        var stretch = Habit(title: "Stretch", schedule: .daily, now: j.now)
        stretch.durationMinutes = 10
        s.mutate(undoable: false) { d in
            d.settings.onboardingCompleted = true
            d.seasons = [season]; d.goals = [sleep]; d.habits = [gym, stretch]
        }
        // Habit tasks for the week, then the planner places them.
        let habitTasks = HabitTasks.plan(habits: s.habits, tasks: s.tasks, today: j.now, calendar: j.cal, now: j.now,
                                         restDays: s.settings.planner.restDays)
        XCTAssertEqual(habitTasks.filter { $0.habitId == gym.id }.count, 3, "three gym sessions this week")
        XCTAssertEqual(habitTasks.filter { $0.habitId == stretch.id }.count, 1, "one stretch for today")
        s.mutate { $0.tasks += habitTasks }
        XCTAssertTrue(HabitTasks.plan(habits: s.habits, tasks: s.tasks, today: j.now, calendar: j.cal, now: j.now).isEmpty,
                      "running it again never duplicates")
        j.keep(j.planner.plan(.week(j.now), .fill))
        assertCalendarMakesSense(j, since: j.now)
        let gymDays = Set(s.blocks.filter { b in s.task(b.taskId)?.habitId == gym.id }.map { j.cal.startOfDay(for: $0.start) })
        XCTAssertEqual(gymDays.count, s.blocks.filter { b in s.task(b.taskId)?.habitId == gym.id }.count, "at most one gym block a day")

        // Sleep check-ins: in range → on track; two misses in a row → at risk.
        func checkIn(_ v: Double, _ day: Int) {
            s.mutate { $0.goalLogList.append(GoalLogEntry(goalId: sleep.id, kind: .checkIn, date: j.date(2027, 3, day, 8), value: v, now: j.now)) }
        }
        checkIn(7.5, 1)
        XCTAssertEqual(j.trajectory(s.goal(sleep.id)!).status, .onPace)
        j.advance(days: 7, to: 8); checkIn(6.2, 8)
        XCTAssertEqual(j.trajectory(s.goal(sleep.id)!).status, .behind, "one miss = behind")
        j.advance(days: 7, to: 8); checkIn(6.0, 15)
        XCTAssertEqual(j.trajectory(s.goal(sleep.id)!).status, .offTrack, "two misses in a row = at risk")

        // No check-in for a week: one ask on Today, and never more than two asks a day.
        j.advance(days: 8, to: 9)
        let asks = GoalAsks.today(data: s.data, seasonID: season.id, now: j.now, calendar: j.cal)
        XCTAssertTrue(asks.contains { $0.kind == .checkIn }, "a keep-up goal with no check-in for 7 days asks for one")
        XCTAssertLessThanOrEqual(asks.count, GoalAsks.dailyCap)

        // Missed stretch yesterday → "Stretch is due today" (and the copy reads as a person would say it).
        let nudges = NudgeRules.evaluate(NudgeContext(data: s.data, now: j.now, calendar: j.cal))
        let habitNudge = nudges.first { $0.kind == .missedHabit && $0.habitID == stretch.id }
        XCTAssertEqual(habitNudge?.title, "Stretch is due today")
    }

    // MARK: - 4. Day job and an evening side project

    func testNineToFiveWithEveningSideProject() throws {
        let j = Journey(tz: "America/New_York", firstWeekday: 1, locale: "en_US", now: (2027, 4, 5, 17, 0))   // Monday
        let s = j.store
        let season = Season(title: "Side project", start: j.date(2027, 4, 5), end: j.date(2027, 6, 28))
        var app = Goal(seasonId: season.id, title: "Launch the recipe app", now: j.now)
        app.weeklyHours = 6
        let tasks = ["Set up the database", "Login screen", "Recipe list", "Write the landing page"].map {
            TaskItem(title: $0, goalId: app.id, estimateMinutes: 60, now: j.now)
        }
        s.mutate(undoable: false) { d in
            d.settings.onboardingCompleted = true
            d.settings.planner.hours = WorkHours(startMinute: 18 * 60, endMinute: 22 * 60)
            d.settings.planner.workDays = [2, 3, 4, 5, 6]
            d.seasons = [season]; d.goals = [app]; d.tasks = tasks
        }
        // A protected window every Tuesday and Thursday 19:00–21:00 for the side project.
        var rule = ProtectedRule(weekdays: [3, 5], startMinute: 19 * 60, endMinute: 21 * 60, startDay: j.date(2027, 4, 5), now: j.now)
        rule.protectedGoalId = app.id
        s.mutate { d in
            d.protectedRules = [rule]
            ProtectedWindows.sync(&d, now: j.now, calendar: j.cal)
        }
        let windows = s.blocks.filter { $0.kind == .protected && $0.start < j.date(2027, 4, 12) }
        XCTAssertEqual(windows.count, 2, "two protected evenings this week")
        XCTAssertTrue(windows.allSatisfy { j.cal.component(.hour, from: $0.start) == 19 })

        // A hold on Wednesday 19:00–20:00 while a friend confirms.
        let hold = HoldRules.make(DateInterval(start: j.date(2027, 4, 7, 19), duration: 3600), note: "Dinner with Robin", now: j.now)
        j.store.apply(ChangeSet(source: .user, title: "Hold time", ops: [ChangeOp(kind: .add, before: nil, after: hold, reason: "Hold time")]))
        XCTAssertEqual(s.block(hold.id)?.title, "Hold: Dinner with Robin")
        XCTAssertEqual(HoldRules.message(start: hold.start, end: hold.end, calendar: j.cal, locale: Locale(identifier: "en_US")),
                       "Does Wednesday, April 7 from 7:00 to 8:00 PM EDT work for you?")

        j.keep(j.planner.plan(.week(j.now), .fill))
        assertCalendarMakesSense(j, since: j.now)
        let work = s.blocks.filter { $0.kind == .task }
        XCTAssertFalse(work.isEmpty)
        XCTAssertTrue(work.allSatisfy { !$0.start.isBetween(hold.start, hold.end) && !hold.start.isBetween($0.start, $0.end) }, "nothing lands on the hold")
        let inWindows = work.filter { b in windows.contains { $0.start <= b.start && b.end <= $0.end } }
        XCTAssertFalse(inWindows.isEmpty, "the protected evenings get side-project work")

        // They said yes: the hold becomes an event (the app removes the hold block in one undo step).
        let beforeYes = s.data.blocks
        s.mutate { d in
            let i = d.blocks.firstIndex { $0.id == hold.id }!
            d.blocks[i].deletedAt = j.now; d.blocks[i].updatedAt = j.now
        }
        XCTAssertNil(s.block(hold.id))
        s.undo()
        XCTAssertEqual(s.data.blocks, beforeYes, "undo brings the hold back exactly")
        // They said no: the time is free again.
        s.apply(ChangeSet(source: .user, title: "Hold released", ops: [ChangeOp(kind: .remove, before: s.block(hold.id), after: nil, reason: "Hold released")]))
        XCTAssertNil(s.block(hold.id))
        // Reminder: once, a day after it was made or two hours before it starts.
        var reminded = hold
        XCTAssertFalse(HoldRules.reminderDue(reminded, now: j.now.addingTimeInterval(1800)))
        XCTAssertTrue(HoldRules.reminderDue(reminded, now: j.now.addingTimeInterval(86_400)))
        reminded.holdRemindedAt = j.now
        XCTAssertFalse(HoldRules.reminderDue(reminded, now: j.now.addingTimeInterval(90_000)), "the reminder goes once")

        // Deleting a task drops its open blocks; undo restores task and blocks exactly.
        let victim = s.tasks.first { !j.blocks(of: $0.id).isEmpty }!
        let snapshot = (s.data.tasks, s.data.blocks)
        s.mutate { d in
            let i = d.tasks.firstIndex { $0.id == victim.id }!
            d.tasks[i].deletedAt = Date(); d.tasks[i].updatedAt = Date()
        }
        XCTAssertTrue(j.blocks(of: victim.id).isEmpty, "a deleted task's planned blocks leave the calendar")
        s.undo()
        XCTAssertEqual(s.data.tasks, snapshot.0); XCTAssertEqual(s.data.blocks, snapshot.1)
    }

    // MARK: - Today's "Review the plan" card

    /// An untouched goal never asks for review based on elapsed time alone.
    /// Once a planned block has passed, pace determines whether to ask.
    func testReviewThePlanOnlyForBehindGoals() {
        let j = Journey(now: (2027, 1, 5, 10, 0))
        let season = Season(title: "S", start: j.date(2027, 1, 4), end: j.date(2027, 3, 29))
        let g = Goal(seasonId: season.id, title: "Run a 10k", now: j.now)
        let m = Milestone(goalId: g.id, title: "First 5k", now: j.now)
        j.store.mutate(undoable: false) { d in d.seasons = [season]; d.goals = [g]; d.milestones = [m] }
        let dayOne = j.trajectory(g)
        XCTAssertLessThan(dayOne.progressFraction, dayOne.expectedFraction)
        XCTAssertNil(Trajectory.needingReview([(g.id, dayOne)]), "no nag on day one (\(dayOne.label))")
        j.advance(days: 35, to: 10)
        XCTAssertEqual(j.trajectory(g).status, .notStarted)
        j.store.upsert(Block(title: "Run", goalId: g.id, start: season.start, end: season.start.addingTimeInterval(1800)), in: \.blocks)
        let later = j.trajectory(g)
        XCTAssertTrue([.behind, .offTrack].contains(later.status))
        XCTAssertEqual(Trajectory.needingReview([(g.id, dayOne), (g.id, later)])?.1.status, later.status)
    }

    // MARK: - First run

    func testFirstRunDefaultsInOtherRegions() {
        func cal(_ id: String, _ tz: String) -> Calendar {
            var c = Calendar(identifier: .gregorian); c.locale = Locale(identifier: id); c.timeZone = TimeZone(identifier: tz)!; return c
        }
        XCTAssertEqual(Defaults.workDays(calendar: cal("en_GB", "Europe/London")), [2, 3, 4, 5, 6])
        XCTAssertEqual(Defaults.workDays(calendar: cal("ar_AE", "Asia/Dubai")), [2, 3, 4, 5, 6], "UAE moved to a Sat–Sun weekend")
        XCTAssertEqual(Defaults.workDays(calendar: cal("he_IL", "Asia/Jerusalem")), [1, 2, 3, 4, 5], "Israel: Sunday–Thursday")
        let s = AppSettings()
        XCTAssertFalse(s.ai.enabled, "AI is off until the user picks a coach")
        XCTAssertTrue(s.userName.isEmpty)
        XCTAssertEqual(s.planner.hours.startMinute, Defaults.workStartMinute)
    }

    /// A Sunday–Thursday week with Sunday as the first day: the week plan starts on Sunday and never books Fri/Sat.
    func testSundayToThursdayWeekPlansOnlyWorkDays() {
        let j = Journey(tz: "Asia/Jerusalem", firstWeekday: 1, locale: "he_IL", now: (2027, 1, 10, 8, 0))   // Sunday
        let g = Goal(title: "Thesis chapter", now: j.now)
        j.store.mutate(undoable: false) { d in
            d.settings.planner.workDays = [1, 2, 3, 4, 5]
            d.goals = [g]
            d.tasks = (1...10).map { TaskItem(title: "Section \($0)", goalId: g.id, estimateMinutes: 120, now: j.now) }
        }
        XCTAssertEqual(j.planner.interval(.week(j.now)).start, j.date(2027, 1, 10))
        j.keep(j.planner.plan(.week(j.now), .fill))
        XCTAssertFalse(j.store.blocks.isEmpty)
        assertCalendarMakesSense(j, since: j.now)
        XCTAssertTrue(j.store.blocks.allSatisfy { ![6, 7].contains(j.cal.component(.weekday, from: $0.start)) })
    }

    /// Far time zone (UTC+13): the hold question and the day a block lands on are the user's own.
    func testFarTimeZone() {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Pacific/Auckland")!
        let start = c.date(from: DateComponents(year: 2027, month: 1, day: 12, hour: 14))!
        let text = HoldRules.message(start: start, end: start.addingTimeInterval(5400), calendar: c, locale: Locale(identifier: "en_NZ"))
        XCTAssertTrue(text.hasPrefix("Does Tuesday"), text)
        XCTAssertTrue(text.contains("NZDT") || text.contains("GMT+13"), text)
        let j = Journey(tz: "Pacific/Auckland", locale: "en_NZ", now: (2027, 1, 11, 8, 0))
        j.store.mutate(undoable: false) { d in d.tasks = [TaskItem(title: "Report", estimateMinutes: 60, now: j.now)] }
        j.keep(j.planner.plan(.today, .fill))
        assertCalendarMakesSense(j, since: j.now)
        let b = j.store.blocks.first
        XCTAssertNotNil(b)
        XCTAssertEqual(b.map { j.cal.component(.day, from: $0.start) }, 11, "planned on the user's own Monday")
    }

    // MARK: - Robustness

    /// The DST week (UK clocks go forward 28 Mar 2027): blocks keep wall-clock work hours on both sides.
    func testDSTWeekKeepsWorkHours() {
        let j = Journey(now: (2027, 3, 26, 8, 0))   // Friday before the change
        j.store.mutate(undoable: false) { d in
            d.settings.planner.workDays = Set(1...7)
            d.tasks = (1...12).map { TaskItem(title: "Piece \($0)", estimateMinutes: 90, now: j.now) }
        }
        j.keep(j.planner.plan(.range(DateInterval(start: j.now, end: j.date(2027, 3, 31))), .fill))
        assertCalendarMakesSense(j, since: j.now)
        XCTAssertTrue(j.store.blocks.contains { j.cal.isDate($0.start, inSameDayAs: j.date(2027, 3, 29)) }, "the Monday after the change is used")
    }

    /// Hours that run past midnight (20:00–02:00): a block at 01:00 belongs to the evening before, and nothing
    /// is planned in the dead hours.
    func testOvernightHours() {
        let j = Journey(now: (2027, 2, 1, 19, 0))
        j.store.mutate(undoable: false) { d in
            d.settings.planner.hours = WorkHours(startMinute: 20 * 60, endMinute: 2 * 60)
            d.settings.planner.workDays = Set(1...7)
            d.tasks = (1...6).map { TaskItem(title: "Night \($0)", estimateMinutes: 90, now: j.now) }
        }
        j.keep(j.planner.plan(.week(j.now), .fill))
        XCTAssertFalse(j.store.blocks.isEmpty)
        assertCalendarMakesSense(j, since: j.now)
        for b in j.store.blocks {
            let h = j.cal.component(.hour, from: b.start)
            XCTAssertTrue(h >= 20 || h < 2, "\(b.title) at \(h):00")
        }
    }

    /// Long titles, emoji and right-to-left text survive planning, search and a save/reload.
    func testLongTitlesAndEmojiRoundTrip() throws {
        let j = Journey(now: (2027, 2, 1, 8, 0))
        let long = String(repeating: "Prepare the quarterly board presentation with all appendices ", count: 6) + "🚀🔥👩🏽‍💻"
        j.store.mutate { d in d.tasks = [TaskItem(title: long, estimateMinutes: 45, now: j.now), TaskItem(title: "קריאה 📚", estimateMinutes: 30, now: j.now)] }
        j.keep(j.planner.plan(.today, .fill))
        XCTAssertEqual(j.store.blocks.first { $0.taskId == j.task(long).id }?.title, long)
        let hits = SearchIndex.search("👩🏽‍💻", items: SearchIndex.build(data: j.store.data, events: []), goals: [], now: j.now, calendar: j.cal)
        XCTAssertTrue(hits.contains { $0.title == long }, "emoji search finds the task")
        j.store.saveNow()
        let reopened = DataStore(fileURL: j.url, buildTag: nil)
        XCTAssertEqual(Set(reopened.tasks.map(\.title)), [long, "קריאה 📚"])
    }

    /// Deleting a goal with tasks (the goal page's Delete) and undoing restores goal, tasks and blocks together.
    func testDeleteGoalWithTasksAndUndo() {
        let j = Journey(now: (2027, 2, 1, 8, 0))
        let g = Goal(title: "Learn Spanish", now: j.now)
        let m = Milestone(goalId: g.id, title: "A2", now: j.now)
        j.store.mutate(undoable: false) { d in
            d.goals = [g]; d.milestones = [m]
            d.tasks = (1...3).map { TaskItem(title: "Lesson \($0)", goalId: g.id, milestoneId: m.id, estimateMinutes: 30, now: j.now) }
        }
        j.keep(j.planner.plan(.week(j.now), .fill))
        let before = j.store.data
        j.store.mutate { d in
            let t = Date()
            for i in d.goals.indices where d.goals[i].id == g.id { d.goals[i].deletedAt = t }
            for i in d.milestones.indices where d.milestones[i].goalId == g.id { d.milestones[i].deletedAt = t }
            for i in d.tasks.indices where d.tasks[i].goalId == g.id { d.tasks[i].deletedAt = t }
        }
        XCTAssertTrue(j.store.goals.isEmpty)
        XCTAssertTrue(j.store.blocks.filter { $0.goalId == g.id && $0.start > Date() }.isEmpty, "its future blocks leave the calendar")
        j.store.undo()
        XCTAssertEqual(j.store.data.goals, before.goals)
        XCTAssertEqual(j.store.data.tasks, before.tasks)
        XCTAssertEqual(j.store.data.blocks, before.blocks)
        XCTAssertEqual(j.store.data.milestones, before.milestones)
    }

    /// A broken store.json in a temp folder: DoBear keeps a copy, opens in safe mode and never overwrites it.
    func testCorruptStoreIsKeptNotOverwritten() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ship-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.json")
        let broken = Data(#"{"schemaVersion": 3, "goals": [{"title": "half a fi"#.utf8)
        try broken.write(to: url)
        let store = DataStore(fileURL: url, buildTag: nil)
        XCTAssertNotNil(store.safeMode, "a broken file opens in safe mode")
        XCTAssertFalse(store.safeMode?.title.isEmpty ?? true)
        store.mutate { $0.tasks.append(TaskItem(title: "typed in safe mode")) }
        store.saveNow()
        XCTAssertEqual(try Data(contentsOf: url), broken, "the original file is never overwritten")
        if let kept = store.safeMode?.keptFileURL { XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path)) }
    }

    /// An older store (no optional fields, schema 1) opens with its content.
    func testOlderStoreOpensWithItsContent() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ship-old-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("store.json")
        var d = AppData()
        d.schemaVersion = 1
        d.goals = [Goal(title: "Old goal")]
        d.tasks = [TaskItem(title: "Old task", goalId: d.goals[0].id)]
        try JSONEncoder.iso.encode(d).write(to: url)
        let store = DataStore(fileURL: url, buildTag: nil)
        XCTAssertNil(store.safeMode)
        XCTAssertEqual(store.tasks.map(\.title), ["Old task"])
        XCTAssertEqual(store.data.schemaVersion, StoreMigrations.currentSchemaVersion)
    }

    // MARK: - Scale

    /// 2,000 tasks and 300 goals: a week plan, Replan and a search each stay under a second.
    func testPlannerAndSearchAtScale() {
        let j = Journey(now: (2027, 2, 1, 8, 0))
        let goals = (0..<300).map { Goal(title: "Goal \($0)", priority: $0 % 3 == 0 ? .must : .worth, now: j.now) }
        var tasks: [TaskItem] = []
        for i in 0..<2000 {
            var t = TaskItem(title: "Task \(i) for \(goals[i % 300].title)", goalId: goals[i % 300].id, estimateMinutes: [15, 30, 45, 60, 90][i % 5], now: j.now)
            if i % 7 == 0 { t.dueDate = j.date(2027, 2, 1 + i % 20) }
            if i % 4 == 0 { t.completedAt = j.now }
            tasks.append(t)
        }
        var blocks: [Block] = []
        for k in 0..<1500 {
            let start = j.now.addingTimeInterval(Double(-k) * 5400 - 86_400)
            blocks.append(Block(title: "Past \(k)", taskId: tasks[k].id, start: start, end: start.addingTimeInterval(3600), completedAt: k % 2 == 0 ? start : nil))
        }
        j.store.mutate(undoable: false) { d in d.goals = goals; d.tasks = tasks; d.blocks = blocks }
        func time(_ label: String, _ work: () -> Void) -> Double {
            let t = CFAbsoluteTimeGetCurrent(); work(); let s = CFAbsoluteTimeGetCurrent() - t
            print(String(format: "SCALE %@ %.3fs", label, s)); return s
        }
        var plan: PlanResult?
        // Release builds (what users run) plan this week in about 0.45 s; unoptimised test builds take about 4× longer.
        #if DEBUG
        let weekBudget = 3.0
        #else
        let weekBudget = 1.0
        #endif
        XCTAssertLessThan(time("week plan") { plan = j.planner.plan(.week(j.now), .fill) }, weekBudget)
        XCTAssertFalse(plan!.changeSet.isEmpty)
        XCTAssertLessThan(time("keep") { j.keep(plan!) }, 1.0)
        XCTAssertLessThan(time("replan") { _ = j.planner.plan(.today, .replan) }, 1.0)
        var items: [SearchItem] = []
        XCTAssertLessThan(time("search index") { items = SearchIndex.build(data: j.store.data, events: []) }, 1.0)
        XCTAssertLessThan(time("search") { _ = SearchIndex.search("goal 12 is:open", items: items, goals: j.store.goals, now: j.now, calendar: j.cal) }, 1.0)
        XCTAssertLessThan(time("nudges") { _ = NudgeRules.evaluate(NudgeContext(data: j.store.data, now: j.now, calendar: j.cal)) }, 1.0)
        XCTAssertLessThan(time("top thing") {
            _ = TopThingSuggester.suggest(goals: j.store.goals, milestones: [], tasks: j.store.tasks, progress: [:], today: j.now,
                                          freeMinutes: 480, calendar: j.cal, blocks: j.store.blocks)
        }, 1.0)
    }
}

private extension Date {
    func isBetween(_ a: Date, _ b: Date) -> Bool { self >= a && self < b }
}

private extension JSONEncoder {
    static var iso: JSONEncoder { let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; return e }
}
