import XCTest
import DoBearCore
@testable import DoBearPlanner

/// Product decisions Q2–Q22, as pure planner rules.
final class Decisions1Tests: XCTestCase {
    var cal: Calendar = { var c = Calendar(identifier: .gregorian); c.firstWeekday = 2; c.timeZone = TimeZone(identifier: "UTC")!; return c }()
    /// Monday 23 Nov 2026.
    lazy var monday = cal.date(from: DateComponents(year: 2026, month: 11, day: 23))!
    func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { monday.addingTimeInterval(Double(day * 1440 + hour * 60 + minute) * 60) }

    func prefs(days: Set<Int> = [2, 3, 4, 5, 6], from: Int = 9, to: Int = 17) -> PlannerPreferences {
        PlannerPreferences(workDays: days, hours: WorkHours(startMinute: from * 60, endMinute: to * 60),
                           bufferMinutes: 0, minChunkMinutes: 25, freezeHorizonMinutes: 0)
    }
    func week(_ tasks: [TaskItem], goals: [Goal] = [], blocks: [Block] = [], p: PlannerPreferences? = nil, now: Date? = nil,
              days: Int = 7) -> PlanningInput {
        PlanningInput(interval: DateInterval(start: monday, duration: Double(days) * 86400), now: now ?? at(0, 7), calendar: cal,
                      preferences: p ?? prefs(), tasks: tasks, goals: goals, blocks: blocks)
    }
    func placed(_ r: PlanResult) -> [Block] { r.changeSet.ops.compactMap(\.after).sorted { $0.start < $1.start } }

    // MARK: Q2 Goal block without a task

    func testQ2GoalBlockAsksOnceAndStillCountsHours() {
        let goal = Goal(title: "French")
        let block = Block(title: "French", goalId: goal.id, start: at(0, 9), end: at(0, 10))
        XCTAssertTrue(GoalBlockPrompt.needsTask(block))
        XCTAssertNil(GoalBlockPrompt.due(blocks: [block], now: at(0, 8)), "asks when the block starts, not before")
        XCTAssertEqual(GoalBlockPrompt.due(blocks: [block], now: at(0, 9, 5))?.id, block.id)
        XCTAssertNil(GoalBlockPrompt.due(blocks: [block], now: at(0, 10, 1)))
        // Skip (or no answer): it stays a goal session and counts its hours once done.
        var skipped = GoalBlockPrompt.skip(block, now: at(0, 9, 5))
        XCTAssertFalse(GoalBlockPrompt.needsTask(skipped))
        XCTAssertNil(skipped.taskId)
        skipped.completedAt = at(0, 10)
        XCTAssertEqual(Analytics.goalHours(goal: goal.id, blocks: [skipped], sessions: []), 1, accuracy: 0.001)
        // Pick an existing task: the block takes the task and its title.
        let listening = TaskItem(title: "Listening practice", goalId: goal.id)
        var done = TaskItem(title: "Old lesson", goalId: goal.id); done.completedAt = at(-1, 9)
        let other = TaskItem(title: "Report", goalId: UUID())
        XCTAssertEqual(GoalBlockPrompt.choices(for: block, tasks: [listening, done, other], now: at(0, 9)).map(\.id), [listening.id])
        // Next steps first; one already booked for later comes last.
        let one = Milestone(goalId: goal.id, title: "One", dueDate: at(3, 0), order: 0), two = Milestone(goalId: goal.id, title: "Two", dueDate: at(9, 0), order: 1)
        let second = TaskItem(title: "Second", goalId: goal.id, milestoneId: two.id), first = TaskItem(title: "First", goalId: goal.id, milestoneId: one.id)
        let taken = TaskItem(title: "Taken", goalId: goal.id, milestoneId: one.id)
        let later = Block(title: "Taken", taskId: taken.id, goalId: goal.id, start: at(1, 9), end: at(1, 10))
        XCTAssertEqual(GoalBlockPrompt.choices(for: block, tasks: [taken, second, first], milestones: [two, one], blocks: [block, later], now: at(0, 9)).map(\.title),
                       ["First", "Second", "Taken"])
        let linked = GoalBlockPrompt.link(block, to: listening, now: at(0, 9))
        XCTAssertEqual(linked.taskId, listening.id)
        XCTAssertEqual(linked.title, "Listening practice")
        XCTAssertFalse(GoalBlockPrompt.needsTask(linked))
    }

    // MARK: Q3 Two Top Thing picks

