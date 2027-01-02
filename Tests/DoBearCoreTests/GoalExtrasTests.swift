import XCTest
@testable import DoBearCore

final class GoalSymbolTests: XCTestCase {
    func testPickedSymbolWins() {
        var g = Goal(title: "Pass the maths exam")
        g.symbol = "star"
        XCTAssertEqual(GoalSymbols.symbol(for: g), "star")
        XCTAssertEqual(g.displaySymbol, "star")
    }
    func testDefaultsFromTitleKeywords() {
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Pass the maths exam"), "function")
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Learn Spanish"), "globe")
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Run a marathon"), "figure.run")
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Save £2,000"), "dollarsign.circle")
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Studying for finals"), "book.closed")
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Publish 12 short videos"), "video")
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Get stronger at the gym"), "dumbbell")
    }
    func testFallbackIsTarget() {
        XCTAssertEqual(GoalSymbols.symbol(forTitle: "Zorp"), "target")
        XCTAssertEqual(GoalSymbols.symbol(forTitle: ""), "target")
        var g = Goal(title: "Zorp"); g.symbol = "  "
        XCTAssertEqual(GoalSymbols.symbol(for: g), "target")
    }
    func testCuratedHasNoDuplicatesAndIncludesFallback() {
        XCTAssertEqual(Set(GoalSymbols.curated).count, GoalSymbols.curated.count)
        XCTAssertTrue(GoalSymbols.curated.contains(GoalSymbols.fallback))
        XCTAssertGreaterThanOrEqual(GoalSymbols.curated.count, 40)
    }
    func testOldGoalJSONDecodesWithoutSymbol() throws {
        let g = Goal(title: "Old")
        var json = try JSONSerialization.jsonObject(with: DataStore.encoder.encode(g)) as! [String: Any]
        json["symbol"] = nil
        let back = try DataStore.decoder.decode(Goal.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.symbol)
    }
}

