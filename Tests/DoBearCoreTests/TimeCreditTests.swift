import XCTest
@testable import DoBearCore

/// Round 2 core rule: time-based completion and the time credited to a goal.
final class TimeCreditTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let goal = UUID()

    func task(_ minutes: Int = 120) -> TaskItem { TaskItem(title: "Essay", goalId: goal, estimateMinutes: minutes, now: t0) }
    func block(_ t: TaskItem, start: Date? = nil, minutes: Int = 120) -> Block {
        let s = start ?? t0
        return Block(title: t.title, taskId: t.id, goalId: goal, start: s, end: s.addingTimeInterval(Double(minutes) * 60))
    }
    func focus(_ t: TaskItem, block: Block? = nil, from: Date, minutes: Double, paused: Double = 0) -> FocusSession {
        var s = FocusSession(title: t.title, blockId: block?.id, taskId: block == nil ? t.id : nil, goalId: goal, start: from,
                             plannedMinutes: Int(minutes), now: from)
        s.end = from.addingTimeInterval(minutes * 60 + paused)
        s.pausedSeconds = paused
        return s
    }
    func credit(_ t: TaskItem, _ blocks: [Block], _ sessions: [FocusSession]) -> Double {
        TimeCredit.creditedMinutes(t, blocks: blocks, sessions: sessions)
    }

    // MARK: Table rows

    func testFullTimeCreditsMinutesWithoutCompletion() {
        let t = task(), b = block(t)
        var live = FocusSession(title: t.title, blockId: b.id, start: t0, plannedMinutes: 120)
        live.end = t0.addingTimeInterval(7200)
        XCTAssertEqual(credit(t, [b], [live]), 120, accuracy: 1e-6)
        XCTAssertNil(TimeCredit.recordingFocus(live, task: t, blocks: [b], sessions: [live]))
        var done = t; done.completedAt = t0.addingTimeInterval(7200)
        XCTAssertEqual(credit(done, [b], [live]), 120, accuracy: 1e-6)
    }

    /// Row 1 across sessions: two 1h sessions on a 2h task reach the allocation together.
    func testTimeCreditSumsEarlierSessions() {
        let t = task(), b = block(t)
        let first = focus(t, block: b, from: t0, minutes: 60)
        let live = focus(t, block: b, from: t0.addingTimeInterval(7200), minutes: 60)
        XCTAssertEqual(credit(t, [b], [first, live]), 120)
    }

    /// Row 2: ticked by hand after 1h of a 2h task → 2h credited.
    func testManualTickAfterOneHourCreditsFullTwoHours() {
        var t = task(); let b = block(t)
        let s = focus(t, block: b, from: t0, minutes: 60)
        t.completedAt = t0.addingTimeInterval(3600)
        XCTAssertEqual(credit(t, [b], [s]), 120, accuracy: 1e-6)
        // No focus at all: still the full allocation.
        XCTAssertEqual(credit(t, [b], []), 120, accuracy: 1e-6)
        // No block either: the estimate is the allocation.
        XCTAssertEqual(credit(t, [], []), 120, accuracy: 1e-6)
    }

    /// Row 3: 1h focus of a 2h task → 1h credited, not ticked, 50% recorded, 1h left.
    func testPartialFocusCreditsFocusedTimeAndRecordsProgress() throws {
        let t = task(), b = block(t)
        let s = focus(t, block: b, from: t0, minutes: 60)
        XCTAssertEqual(credit(t, [b], [s]), 60, accuracy: 1e-6)
        let updated = try XCTUnwrap(TimeCredit.recordingFocus(s, task: t, blocks: [b], sessions: [s]))
        XCTAssertFalse(updated.isDone)
        XCTAssertEqual(updated.progress ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertTrue(TaskRules.isPartlyDone(updated))
        XCTAssertEqual(TaskRules.remainingMinutes(updated), 60)
        // Recorded progress and the session are the same time: still 1h, not 2h.
        XCTAssertEqual(credit(updated, [b], [s]), 60, accuracy: 1e-6)
    }

    /// Row 4: no focus, not ticked → nothing credited, nothing recorded.
    func testNoFocusCreditsNothing() {
        let t = task(), b = block(t)
        XCTAssertEqual(credit(t, [b], []), 0)
        let index = TimeCredit.Index(blocks: [b], sessions: [])
        XCTAssertNil(TimeCredit.remainingSeconds(block: b, task: t, index: index), "the whole block moves")
    }

    /// Row 5: "Needs more time" on a done task reopens it, keeps the time done, and only the extra is left.
    func testNeedsMoreTimeReopensAndKeepsCredit() {
        var t = task(); let b = block(t)
        let s = focus(t, block: b, from: t0, minutes: 60)
        t.completedAt = t0.addingTimeInterval(3600); t.status = .done
        let more = TimeCredit.extending(t, by: 60, blocks: [b], sessions: [s])
        XCTAssertFalse(more.isDone)
        XCTAssertEqual(more.status, .open)
        XCTAssertEqual(more.estimateMinutes, 180)
        XCTAssertEqual(TaskRules.remainingMinutes(more), 60)
        XCTAssertEqual(credit(more, [b], [s]), 120, accuracy: 0.01)
        let extra = focus(more, block: b, from: t0.addingTimeInterval(86400), minutes: 60)
        XCTAssertNil(TimeCredit.recordingFocus(extra, task: more, blocks: [b], sessions: [s, extra]))
        // On an open task: allocation grows, done time unchanged.
        let open = TimeCredit.extending(task(), by: 30, blocks: [], sessions: [])
        XCTAssertEqual(open.estimateMinutes, 150); XCTAssertNil(open.progress)
    }

    // MARK: Consistency

    func testNoDoubleCountingAcrossSessionsAndBlocks() {
        let t = task()
        let b1 = block(t, minutes: 60), b2 = block(t, start: t0.addingTimeInterval(86_400), minutes: 60)
        // Two sessions on block 1, one on the task (no block) and the same session stored twice.
        let s1 = focus(t, block: b1, from: t0, minutes: 20)
        let s2 = focus(t, block: b1, from: t0.addingTimeInterval(1800), minutes: 20)
        let s3 = focus(t, from: t0.addingTimeInterval(7200), minutes: 30)
        XCTAssertEqual(credit(t, [b1, b2], [s1, s2, s3, s3]), 70, accuracy: 1e-6)
        // Cancelled and "credited" (not run live) sessions are not focus.
        var cancelled = focus(t, from: t0, minutes: 50); cancelled.deletedAt = t0
        var fake = focus(t, block: b2, from: t0, minutes: 60); fake.credited = true
        XCTAssertEqual(credit(t, [b1, b2], [s1, s2, s3, cancelled, fake]), 70, accuracy: 1e-6)
        // Focus beyond the allocation never credits more than it.
        let long = focus(t, from: t0.addingTimeInterval(9000), minutes: 200)
        XCTAssertEqual(credit(t, [b1, b2], [s1, long]), 120, accuracy: 1e-6)
        // Done: the allocation, whatever the sessions.
        var done = t; done.completedAt = t0
        XCTAssertEqual(credit(done, [b1, b2], [s1, s2, s3, long]), 120, accuracy: 1e-6)
        // Entries add up to the credit.
        let entries = TimeCredit.entries(done, index: .init(blocks: [b1, b2], sessions: [s1, s2, s3]))
        XCTAssertEqual(entries.reduce(0) { $0 + $1.seconds } / 60, 120, accuracy: 1e-6)
    }

    func testPausesAndPomodoroBreaksDontCount() {
        let t = task()
        let s = focus(t, from: t0, minutes: 30, paused: 600)
        XCTAssertEqual(credit(t, [], [s]), 30, accuracy: 1e-6)
    }

    func testRepeatedPartialSessionsAccumulate() throws {
        var t = task()
        let a = focus(t, from: t0, minutes: 30)
        t = try XCTUnwrap(TimeCredit.recordingFocus(a, task: t, blocks: [], sessions: [a]))
        XCTAssertEqual(t.progress ?? 0, 0.25, accuracy: 1e-9)
        let b = focus(t, from: t0.addingTimeInterval(3600), minutes: 30)
        t = try XCTUnwrap(TimeCredit.recordingFocus(b, task: t, blocks: [], sessions: [a, b]))
        XCTAssertEqual(t.progress ?? 0, 0.5, accuracy: 1e-9)
        XCTAssertEqual(credit(t, [], [a, b]), 60, accuracy: 1e-6)
        // A manual "partly done" share on top of focus adds the unfocused part once.
        var manual = task(); manual.progress = 0.5
        let c = focus(manual, from: t0, minutes: 30)
        let after = try XCTUnwrap(TimeCredit.recordingFocus(c, task: manual, blocks: [], sessions: [c]))
        XCTAssertEqual(after.progress ?? 0, 0.75, accuracy: 1e-9)
    }

    func testAllocationUsesStretchedBlockAndPinsEstimate() throws {
        let t = task(15)
        let b = block(t, minutes: 120)  // made on the calendar with the default estimate, then stretched
        XCTAssertEqual(TimeCredit.allocatedMinutes(t, blocks: [b]), 120)
        let s = focus(t, block: b, from: t0, minutes: 30)
        let updated = try XCTUnwrap(TimeCredit.recordingFocus(s, task: t, blocks: [b], sessions: [s]))
        XCTAssertEqual(updated.estimateMinutes, 120)
        XCTAssertEqual(TaskRules.remainingMinutes(updated), 90)
    }

    func testHabitsAndPinnedKeepTheirBehaviour() {
        var habitTask = task(30); habitTask.habitId = UUID()
        let hb = block(habitTask, minutes: 30)
        let s = focus(habitTask, block: hb, from: t0, minutes: 30)
        XCTAssertNil(TimeCredit.recordingFocus(s, task: habitTask, blocks: [hb], sessions: [s]))
    }

    func testOneOfSeveralBlocksKeepsMinutes() {
        let t = task()
        let b1 = block(t, minutes: 60), b2 = block(t, start: t0.addingTimeInterval(86_400), minutes: 60)
        let s = focus(t, block: b1, from: t0, minutes: 60)
        XCTAssertEqual(credit(t, [b1, b2], [s]), 60)
    }

    func testSkippedEitherOrMemberCreditsOnlyFocus() {
        var t = task(); t.completedAt = t0; t.skippedFor = UUID()
        XCTAssertEqual(credit(t, [], []), 0)
        XCTAssertEqual(credit(t, [], [focus(t, from: t0, minutes: 10)]), 10, accuracy: 1e-6)
    }

    // MARK: With Round 2b parts (verification on the current tree)

    /// The table holds with "Done so far" / "Remaining" parts, and banked sessions are never counted twice
    /// (the app re-tags banked sessions to the Done-so-far part in the same mutation, as emulated here).
    func testTableHoldsWithPartsAndNoDoubleCounting() throws {
        let t = task()
        var first = focus(t, from: t0, minutes: 60)
        let split = try XCTUnwrap(TimeCredit.recordingParts(first, task: t, data: AppData()))
        let doneSoFar = try XCTUnwrap(split.subtasks.first { $0.progressRole == .doneSoFar })
        let remaining = try XCTUnwrap(TaskParts.remaining(split))
        XCTAssertFalse(split.isDone)
        XCTAssertEqual(credit(split, [], [first]), 60, accuracy: 1e-6)
        first.subtaskId = doneSoFar.id
        // Second partial session on Remaining (30 of 60): banked, re-tagged, credit 90 — not 120.
        var second = focus(t, from: t0.addingTimeInterval(7200), minutes: 30); second.subtaskId = remaining.id
        var data = AppData(); data.sessions = [first]
        let banked = try XCTUnwrap(TimeCredit.recordingParts(second, task: split, data: data))
        XCTAssertEqual(TaskParts.doneMinutes(banked), 90)
        second.subtaskId = doneSoFar.id
        XCTAssertEqual(credit(banked, [], [first, second]), 90, accuracy: 1e-6)
        let entries = TimeCredit.entries(banked, index: .init(blocks: [], sessions: [first, second]))
        XCTAssertEqual(entries.reduce(0) { $0 + $1.seconds } / 60, 90, accuracy: 1e-6)
        let last = FocusSession(title: t.title, taskId: t.id, start: t0.addingTimeInterval(9000), plannedMinutes: 30)
        var live = last; live.subtaskId = remaining.id
        live.end = live.start.addingTimeInterval(1800)
        XCTAssertEqual(credit(banked, [], [first, second, live]), 120)
        // Ticked by hand instead: the full 2h.
        var ticked = banked; ticked.completedAt = t0.addingTimeInterval(9000)
        XCTAssertEqual(credit(ticked, [], [first, second]), 120, accuracy: 1e-6)
        // Needs more time on the done task: reopens, keeps 2h, 1h left.
        var allDone = ticked
        for i in allDone.subtasks.indices { allDone.subtasks[i].isDone = true }
        let more = TimeCredit.extending(allDone, by: 60, blocks: [], sessions: [first, second])
        XCTAssertFalse(more.isDone)
        XCTAssertEqual(TaskParts.allocatedMinutes(more), 180)
        XCTAssertEqual(TaskParts.schedulingMinutes(more), 60)
        XCTAssertEqual(credit(more, [], [first, second]), 120, accuracy: 1e-6)
    }
}
