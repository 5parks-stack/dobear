import XCTest
import DoBearCore

final class WeeklyReviewTests: XCTestCase {
    func testPins() {
        let goal = Goal(seasonId: UUID(), title: "Study")
        let other = Goal(seasonId: UUID(), title: "Other")
        let open = Milestone(goalId: goal.id, title: "Exam", isPinned: true)
        var dated = Milestone(goalId: goal.id, title: "Quiz", dueDate: Date(), isPinned: true)
        let excluded = [Milestone(goalId: goal.id, title: "Done", isDone: true, isPinned: true),
                        Milestone(goalId: goal.id, title: "Ordinary"),
                        Milestone(goalId: other.id, title: "Other", isPinned: true)]
        func pins() -> [Milestone] {
            WeeklyReview.pins(goals: [goal, other], milestones: excluded + [open, dated], seasonID: goal.seasonId)
        }
        XCTAssertEqual(pins(), [dated, open])
        dated.deletedAt = Date()
        XCTAssertEqual(pins(), [open])
    }

    func testReflection() {
        XCTAssertEqual(WeeklyReview.reflection("Win", antiGoal: " "), "Win")
        XCTAssertEqual(WeeklyReview.reflection("Win", antiGoal: " Rest "), "Win\n\nNot doing this season: Rest")
        XCTAssertEqual(WeeklyReview.reflection("", antiGoal: "Rest"), "Not doing this season: Rest")
    }

    func testVerdict() {
        XCTAssertTrue(WeeklyReview.verdict(wins: 0, slipped: 0, hits: 0).hasPrefix("No finished"))
        XCTAssertTrue(WeeklyReview.verdict(wins: 1, slipped: 0, hits: 0).contains("1 task finished"))
        XCTAssertTrue(WeeklyReview.verdict(wins: 2, slipped: 3, hits: 0).contains("3 slipped"))
        XCTAssertTrue(WeeklyReview.verdict(wins: 2, slipped: 3, hits: 1).contains("1 milestone reached"))
    }
}

extension WeeklyReviewTests {
    func testNotDoingThisSeason() throws {
        XCTAssertEqual(Season.limits(from: " New side projects \n\n  Work after 8 pm\n"), ["New side projects", "Work after 8 pm"])
        var season = Season(title: "Spring", start: Date(timeIntervalSinceReferenceDate: 0), end: Date(timeIntervalSinceReferenceDate: 86400))
        XCTAssertEqual(season.limits, [])
        // A season saved before the list existed still opens, and its old letter rules show.
        season.manifesto.nonNegotiables = ["No phone after 11", " "]
        let old = try JSONDecoder().decode(Season.self, from: JSONEncoder().encode(season))
        XCTAssertNil(old.notDoing)
        XCTAssertEqual(old.limits, ["No phone after 11"])
        // The owner's own list wins, also when they clear it, and survives saving.
        season.notDoing = ["Freelance work"]
        XCTAssertEqual(try JSONDecoder().decode(Season.self, from: JSONEncoder().encode(season)).limits, ["Freelance work"])
        season.notDoing = []
        XCTAssertEqual(season.limits, [])
    }

    func testShipCheckTwo() {
        let now = Date(timeIntervalSinceReferenceDate: 90000)
        let week = DateInterval(start: now.addingTimeInterval(-86400), duration: 7 * 86400)
        let tasks = ["One", "Two"].map { TaskItem(title: $0, completedAt: now) }
        let blocks = (0..<4).map { i -> Block in
            let start = week.start.addingTimeInterval(Double(i) * 5400)
            let end = start.addingTimeInterval(5400)
            return Block(title: "Pass my statistics exam in March", taskId: i < 2 ? tasks[i].id : nil,
                         start: start, end: end, completedAt: i < 3 ? end : nil)
        }
        let summary = WeeklyReview.summary(tasks: tasks, blocks: blocks, milestones: [], period: week, now: now)
        XCTAssertEqual(summary.completion, 0.75)
        XCTAssertEqual(summary.verdict, "2 tasks, 1 session done, 1 missed")
        XCTAssertEqual(summary.doneSessions, [blocks[2]])
        XCTAssertEqual(summary.missedSessions, [blocks[3]])
        XCTAssertEqual(WeeklyReview.verdict(wins: 2, slipped: 0, hits: 0, doneSessions: 3, missedSessions: 1),
                       "2 tasks, 3 sessions done, 1 missed")
    }

    func testOnlyEligibleSessionsCount() {
        let now = Date(timeIntervalSinceReferenceDate: 90000)
        let week = DateInterval(start: now.addingTimeInterval(-86400), duration: 7 * 86400)
        let start = week.start
        var moved = Block(title: "Moved", start: start, end: now)
        moved.moveCount = 1
        var deleted = Block(title: "Removed", start: start, end: now)
        deleted.deletedAt = now
        let excluded = [moved, deleted, Block(title: "Hold", kind: .hold, start: start, end: now),
                        Block(title: "Protected", kind: .protected, start: start, end: now),
                        Block(title: "Later", start: now, end: week.end),
                        Block(title: "Ongoing", start: start, end: week.end)]
        let done = Block(title: "Practice", kind: .routine, start: start, end: now, completedAt: now)
        let result = WeeklyReview.summary(tasks: [], blocks: excluded + [done], milestones: [], period: week, now: now)
        XCTAssertEqual(result.completion, 1)
        XCTAssertEqual(result.verdict, "1 session done, no misses")
        let overdue = TaskItem(title: "Open", dueDate: start)
        let mixed = WeeklyReview.summary(tasks: [overdue], blocks: [done], milestones: [], period: week, now: now)
        XCTAssertEqual(mixed.verdict, "1 session done, 1 slipped")
    }

    func testTheDailyLineCountsWhatIsDoneAheadAndMissed() {
        XCTAssertEqual(WeeklyReview.dayLine(done: 0, ahead: 0, missed: 0), "Nothing was planned today.")
        XCTAssertEqual(WeeklyReview.dayLine(done: 4, ahead: 0, missed: 0), "4 done, nothing left over.")
        XCTAssertEqual(WeeklyReview.dayLine(done: 1, ahead: 3, missed: 0), "1 done, 3 still to come.")
        XCTAssertEqual(WeeklyReview.dayLine(done: 0, ahead: 0, missed: 2), "Nothing done yet, 2 missed.")
    }
}