final class GoalHistoryTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testFirstObservationRecordsOnce() {
        var d = AppData()
        let g = Goal(title: "Exam"); d.goals = [g]
        let obs = [GoalHistory.Observation(goalId: g.id, status: .onPace, detail: "1 of 4 milestones done")]
        XCTAssertEqual(GoalHistory.record(obs, into: &d, now: t0), 1)
        XCTAssertEqual(d.goalHistory?.first?.note, "On track: 1 of 4 milestones done")
        // Same status again: deduped.
        XCTAssertEqual(GoalHistory.record(obs, into: &d, now: t0.addingTimeInterval(3600)), 0)
        XCTAssertEqual(d.goalHistory?.count, 1)
    }

    func testSlipAndRecoverNotes() {
        var d = AppData()
        let g = Goal(title: "Exam"); d.goals = [g]
        GoalHistory.record([.init(goalId: g.id, status: .onPace, detail: "x")], into: &d, now: t0)
        GoalHistory.record([.init(goalId: g.id, status: .atRisk, detail: "2 of 6 milestones done, 4 days left")], into: &d, now: t0 + 86_400)
        GoalHistory.record([.init(goalId: g.id, status: .behind, detail: "3 of 6 milestones done, 3 days left")], into: &d, now: t0 + 2 * 86_400)
        GoalHistory.record([.init(goalId: g.id, status: .done, detail: "")], into: &d, now: t0 + 3 * 86_400)
        let notes = GoalHistory.entries(goal: g.id, in: d.goalHistory ?? []).map(\.note)
        XCTAssertEqual(notes, ["Goal done", "Up to Behind: 3 of 6 milestones done, 3 days left",
                               "Slipped to At risk: 2 of 6 milestones done, 4 days left", "On track: x"])
    }

    func testDedupeComparesAgainstLatestStatusNotMilestones() {
        var d = AppData()
        let g = Goal(title: "Exam"); d.goals = [g]
        var m = Milestone(goalId: g.id, title: "Unit 3", isDone: true, now: t0 + 10)
        m.updatedAt = t0 + 10
        d.milestones = [m]
        GoalHistory.record([.init(goalId: g.id, status: .onPace, detail: "")], into: &d, now: t0)
        XCTAssertEqual(d.goalHistory?.count, 2, "status + milestone")
        // Milestone entry is newer, but the status dedupe ignores it.
        XCTAssertEqual(GoalHistory.record([.init(goalId: g.id, status: .onPace, detail: "")], into: &d, now: t0 + 20), 0)
    }

    func testMilestoneCompletionRecordedOnceEvenIfToggled() {
        var d = AppData()
        let g = Goal(title: "Exam"); d.goals = [g]
        var m = Milestone(goalId: g.id, title: "Unit 3", now: t0)
        d.milestones = [m]
        XCTAssertEqual(GoalHistory.record([], into: &d, now: t0), 0, "open milestone: nothing")
        m.isDone = true; m.completedAt = t0 + 100; m.updatedAt = t0 + 150; d.milestones = [m]   // dated by completion
        XCTAssertEqual(GoalHistory.record([], into: &d, now: t0 + 200), 1)
        let e = d.goalHistory!.first!
        XCTAssertEqual(e.note, "Unit 3 done")
        XCTAssertEqual(e.status, .milestone)
        XCTAssertEqual(e.date, t0 + 100)
        m.isDone = false; d.milestones = [m]; GoalHistory.record([], into: &d, now: t0 + 300)
        XCTAssertEqual(d.goalHistory?.count, 0, "unticked: it isn't done")
        m.isDone = true; d.milestones = [m]
        GoalHistory.record([], into: &d, now: t0 + 400)
        XCTAssertEqual(d.goalHistory?.count, 1)
    }

    func testUndoingDoneTakesItOutOfTheHistory() {
        var d = AppData()
        let g = Goal(title: "Exam"); d.goals = [g]
        GoalHistory.record([.init(goalId: g.id, status: .atRisk, detail: "x")], into: &d, now: t0)
        GoalHistory.record([.init(goalId: g.id, status: .done, detail: "")], into: &d, now: t0 + 100)
        GoalHistory.record([.init(goalId: g.id, status: .atRisk, detail: "x")], into: &d, now: t0 + 200)
        XCTAssertEqual(d.goalHistory?.map(\.note), ["At risk: x"])
    }

    func testIgnoresDeletedGoals() {
        var d = AppData()
        var g = Goal(title: "Gone"); g.deletedAt = t0; d.goals = [g]
        XCTAssertEqual(GoalHistory.record([.init(goalId: g.id, status: .behind, detail: "")], into: &d, now: t0), 0)
    }

    func testStatusMappingAndDetail() {
        XCTAssertEqual(GoalHistoryStatus(.offTrack, isDone: false), .atRisk)
        XCTAssertEqual(GoalHistoryStatus(.behind, isDone: true), .done)
        let g = Goal(title: "Exam")
        let ms = (1...6).map { Milestone(goalId: g.id, title: "Unit \($0)", isDone: $0 <= 2) }
        XCTAssertEqual(GoalHistory.detail(goal: g, milestones: ms, progress: 0.33, totalHours: 0, daysLeft: 4),
                       "2 of 6 milestones done, 4 days left")
        var c = Goal(title: "Videos", targetValue: 12, unit: "video", progressValue: 3)
        c.progressMeasure = .count
        XCTAssertEqual(GoalHistory.detail(goal: c, milestones: [], progress: 0.25, totalHours: 0, daysLeft: 1), "3 of 12 videos, 1 day left")
        for (unit, target, text) in [("nights", 60.0, "2.5 of 60 nights"), ("km", 10, "2.5 of 10 km")] {
            var n = c; n.unit = unit; n.targetValue = target; n.progressValue = 2.5
            XCTAssertEqual(GoalHistory.detail(goal: n, milestones: [], progress: 0, totalHours: 0, daysLeft: nil), text)
        }
        var h = Goal(title: "Practice"); h.progressMeasure = .hours; h.targetHours = 40
        XCTAssertEqual(GoalHistory.detail(goal: h, milestones: [], progress: 0, totalHours: 14, daysLeft: nil), "14 h of 40 h")
    }

    func testDaysLeftUsesEarlierOfGoalAndSeasonEnd() {
        let cal = Calendar(identifier: .gregorian)
        let season = Season(title: "S", start: t0, end: t0 + 30 * 86_400)
        var g = Goal(title: "Exam")
        XCTAssertEqual(GoalHistory.daysLeft(goal: g, season: season, today: t0, calendar: cal), 30)
        g.endDate = t0 + 4 * 86_400
        XCTAssertEqual(GoalHistory.daysLeft(goal: g, season: season, today: t0, calendar: cal), 4)
    }
}