    func testQ3GoalPickAndUrgentPick() {
        let research = Goal(title: "Research", priority: .must)
        let step = TaskItem(title: "Read two papers", goalId: research.id, estimateMinutes: 60, now: at(-5, 9))
        let bill = TaskItem(title: "Pay the bill", estimateMinutes: 15, dueDate: at(-2, 0), now: at(-6, 9))
        let later = TaskItem(title: "Send form", estimateMinutes: 15, dueDate: at(3, 0), now: at(-6, 9))
        let picks = TopThingSuggester.picks(goals: [research], milestones: [], tasks: [step, bill, later],
                                            progress: [research.id: (0.1, 0.4)], today: at(0, 8), freeMinutes: 240, calendar: cal)
        XCTAssertEqual(picks.goal?.taskId, step.id, "the goal step stays the default pick")
        XCTAssertEqual(picks.urgent?.taskId, bill.id, "oldest overdue first")
        XCTAssertTrue(picks.urgent?.reason.hasPrefix("Overdue since") == true)
        // Without anything overdue, the nearest deadline.
        let next = TopThingSuggester.urgent(goals: [research], milestones: [], tasks: [step, later], today: at(0, 8), calendar: cal)
        XCTAssertEqual(next?.taskId, later.id)
        // Nothing dated: no second pick.
        XCTAssertNil(TopThingSuggester.picks(goals: [research], milestones: [], tasks: [step], progress: [:], today: at(0, 8),
                                             freeMinutes: 240, calendar: cal).urgent)
    }

    // MARK: Q4 Protected time keeps its purpose

    func testQ4ProtectedWindowKeepsItsPurpose() {
        let writing = Goal(title: "Writing"), fitness = Goal(title: "Fitness")
        var window = Block(title: "Writing time", kind: .protected, start: at(0, 9), end: at(0, 10))
        window.protectedGoalId = writing.id
        let draft = TaskItem(title: "Draft chapter", goalId: writing.id, estimateMinutes: 60)
        let workout = TaskItem(title: "Workout", goalId: fitness.id, estimateMinutes: 60)
        let blocks = placed(Planner.planWeek(input: week([workout, draft], goals: [writing, fitness], blocks: [window])))
        let d = blocks.first { $0.taskId == draft.id }, w = blocks.first { $0.taskId == workout.id }
        XCTAssertEqual(d?.start, at(0, 9), "the writing task takes the writing window")
        XCTAssertNotNil(w)
        XCTAssertFalse(w.map { $0.start < window.end && $0.end > window.start } ?? true, "exercise stays outside it")
    }

    // MARK: Q5 Not placed

    func testQ5PlanCarriesNotPlacedWork() {
        let big = TaskItem(title: "Report", estimateMinutes: 120, now: at(-2, 9))
        let small = TaskItem(title: "Slides", estimateMinutes: 60, now: at(-1, 9))
        let p = prefs(days: [2], from: 9, to: 11)
        let service = PlannerService(preferences: p, calendar: cal, now: at(0, 7)) { range in
            PlanningInput(interval: range, now: self.at(0, 7), calendar: self.cal, preferences: p, tasks: [big, small])
        }
        let result = service.plan(.week(at(0, 8)), .fill)
        XCTAssertEqual(placed(result).map(\.taskId), [big.id])
        XCTAssertEqual(result.changeSet.notPlaced, [small.id], "work that doesn't fit travels with the plan")
    }

    func testQ5NotPlacedListLeavesWhenBookedOrDone() {
        let a = TaskItem(title: "Booked", estimateMinutes: 30)
        let b = TaskItem(title: "Waiting for time", estimateMinutes: 60)
        var c = TaskItem(title: "Done", estimateMinutes: 30); c.completedAt = at(0, 8)
        let booked = Block(title: "Booked", taskId: a.id, start: at(1, 9), end: at(1, 9, 30))
        let items = NotPlaced.items(parked: [a.id, b.id, c.id, b.id], tasks: [a, b, c], blocks: [booked], now: at(0, 8))
        XCTAssertEqual(items.map(\.id), [b.id])
        XCTAssertEqual(NotPlaced.totalText(items), "1 h not placed")
    }

