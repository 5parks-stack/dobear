import XCTest
import DoBearCore
import DoBearPlanner

final class StarterPlanTests: XCTestCase {
    func testEveryKindWithSkippedAnswers() {
        for kind in GoalKind.allCases {
            let plan = StarterPlans.make(title: "Biology", kind: kind, weeks: 12)
            XCTAssertEqual(plan, StarterPlans.make(title: "Biology", kind: kind, weeks: 12))
            XCTAssertEqual(plan.count, 4)
            XCTAssertEqual(plan.map(\.week), [1, 5, 8, 12], "spread over the whole season")
            XCTAssertLessThanOrEqual(plan[0].week, 2)
            let names = plan.map(\.title) + plan.flatMap { $0.steps.map(\.title) }
            XCTAssertEqual(names.count, Set(names).count)
            XCTAssertFalse(names.contains("First week done"))
            for stage in plan {
                XCTAssertTrue((3...5).contains(stage.steps.count))
                XCTAssertTrue(stage.steps.allSatisfy { (10...120).contains($0.minutes) })
                XCTAssertTrue(stage.steps.contains { $0.title.contains("Biology") } || stage.title.contains("Biology"))
            }
            switch kind {
            case .project: XCTAssertLessThan(plan[0].steps[0].minutes, 30)
            case .stretch: XCTAssertEqual(plan.map(\.title), ["Ready for a first try", "Smaller version done", "Harder version done", "Real attempt made"])
            case .keepUp: XCTAssertTrue(plan[1].title.contains("Weekly"))
            case .standard: XCTAssertEqual(plan.map(\.title), ["Target and plan clear", "Basics in place", "Hardest part done", "Season target reached"])
            case .outcome: XCTAssertTrue(plan.last!.steps.contains { $0.title.contains("real conditions") })
            }
        }
    }

    func testExamProgressAndOtherOutcomes() {
        for (answer, expected) in [("Not started", "Half the topics"), ("About a quarter", "Half the topics"),
                                   ("About half", "Three quarters"), ("Mostly revising", "Weakest topics")] {
            let plan = StarterPlans.make(title: "Statistics exam", kind: .outcome, weeks: 4, progress: answer)
            XCTAssertTrue(plan[1].title.hasPrefix(expected), answer)
            XCTAssertEqual(plan.last?.week, 4)
        }
        let fresh = StarterPlans.make(title: "Statistics exam", kind: .outcome, weeks: 12)
        XCTAssertEqual(fresh.map(\.title), ["Study plan ready", "Half the topics studied", "All topics studied", "Full practice paper done"])
        let order = fresh.flatMap(\.steps).map(\.title)
        XCTAssertLessThan(order.firstIndex { $0.hasPrefix("Study the first") }!, order.firstIndex { $0.contains("weak") }!, "study comes before weak spots")
        for title in ["Interview", "Application"] {
            let plan = StarterPlans.make(title: title, kind: .outcome, weeks: 1)
            XCTAssertTrue(plan.allSatisfy { $0.week == 1 })
            XCTAssertFalse(plan.flatMap(\.steps).contains { $0.title.contains("past paper") })
            for stage in plan { XCTAssertTrue(stage.steps.contains { $0.title.contains(title) }, stage.title) }
        }
    }

    func testAnswersAndSessions() {
        let plan = StarterPlans.make(title: "Run", kind: .standard, weeks: 8, done: "Finish 5k",
          started: "Two laps", routine: "Meet the club", sessions: 2, length: 35, days: [2, 6], timing: "Midday")
        XCTAssertEqual(plan.last?.title, "Finish 5k")
        XCTAssertTrue(plan[0].steps.contains { $0.title == "Meet the club" && $0.minutes == 35 })
        XCTAssertTrue(plan[0].steps.contains { $0.title.contains("Two laps") })
        XCTAssertTrue(plan[0].steps.contains { $0.title.contains("Mon, Fri, Midday") })
        XCTAssertTrue(plan[1].steps.contains { $0.title.contains("2 × 35 min") })
        let run = StarterPlans.make(title: "Run a 10k", kind: .standard, weeks: 12, weeklyMinutes: 240)
        XCTAssertEqual(run[0].steps.last?.minutes, 30)
        XCTAssertTrue(run[0].steps.last!.title.contains("run"))
        let area = StarterPlans.make(title: "Garden", kind: .project, weeks: 8, support: true, weeklyMinutes: 90)
        XCTAssertTrue(area[0].steps.contains { $0.title.contains("check-in") && $0.minutes == 20 })
        let project = StarterPlans.make(title: "Album", kind: .project, weeks: 8, routine: "Record", length: 180)
        XCTAssertLessThan(project[0].steps[0].minutes, 30)
        XCTAssertEqual(project[0].steps[1].minutes, 120)
    }

    func testExerciseProjectsGetATrainingPlan() {
        let plan = StarterPlans.make(title: "Finish a 12-week strength programme", kind: .project, weeks: 12, sessions: 3, length: 60)
        XCTAssertEqual(plan.map(\.title), ["Starting point recorded", "Regular training in place", "Clear progress since the start", "Final retest done"])
        XCTAssertEqual(plan.map(\.week), [1, 5, 8, 12])
        XCTAssertTrue(plan[0].steps[0].title.contains("3 training days"))
        for title in ["Finish a marathon training plan", "Finish my gym programme"] { XCTAssertEqual(StarterPlans.make(title: title, kind: .project, weeks: 8)[1].title, "Regular training in place") }
        for title in ["Launch a brand", "Finish the staff training manual", "Write a book", "Run a conference"] {
            let other = StarterPlans.make(title: title, kind: .project, weeks: 8)
            XCTAssertEqual(other[2].title, "Rough full version finished", title)
            let words = other.flatMap { [$0.title] + $0.steps.map(\.title) }.joined(separator: " ").lowercased()
            for word in ["build", "connect", "breaks", "version someone could try"] { XCTAssertFalse(words.contains(word), title) }
        }
    }

    func testShortSeasonsStayInOrder() {
        for kind in GoalKind.allCases {
            for weeks in 1...26 {
                let due = StarterPlans.make(title: "Biology", kind: kind, weeks: weeks).map(\.week)
                XCTAssertEqual(due, due.sorted()); XCTAssertEqual(due.first, 1); XCTAssertEqual(due.last, weeks)
            }
        }
    }

    func testTasksForARenamedMilestone() {
        let steps = StarterPlans.steps(for: " First 10 customers ", minutes: 300)
        XCTAssertEqual(steps.count, 3)
        XCTAssertTrue(steps[0].title.contains("“First 10 customers”"))
        XCTAssertTrue(steps.allSatisfy { (10...120).contains($0.minutes) })
    }

    func testOnlyRealTopics() {
        let id = UUID()
        let old = Milestone(goalId: id, title: "First week done")
        var phase = Milestone(goalId: id, title: "Full rehearsal reviewed")
        phase.isPreparation = true
        let topic = Milestone(goalId: id, title: "Probability")
        XCTAssertEqual(OutcomeTimeline.topics(goal: id, milestones: [old, phase, topic]), [topic])
    }

    func testTaskLengthsAreRoundNumbers() {
        for kind in GoalKind.allCases { for weekly in [200, 215, 317, 500] {
            let steps = StarterPlans.make(title: "Run a 10k", kind: kind, weeks: 12, weeklyMinutes: weekly).flatMap(\.steps)
            XCTAssertTrue(steps.allSatisfy { $0.minutes % 5 == 0 }, "\(kind) \(weekly)")
        } }
    }
}