final class AppliedSuggestionTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testMakeFromChangeSet() {
        let goal = UUID()
        let a = Block(title: "A", goalId: goal, start: t0, end: t0 + 3600)
        var moved = a; moved.start = t0 + 7200; moved.end = t0 + 10_800
        let cs = ChangeSet(source: .rule, title: "Replan week", ops: [
            ChangeOp(kind: .move, before: a, after: moved, reason: "r"),
            ChangeOp(kind: .add, before: nil, after: Block(title: "B", goalId: goal, start: t0, end: t0 + 60), reason: "r"),
        ])
        let s = AppliedSuggestion.make(from: cs, now: t0)!
        XCTAssertEqual(s.title, "Replan week")
        XCTAssertEqual(s.detail, "1 moved · 1 added")
        XCTAssertEqual(s.goalId, goal)
        var withSummary = cs; withSummary.summary = "Moved deep work to mornings\nmore"
        XCTAssertEqual(AppliedSuggestion.make(from: withSummary, now: t0)?.detail, "Moved deep work to mornings")
        XCTAssertNil(AppliedSuggestion.make(from: cs, only: [], now: t0), "nothing selected: no record")
    }

    func testMultipleGoalsLeaveGoalNil() {
        let cs = ChangeSet(source: .ai, title: "Plan", ops: [
            ChangeOp(kind: .add, before: nil, after: Block(title: "A", goalId: UUID(), start: t0, end: t0 + 60), reason: ""),
            ChangeOp(kind: .add, before: nil, after: Block(title: "B", goalId: UUID(), start: t0, end: t0 + 60), reason: ""),
        ])
        XCTAssertNil(AppliedSuggestion.make(from: cs, now: t0)?.goalId)
    }

    func testAppendDedupesSameChangeSetAndCaps() {
        var d = AppData()
        let cs = ChangeSet(source: .rule, title: "T", ops: [ChangeOp(kind: .add, before: nil, after: Block(title: "A", start: t0, end: t0 + 60), reason: "")])
        AppliedSuggestion.append(AppliedSuggestion.make(from: cs, now: t0)!, to: &d)
        AppliedSuggestion.append(AppliedSuggestion.make(from: cs, now: t0 + 5)!, to: &d)
        XCTAssertEqual(d.appliedSuggestions?.count, 1)
        for i in 0..<(AppliedSuggestion.limit + 5) {
            AppliedSuggestion.append(AppliedSuggestion(title: "\(i)", detail: "", date: t0 + Double(i)), to: &d)
        }
        XCTAssertEqual(d.appliedSuggestions?.count, AppliedSuggestion.limit)
        XCTAssertEqual(AppliedSuggestion.recent(d.appliedSuggestions!, limit: 2).map(\.title),
                       ["\(AppliedSuggestion.limit + 4)", "\(AppliedSuggestion.limit + 3)"])
    }

    @MainActor func testStoreApplyRecordsRuleButNotUserChangeSets() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = DataStore(fileURL: url)
        let b = Block(title: "A", start: t0, end: t0 + 3600)
        store.apply(ChangeSet(source: .user, title: "Drag", ops: [ChangeOp(kind: .add, before: nil, after: b, reason: "")]))
        XCTAssertNil(store.data.appliedSuggestions)
        let c = Block(title: "C", start: t0 + 7200, end: t0 + 9000)
        store.apply(ChangeSet(source: .rule, title: "Replan week", ops: [ChangeOp(kind: .add, before: nil, after: c, reason: "")]))
        XCTAssertEqual(store.data.appliedSuggestions?.map(\.title), ["Replan week"])
        store.undo()
        XCTAssertNil(store.data.appliedSuggestions, "one undo step reverses the record too")
        store.flushPendingSaves()
    }
}