    func testQ5OutsideWorkHoursNeverChangesWorkHours() {
        let task = TaskItem(title: "Taxes", estimateMinutes: 60)
        var input = week([task], blocks: (0..<5).map { Block(title: "Busy", start: at($0, 9), end: at($0, 17)) })
        input.now = at(0, 8)
        let slots = NotPlaced.outsideHours(task, input: input)
        XCTAssertFalse(slots.isEmpty)
        for s in slots {
            let weekday = cal.component(.weekday, from: s.start)
            let hour = cal.component(.hour, from: s.start)
            XCTAssertTrue(weekday == 1 || weekday == 7 || hour >= 17, "evening or weekend: \(s.start)")
            XCTAssertLessThanOrEqual(s.end, cal.startOfDay(for: s.start).addingTimeInterval(Double(Defaults.eveningEndMinute) * 60 + 1))
        }
        XCTAssertEqual(input.preferences.hours.endMinute, 17 * 60)
        let set = NotPlaced.place(task, at: slots[0], now: input.now)
        XCTAssertEqual(set.ops.first?.after?.taskId, task.id)
    }

    func testQ5NextWeekWarnsWhenLate() throws {
        let due = TaskItem(title: "Essay", estimateMinutes: 60, dueDate: at(4, 0))
        let next = PlanningInput(interval: DateInterval(start: at(7, 0), duration: 7 * 86400), now: at(0, 8), calendar: cal,
                                 preferences: prefs(), tasks: [due])
        let result = try XCTUnwrap(NotPlaced.nextWeek(due, input: next))
        XCTAssertTrue(result.late)
        XCTAssertEqual(result.changeSet.ops.first?.after?.start, at(7, 9), "first free slot next week")
        XCTAssertTrue(result.changeSet.ops.first?.reason.contains("after the deadline") == true)
        let open = TaskItem(title: "Read", estimateMinutes: 60)
        XCTAssertEqual(NotPlaced.nextWeek(open, input: next)?.late, false)
    }

    func testQ5MakeRoomOffersShortenMoveAndDrop() {
        let low = TaskItem(title: "Tidy inbox", estimateMinutes: 120)
        let lowBlock = Block(title: "Tidy inbox", taskId: low.id, start: at(0, 9), end: at(0, 11))
        let task = TaskItem(title: "Client call prep", estimateMinutes: 60)
        let p = prefs(days: [2], from: 9, to: 11)
        let input = PlanningInput(interval: DateInterval(start: monday, duration: 7 * 86400), now: at(0, 7), calendar: cal,
                                  preferences: p, tasks: [low, task], blocks: [lowBlock])
        let next = PlanningInput(interval: DateInterval(start: at(7, 0), duration: 7 * 86400), now: at(0, 7), calendar: cal,
                                 preferences: p, tasks: [low, task], blocks: [lowBlock])
        let options = NotPlaced.makeRoom(for: task, input: input, nextWeek: next)
        XCTAssertEqual(Set(options.map(\.action)), [.shorten, .nextWeek, .drop])
        for o in options {
            XCTAssertTrue(o.changeSet.ops.contains { $0.after?.taskId == task.id }, "\(o.action) places the task")
            XCTAssertTrue(o.changeSet.ops.contains { $0.before?.id == lowBlock.id }, "\(o.action) changes the lower-priority block")
        }
        XCTAssertEqual(options.first { $0.action == .shorten }?.changeSet.ops.first?.after?.minutes, 60)
        // A must goal's work never gives way.
        let must = Goal(title: "Thesis", priority: .must)
        var mustTask = low; mustTask.goalId = must.id
        var guarded = input; guarded.tasks = [mustTask, task]; guarded.goals = [must]
        XCTAssertTrue(NotPlaced.makeRoom(for: task, input: guarded, nextWeek: next).isEmpty)
    }

    // MARK: Q6 Full-week warning above 80%

    func testQ6WarningStrictlyAboveEightyPercent() {
        var p = PlannerPreferences(workDays: [2], hours: WorkHours(startMinute: 540, endMinute: 840))
        p.bufferMinutes = 0
        let input = PlanningInput(interval: DateInterval(start: monday, duration: 7 * 86400), now: at(0, 13, 20), calendar: cal, preferences: p)
        func add(_ a: Int, _ b: Int) -> ChangeSet {
            ChangeSet(source: .rule, title: "Plan", ops: [.init(kind: .add, before: nil, after: Block(title: "Work", start: at(0, 0, a), end: at(0, 0, b)), reason: "")])
        }
        XCTAssertNil(WeeklyCapacity.warning(for: add(540, 780), input: input), "exactly 80% is fine")
        XCTAssertNotNil(WeeklyCapacity.warning(for: add(540, 781), input: input), "just over 80% warns")
    }

    // MARK: Q7 Daily missed-work review

