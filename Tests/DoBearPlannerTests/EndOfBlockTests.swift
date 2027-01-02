import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

/// One prompt per block end: the "Block ended" panel stays away when the block is ticked, the task is done or a
/// focus session already showed its result card. Also "Start next" and when the weekly review is due.
final class EndOfBlockTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }
    /// Day 1 = Monday 2026-11-02.
    func d(_ day: Int, _ hour: Double = 0) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 11, day: 1 + day))!.addingTimeInterval(hour * 3600)
    }

    func setup() -> (TaskItem, Block) {
        let task = TaskItem(title: "Write intro", estimateMinutes: 60)
        let block = Block(title: task.title, taskId: task.id, start: d(1, 9), end: d(1, 10))
        return (task, block)
    }

    func testPromptsForAnUntouchedBlock() {
        let (task, block) = setup()
        XCTAssertTrue(EndOfBlock.needsPrompt(block: block, task: task, sessions: []))
    }

    func testNoPromptWhenBlockTickedOrTaskDone() {
        var (task, block) = setup()
        block.completedAt = d(1, 10)
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: []))
        block.completedAt = nil
        task.completedAt = d(1, 9.5)
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: []))
    }

    func testNoPromptForHabitsSkippedPartsOrOtherKinds() {
        var (task, block) = setup()
        task.habitId = UUID()
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: []))
        task.habitId = nil
        task.skippedFor = UUID()
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: []))
        task.skippedFor = nil
        block.subtaskId = UUID()
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: []))
        block.subtaskId = nil
        block.kind = .focus
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: []))
        XCTAssertFalse(EndOfBlock.needsPrompt(block: setup().1, task: nil, sessions: []))
    }

    func testNoPromptWhenAFinishedSessionAlreadyAsked() {
        let (task, block) = setup()
        var onBlock = FocusSession(title: task.title, blockId: block.id, taskId: task.id, start: d(1, 9), plannedMinutes: 60)
        onBlock.end = d(1, 9.8)
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: [onBlock]))
        // A free session on the same task during the block also counts.
        var free = FocusSession(title: task.title, taskId: task.id, start: d(1, 9.2), plannedMinutes: 25)
        free.end = d(1, 9.6)
        XCTAssertFalse(EndOfBlock.needsPrompt(block: block, task: task, sessions: [free]))
        // Still running, deleted, or on another day: the prompt stays.
        var running = onBlock
        running.end = nil
        XCTAssertTrue(EndOfBlock.needsPrompt(block: block, task: task, sessions: [running]))
        var deleted = onBlock
        deleted.deletedAt = d(1, 10)
        XCTAssertTrue(EndOfBlock.needsPrompt(block: block, task: task, sessions: [deleted]))
        var earlier = free
        earlier.start = d(0, 9); earlier.end = d(0, 10)
        XCTAssertTrue(EndOfBlock.needsPrompt(block: block, task: task, sessions: [earlier]))
    }

    func testNextBlockSkipsCurrentTickedAndProtected() {
        let current = Block(title: "Now", start: d(1, 9), end: d(1, 10))
        let ticked = Block(title: "Ticked", start: d(1, 10), end: d(1, 11), completedAt: d(1, 11))
        let shield = Block(title: "Shield", kind: .protected, start: d(1, 10), end: d(1, 12))
        let next = Block(title: "Next", start: d(1, 11), end: d(1, 12))
        let tomorrow = Block(title: "Tomorrow", start: d(2, 9), end: d(2, 10))
        let found = EndOfBlock.nextBlock(after: current.id, blocks: [tomorrow, current, ticked, shield, next],
                                         now: d(1, 10), dayEnd: d(2))
        XCTAssertEqual(found?.title, "Next")
        XCTAssertNil(EndOfBlock.nextBlock(after: nil, blocks: [tomorrow], now: d(1, 10), dayEnd: d(2)))
    }

    // MARK: Weekly review

    func testWeeklyReviewDueFromLastWorkdayEvening() {
        let prefs = PlannerPreferences()  // Mon–Fri, 9–18
        // Thursday evening: not yet. Friday 16:00: not yet. Friday 17:00 and the weekend: due.
        XCTAssertFalse(ReviewSchedule.weeklyDue(now: d(4, 20), prefs: prefs, reflections: [], calendar: cal))
        XCTAssertFalse(ReviewSchedule.weeklyDue(now: d(5, 16), prefs: prefs, reflections: [], calendar: cal))
        XCTAssertTrue(ReviewSchedule.weeklyDue(now: d(5, 17), prefs: prefs, reflections: [], calendar: cal))
        XCTAssertTrue(ReviewSchedule.weeklyDue(now: d(7, 10), prefs: prefs, reflections: [], calendar: cal))
        // A new week starts clean.
        XCTAssertFalse(ReviewSchedule.weeklyDue(now: d(8, 20), prefs: prefs, reflections: [], calendar: cal))
    }

    func testWeeklyReviewNotDueOnceSaved() {
        let prefs = PlannerPreferences()
        let saved = Reflection(kind: .weekly, date: d(5, 12))
        XCTAssertFalse(ReviewSchedule.weeklyDue(now: d(6, 10), prefs: prefs, reflections: [saved], calendar: cal))
        let daily = Reflection(kind: .daily, date: d(5, 12))
        XCTAssertTrue(ReviewSchedule.weeklyDue(now: d(6, 10), prefs: prefs, reflections: [daily], calendar: cal))
        // Last week's review doesn't count for this week.
        let old = Reflection(kind: .weekly, date: d(0, 12))
        XCTAssertTrue(ReviewSchedule.weeklyDue(now: d(6, 10), prefs: prefs, reflections: [old], calendar: cal))
    }

    func testWeeklyReviewFollowsWorkDays() {
        var prefs = PlannerPreferences()
        prefs.workDays = [2, 3, 4]  // Mon–Wed
        XCTAssertTrue(ReviewSchedule.weeklyDue(now: d(3, 18), prefs: prefs, reflections: [], calendar: cal))
        XCTAssertFalse(ReviewSchedule.weeklyDue(now: d(2, 18), prefs: prefs, reflections: [], calendar: cal))
    }
}