    func testQ7ReviewTiming() {
        let p = prefs()
        let yesterday = at(-1, 0), twoAgo = at(-2, 0)
        func due(_ now: Date, _ through: Date?, auto: Bool = false, missed: Bool = true, earlier: Bool = true) -> Bool {
            MissedWork.isDue(now: now, preferences: p, reviewedThrough: through, auto: auto, hasMissed: missed, missedEarlier: earlier, calendar: cal)
        }
        XCTAssertFalse(due(at(0, 15), yesterday), "not before the end of work hours")
        XCTAssertTrue(due(at(0, 17, 1), yesterday), "at the end of work hours")
        XCTAssertTrue(due(at(0, 10), twoAgo), "next opening after a closed day")
        XCTAssertFalse(due(at(0, 15), nil, earlier: false), "only today's work missed: it waits, with no review yet")
        XCTAssertFalse(due(at(0, 15), twoAgo, earlier: false), "or an old one")
        XCTAssertTrue(due(at(0, 17, 1), nil, earlier: false))
        XCTAssertFalse(due(at(0, 18), at(0, 0)), "once a day")
        XCTAssertFalse(due(at(0, 18), yesterday, auto: true), "automatic replanning replaces the review")
        XCTAssertFalse(due(at(0, 18), yesterday, missed: false))
        XCTAssertEqual(MissedWork.since(reviewedThrough: yesterday, now: at(0, 18), calendar: cal), at(0, 0))
    }

    func testQ7ReviewRowsAndActions() throws {
        let t = TaskItem(title: "Call Robin", estimateMinutes: 60)
        var done = TaskItem(title: "Finished", estimateMinutes: 30); done.completedAt = at(-1, 12)
        let missed = Block(title: "Call Robin", taskId: t.id, start: at(-1, 15), end: at(-1, 16))
        let ticked = Block(title: "Ticked", start: at(-1, 10), end: at(-1, 11), completedAt: at(-1, 11))
        let doneBlock = Block(title: "Finished", taskId: done.id, start: at(-1, 11), end: at(-1, 11, 30))
        var input = week([t, done], blocks: [missed, ticked, doneBlock], now: at(0, 10), days: 14)
        input.interval = DateInterval(start: at(-1, 0), end: at(14, 0))
        let items = MissedWork.items(input: input, since: at(-1, 0))
        XCTAssertEqual(items.map(\.id), [missed.id])
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.suggested?.start, at(0, 10))
        XCTAssertEqual(item.tomorrow?.start, at(1, 9))
        let move = MissedWork.move(missed, to: try XCTUnwrap(item.tomorrow), reason: "Tomorrow", now: input.now)
        XCTAssertEqual(move.ops.first?.after?.duration, 3600)
        XCTAssertEqual(MissedWork.park(missed, now: input.now).ops.first?.kind, .remove)
    }

    func testQ7OneSwitchKeepsOldFields() throws {
        var legacy = AutoApplyPreferences(rolloverUnfinished: true)
        XCTAssertTrue(legacy.replanMissedAutomatically)
        legacy.replanMissedAutomatically = false
        XCTAssertFalse(legacy.rolloverUnfinished)
        XCTAssertFalse(legacy.moveOwnBlocksIntoFreeTime)
        XCTAssertFalse(AutoApplyPreferences().replanMissedAutomatically, "off by default")
        let old = try JSONDecoder().decode(AutoApplyPreferences.self, from: Data(#"{"rolloverUnfinished":false,"moveOwnBlocksIntoFreeTime":true}"#.utf8))
        XCTAssertTrue(old.replanMissedAutomatically)
    }

    // MARK: Q8 Partly finished work

    func testQ8BooksExactlyTheRemainingTime() throws {
        let t = TaskItem(title: "Flexible hour", estimateMinutes: 60)
        let b = Block(title: "Flexible hour", taskId: t.id, start: at(0, 9), end: at(0, 10))
        var s = FocusSession(title: b.title, blockId: b.id, start: at(0, 9), plannedMinutes: 60)
        s.end = at(0, 9, 22)
        var p = prefs()
        p.bufferMinutes = 0
        let input = PlanningInput(interval: p.workDay(for: monday, calendar: cal), now: at(0, 11), calendar: cal, preferences: p,
                                  tasks: [t], blocks: [b], sessions: [s])
        let op = try XCTUnwrap(Planner.replanDay(input: input).changeSet.ops.first { $0.before?.id == b.id })
        XCTAssertEqual(op.after?.duration, 38 * 60, "38 minutes, never rounded to 40")
        XCTAssertEqual(op.after.map { Int($0.start.timeIntervalSinceReferenceDate) % 300 }, 0, "starts stay on the 5-minute grid")
        XCTAssertTrue(op.reason.hasSuffix("22 of 60 min done · 38 min left"), op.reason)
        XCTAssertEqual(op.resizeAllowed, true, "the length stays editable in the review")
        XCTAssertEqual(Planner.exactRemaining(38 * 60 + 10), 38 * 60)
        XCTAssertEqual(Planner.remainingText(planned: 90, left: 70), "20 min of 1 h 30 min done · 1 h 10 min left")
    }

    // MARK: Q9 Splitting

    /// 120-minute task, due Wednesday, and only 70 free minutes each day.
    func splitInput(_ task: TaskItem, auto: Bool = false) -> PlanningInput {
        var p = prefs(from: 9, to: 11)
        p.splitLongTasksAutomatically = auto
        let busy = (0..<5).map { Block(title: "Busy", start: at($0, 10, 10), end: at($0, 11)) }
        return week([task], blocks: busy, p: p)
    }

    func testQ9KeepsWholeAndAsksOnce() {
        let task = TaskItem(title: "Long essay", estimateMinutes: 120, dueDate: at(2, 0))
        let result = Planner.planWeek(input: splitInput(task))
        XCTAssertTrue(placed(result).filter { $0.taskId == task.id }.isEmpty, "never split without asking")
        XCTAssertEqual(result.changeSet.splitQuestions, [task.id])
        XCTAssertTrue(result.infeasible.contains(task.id))
        // Keep whole (remembered on the task): no question again.
        var whole = task; whole.splitChoice = .whole; whole.keepWhole = true
        XCTAssertNil(Planner.planWeek(input: splitInput(whole)).changeSet.splitQuestions)
        // Not placed: left for the Not placed list, no question.
        var parked = task; parked.splitChoice = .notPlaced
        let p = Planner.planWeek(input: splitInput(parked))
        XCTAssertNil(p.changeSet.splitQuestions)
        XCTAssertTrue(p.infeasible.contains(task.id))
    }

    func testQ9SplitAnswerMakesTwoPartsAtMostTwoADay() {
        var task = TaskItem(title: "Long essay", estimateMinutes: 120, dueDate: at(2, 0))
        task.splitChoice = .split
        let parts = placed(Planner.planWeek(input: splitInput(task))).filter { $0.taskId == task.id }
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.reduce(0) { $0 + $1.minutes }, 120)
        XCTAssertTrue(parts.allSatisfy { $0.minutes >= Defaults.minPartMinutes })
        XCTAssertTrue(parts.allSatisfy { $0.end <= at(2, 0) }, "the split meets the deadline")
    }

    func testQ9AutomaticSplittingCapsPartsPerDay() {
        let task = TaskItem(title: "Big job", estimateMinutes: 240, dueDate: at(5, 0))
        let parts = placed(Planner.planWeek(input: splitInput(task, auto: true))).filter { $0.taskId == task.id }
        XCTAssertEqual(parts.reduce(0) { $0 + $1.minutes }, 240)
        let perDay = Dictionary(grouping: parts) { cal.startOfDay(for: $0.start) }.mapValues(\.count)
        XCTAssertTrue(perDay.values.allSatisfy { $0 <= Defaults.maxPartsPerDay })
        XCTAssertFalse(PlannerPreferences().splitLongTasksAutomatically, "off by default")
    }

    // MARK: Q10 / Q13 Learning is off

    func testQ10AndQ13LearningFlagsAreOff() {
        XCTAssertFalse(Defaults.learnEstimates)
        XCTAssertFalse(Defaults.learnFocusHours)
    }

    // MARK: Q11 Habit-style goals are spread

    func testQ11HabitGoalsSpreadEvenWhenFinishingOneThingFirst() {
        let fitness = Goal(title: "Fitness"), thesis = Goal(title: "Thesis")
        let habit = Habit(title: "Workout", goalId: fitness.id, schedule: .timesPerWeek, timesPerWeek: 3)
        let workouts = (0..<3).map { TaskItem(title: "Strength \($0)", goalId: fitness.id, estimateMinutes: 45, now: at(-3, $0)) }
        let writing = (0..<2).map { TaskItem(title: "Write \($0)", goalId: thesis.id, estimateMinutes: 60, now: at(-2, $0)) }
        var p = prefs()
        p.workStyle = .finishFirst
        var input = week(workouts + writing, goals: [fitness, thesis], p: p)
        input.habits = [habit]
        let blocks = placed(Planner.planWeek(input: input))
        let days = Set(blocks.filter { $0.goalId == fitness.id }.map { cal.startOfDay(for: $0.start) })
        XCTAssertEqual(days.count, 3, "three workouts on three different days")
        XCTAssertEqual(SpreadRule.goals(input.goals, tasks: input.tasks, habits: [habit]), [fitness.id])
    }

    // MARK: Q12 Energy is a preference; deadlines win

    func testQ12DeadlineBeatsEnergyPreference() {
        var p = prefs()
        p.deepWorkStartMinute = 14 * 60; p.deepWorkEndMinute = 16 * 60
        p.energyAware = true
        let edit = TaskItem(title: "Hard edit", estimateMinutes: 120, dueDate: at(0, 12), energy: .draining)
        let block = placed(Planner.planWeek(input: week([edit], p: p, now: at(0, 8)))).first { $0.taskId == edit.id }
        XCTAssertNotNil(block)
        XCTAssertLessThanOrEqual(block?.end ?? .distantFuture, at(0, 12), "due at noon beats the afternoon peak")
    }

    // MARK: Q14 Either/or

    func testQ14ChoosesTheAlternativeThatFitsBeforeTheDeadline() {
        let group = UUID()
        var lecture = TaskItem(title: "Watch lecture", estimateMinutes: 240, dueDate: at(0, 12), now: at(-2, 9))
        var chapter = TaskItem(title: "Read chapter", estimateMinutes: 60, dueDate: at(0, 12), now: at(-1, 9))
        lecture.choiceGroupId = group; chapter.choiceGroupId = group
        let result = Planner.planWeek(input: week([lecture, chapter], now: at(0, 8)))
        XCTAssertEqual(placed(result).compactMap(\.taskId), [chapter.id], "only the one that fits before noon gets time")
        XCTAssertEqual(result.changeSet.alternatives, [ChoiceAlternative(chosen: chapter.id, others: [lecture.id])])
        // Both fit: the first in the list wins.
        lecture.estimateMinutes = 60
        let tie = Planner.planWeek(input: week([lecture, chapter], now: at(0, 8)))
        XCTAssertEqual(placed(tie).compactMap(\.taskId), [lecture.id])
        // Swap puts the alternative in the plan instead.
        let swapped = ChoiceSwap.swap(tie.changeSet, chosen: lecture.id, to: chapter, input: week([lecture, chapter], now: at(0, 8)))
        XCTAssertEqual(swapped?.ops.compactMap(\.after?.taskId), [chapter.id])
        XCTAssertEqual(swapped?.alternatives?.first?.chosen, chapter.id)
        XCTAssertEqual(swapped?.alternatives?.first?.others, [lecture.id])
    }

    // MARK: Q15 Measure

    func testQ15MeasureDefaultsByGoalType() {
        XCTAssertEqual(MeasureChoice.suggested(kind: .standard, target: nil, weeklySessions: 0), .hours)
        XCTAssertEqual(MeasureChoice.suggested(kind: .project, target: nil, weeklySessions: 0), .milestones)
        XCTAssertEqual(MeasureChoice.suggested(kind: .standard, target: nil, weeklySessions: 3), .sessions)
        XCTAssertEqual(MeasureChoice.suggested(kind: .standard, target: 12, weeklySessions: 0), .count)
        var g = Goal(title: "Workout")
        MeasureChoice.sessions.apply(to: &g, target: nil, unit: "", weeklyHours: nil, weeklySessions: 3, weeks: 10)
        XCTAssertEqual(g.measure, .count)
        XCTAssertEqual(g.targetValue, 30)
        XCTAssertEqual(g.unit, "sessions")
        MeasureChoice.hours.apply(to: &g, target: nil, unit: "", weeklyHours: 4, weeklySessions: 0, weeks: 10)
        XCTAssertEqual(g.measure, .hours)
        XCTAssertEqual(g.targetHours, 40)
        XCTAssertNil(g.unit)
    }

    // MARK: Q19 Goal at risk

    func recoveryContext() -> (GoalRecovery.Context, Goal, Goal) {
        let spanish = Goal(title: "Spanish", priority: .worth)
        var thesis = Goal(title: "Thesis", priority: .must)
        thesis.progressMeasure = .hours; thesis.targetHours = 20
        thesis.endDate = at(30, 0)
        var optional = TaskItem(title: "Extra reading", goalId: thesis.id, estimateMinutes: 120)
        optional.createdAt = at(-5, 0)
        let short = TaskItem(title: "Tidy notes", goalId: thesis.id, estimateMinutes: 30)
        let dated = TaskItem(title: "Submit draft", goalId: thesis.id, estimateMinutes: 60, dueDate: at(4, 0))
        let milestone = Milestone(goalId: thesis.id, title: "Draft", dueDate: at(10, 0))
        let exam = { () -> Milestone in var m = Milestone(goalId: thesis.id, title: "Viva", dueDate: at(8, 0)); m.isPinned = true; return m }()
        let lesson = Block(title: "Spanish", goalId: spanish.id, start: at(2, 9), end: at(2, 11))
        var tThesis = Trajectory(progressFraction: 0.2, expectedFraction: 0.5, plannedHours: 0, doneHours: 0, status: .offTrack, explanation: "")
        tThesis.status = .offTrack
        let tSpanish = Trajectory(progressFraction: 0.5, expectedFraction: 0.5, plannedHours: 2, doneHours: 0, status: .onPace, explanation: "")
        var input = week([optional, short, dated], goals: [thesis, spanish], blocks: [lesson], now: at(0, 8))
        input.interval = DateInterval(start: at(0, 8), end: at(7, 0))
        let c = GoalRecovery.Context(goal: thesis, goals: [thesis, spanish], trajectories: [thesis.id: tThesis, spanish.id: tSpanish],
                                     milestones: [milestone, exam], input: input)
        return (c, thesis, spanish)
    }

    func testQ19ShowsFullShortfallAndFourOptions() throws {
        let (c, thesis, _) = recoveryContext()
        let short = try XCTUnwrap(GoalRecovery.shortfall(c))
        XCTAssertEqual(short.minutes, 360, "30 points of a 20 h goal")
        XCTAssertEqual(short.text, "6 h short before Friday")
        let options = GoalRecovery.options(c)
        XCTAssertEqual(options.map(\.option), [.addHours, .trim, .moveDate, .borrow])
        // Add hours: free time this week, up to the shortfall, all for this goal.
        let add = options[0].changeSet.ops.compactMap(\.after)
        XCTAssertEqual(add.reduce(0) { $0 + $1.minutes }, 360)
        XCTAssertTrue(add.allSatisfy { $0.goalId == thesis.id && $0.start >= c.now })
        // Trim: only optional tasks (no due date), shortened or dropped.
        let trims = options[1].changeSet.edits ?? []
        XCTAssertFalse(trims.contains { $0.subject == "Submit draft" })
        XCTAssertTrue(trims.contains { $0.kind == .estimate && $0.subject == "Extra reading" })
        XCTAssertTrue(trims.contains { $0.kind == .drop && $0.subject == "Tidy notes" })
        // Move a flexible date: the unpinned milestone, never the viva.
        let move = try XCTUnwrap(options[2].changeSet.edits?.first)
        XCTAssertEqual(move.kind, .milestoneDue)
        XCTAssertEqual(move.subject, "Draft")
        // Borrow: the lower-priority goal's block, with its resulting status.
        XCTAssertEqual(options[3].changeSet.ops.first?.after?.goalId, thesis.id)
        XCTAssertTrue(options[3].summary.hasPrefix("Spanish: On track → "), options[3].summary)
    }

    /// 17 h once filled two whole days, back to back, with nothing on the days after.
    func testQ19AddHoursMakesDaysAPersonCanKeep() throws {
        var (c, thesis, _) = recoveryContext()
        c.goal.targetHours = 100
        c.input.tasks = []
        for (gapShare, all) in [(0.37, true), (0.9, false)] {
            c.trajectories[thesis.id] = Trajectory(progressFraction: 0, expectedFraction: gapShare / 2, plannedHours: 0, doneHours: 0, status: .offTrack, explanation: "")
            let short = try XCTUnwrap(GoalRecovery.shortfall(c))
            let plan = try XCTUnwrap(GoalRecovery.addHours(c, short))
            let added = plan.changeSet.ops.compactMap(\.after)
            let sum = added.reduce(0) { $0 + $1.minutes }
            XCTAssertEqual(sum == short.minutes, all, "\(sum) of \(short.minutes)")
            XCTAssertEqual(plan.summary.hasPrefix(all ? "Adds" : "Fits"), true, plan.summary)
            let live = (added + c.input.blocks).sorted { $0.start < $1.start }
            for (a, b) in zip(live, live.dropFirst()) where c.calendar.isDate(a.start, inSameDayAs: b.start) {
                XCTAssertGreaterThanOrEqual(b.start.timeIntervalSince(a.end), 600, "a break between sessions")
            }
            var input = c.input
            input.preferences.meals = Defaults.meals
            for (_, meal) in input.preferences.protectedMeals(in: input.interval, calendar: c.calendar, events: [], blocks: []) {
                XCTAssertFalse(added.contains { $0.start < meal.end && $0.end > meal.start }, "lunch stays free")
            }
            let days = Dictionary(grouping: live) { c.calendar.startOfDay(for: $0.start) }.mapValues { $0.reduce(0) { $0 + $1.minutes } }
            XCTAssertLessThanOrEqual(days.values.max() ?? 0, WorkPick.longestDay)
            let own = Dictionary(grouping: added) { c.calendar.startOfDay(for: $0.start) }.mapValues { $0.reduce(0) { $0 + $1.minutes } }
            XCTAssertEqual(own.count, 5, "every working day takes a share")
            if all { XCTAssertLessThanOrEqual(own.values.max()! - own.values.min()!, 60) }
        }
    }

    func testRecoveryRechecksFlexibleDatesAtKeep() throws {
        var (context, _, _) = recoveryContext()
        let short = try XCTUnwrap(GoalRecovery.shortfall(context))
        let move = try XCTUnwrap(GoalRecovery.moveDate(context, short)?.changeSet.edits?.first)
        var data = AppData()
        data.goals = context.goals
        data.milestones = context.milestones
        let i = try XCTUnwrap(data.milestones.firstIndex { $0.id == move.milestoneId })
        XCTAssertTrue(move.stillValid(in: data))
        let original = data.milestones[i]
        data.milestones[i].isPinned = true
        _ = move.apply(to: &data)
        XCTAssertEqual(data.milestones[i].dueDate, original.dueDate)
        data.milestones[i] = original
        data.milestones[i].dueDate = at(20, 0)
        XCTAssertFalse(move.stillValid(in: data))

        context.milestones = []
        let extend = try XCTUnwrap(GoalRecovery.moveDate(context, short)?.changeSet.edits?.first)
        XCTAssertTrue(extend.stillValid(in: data))
        data.goals[0].kind = .outcome
        _ = extend.apply(to: &data)
        XCTAssertEqual(data.goals[0].endDate, context.goal.endDate)
        data.goals[0] = context.goal
        data.goals[0].endDate = at(40, 0)
        XCTAssertFalse(extend.stillValid(in: data))
        data.goals[0] = context.goal
        data.goals[0].deletedAt = at(1, 0)
        XCTAssertFalse(extend.stillValid(in: data))
    }

    func testQ19NeverMovesAFixedDate() {
        var (c, _, _) = recoveryContext()
        c.milestones = c.milestones.map { var m = $0; m.isPinned = true; return m }
        c.goal.kind = .outcome
        let short = GoalRecovery.shortfall(c)!
        XCTAssertNil(GoalRecovery.moveDate(c, short), "exam goals and pinned milestones keep their dates")
        var steady = c
        steady.trajectories[c.goal.id]?.status = .onPace
        XCTAssertNil(GoalRecovery.shortfall(steady))
    }

    func testQ19DropEditRemovesTaskAndFutureBlocks() {
        var d = AppData()
        let t = TaskItem(title: "Extra", estimateMinutes: 30)
        d.tasks = [t]
        d.blocks = [Block(title: "Extra", taskId: t.id, start: at(1, 9), end: at(1, 9, 30))]
        var e = EditOp(kind: .drop, subject: "Extra", before: "30 min", after: "Dropped", reason: "")
        e.taskId = t.id
        _ = e.apply(to: &d, now: at(0, 8), calendar: cal)
        XCTAssertNotNil(d.tasks[0].deletedAt)
        XCTAssertNotNil(d.blocks[0].deletedAt)
    }

    // MARK: Q21 Habit entries

    func testQ21ManualEntryReplacesAutomaticValue() {
        var habit = Habit(title: "Walk", target: .minutes, targetValue: 30)
        let day = at(0, 0)
        habit.completions[day] = 10
        XCTAssertEqual(HabitStats.value(habit, on: day, auto: [day: 25]), 10, "the manual 10 replaces the automatic 25")
        habit.completions[day] = nil
        XCTAssertEqual(HabitStats.value(habit, on: day, auto: [day: 25]), 25)
    }

    // MARK: Small fix: durations over an hour

    func testDurationFormat() {
        XCTAssertEqual(TimeFormat.duration(minutes: 365), "6 h 5 min")
        XCTAssertEqual(TimeFormat.duration(minutes: 120), "2 h")
        XCTAssertEqual(TimeFormat.duration(minutes: 45), "45 min")
    }
}
