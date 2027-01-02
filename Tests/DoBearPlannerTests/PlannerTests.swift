import Foundation
import XCTest
import DoBearCore
@testable import DoBearPlanner

final class DoBearPlannerTests: XCTestCase {
    var cal: Calendar {
        var c = Calendar(identifier:.gregorian)
        c.timeZone = TimeZone(identifier:"America/New_York")!
        return c
    }
    func d(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
        cal.date(from:DateComponents(year:2026,month:3,day:day,hour:hour,minute:minute))!
    }
    func input(_ end: Int = 10) -> PlanningInput {
        .init(interval:.init(start:d(9),end:d(end)),now:d(9),calendar:cal,
              preferences:.init(bufferMinutes:0,freezeHorizonMinutes:0))
    }
    func block(_ a: Date,_ b: Date) -> Block { .init(title:"Work",start:a,end:b) }

    func testFreeTime() {
        var i = input()
        i.now = d(9,9)
        i.preferences.bufferMinutes = 10
        i.preferences.freezeHorizonMinutes = 30
        i.events = [.init(id:"1",calendarId:"1",calendarTitle:"",title:"",start:d(9),end:d(10),isAllDay:true,isPrivate:false)]
        i.blocks = [block(d(9,10),d(9,11)),block(d(9,10,30),d(9,12))]
        XCTAssertEqual(FreeTime.intervals(input:i),[.init(start:d(9,9,30),end:d(9,10)),.init(start:d(9,12),end:d(9,18))])
    }
    func testDSTWeek() {
        var i = input()
        i.interval = .init(start:d(6),end:d(13)); i.now = d(6)
        i.preferences.workDays = Set(1...7)
        let slots = FreeTime.intervals(input:i)
        XCTAssertEqual(slots.count,7)
        XCTAssertEqual(Set(slots.map(\.duration)),[9*3600])
        XCTAssertEqual(slots[2].start.timeIntervalSince(slots[1].start),23*3600)
    }
    func testFindTime() {
        var i = input()
        i.preferences.hours = .init(startMinute:540,endMinute:660)
        i.blocks = [block(d(9,9,40),d(9,10,25))]
        // Owner rule: never split or squeezed. 65 min fits neither the 40- nor the 35-minute gap.
        XCTAssertTrue(FindTime.candidates(for:TaskItem(title:"Report",estimateMinutes:65),input:i).isEmpty)
        let task = TaskItem(title:"Report",estimateMinutes:35)
        let result = FindTime.candidates(for:task,input:i)
        XCTAssertEqual(result.first?.chunks.map(\.duration),[35*60])
        XCTAssertFalse(result.first?.reason.isEmpty ?? true)
    }
    func testDeadlineAndPriorityAndInfeasibility() {
        var i = input()
        i.preferences.hours = .init(startMinute:540,endMinute:600)
        let a = Goal(title:"A",priority:.worth), b = Goal(title:"B",priority:.must)
        let due = TaskItem(title:"Due",goalId:a.id,dueDate:d(9,10))
        let must = TaskItem(title:"Must",goalId:b.id), worth = TaskItem(title:"Other",goalId:a.id)
        i.goals = [a,b]; i.tasks = [worth,must,due]
        let plan = Planner.planWeek(input:i)
        XCTAssertEqual(plan.changeSet.ops.compactMap { $0.after?.taskId },[due.id,must.id])
        XCTAssertEqual(plan.infeasible,[worth.id])
        XCTAssertEqual(plan.changeSet,Planner.planWeek(input:i).changeSet)
    }
    func testPlanTodayFitsMultipleTasksAroundExistingCalendarAndReportsOverflow() {
        var i = input()
        i.now = d(9, 10)
        i.preferences.hours = .init(startMinute: 540, endMinute: 780)
        let deadline = TaskItem(title: "Deadline", estimateMinutes: 60, dueDate: d(9, 11))
        let reading = TaskItem(title: "Reading", estimateMinutes: 60)
        let oversized = TaskItem(title: "Project", estimateMinutes: 180)
        i.tasks = [oversized, reading, deadline]
        i.events = [.init(id: "event", calendarId: "calendar", calendarTitle: "", title: "Meeting",
                          start: d(9, 11), end: d(9, 12), isAllDay: false, isPrivate: false)]
        let result = Planner.planDay(input: i)
        XCTAssertEqual(result.changeSet.title, "Plan today")
        XCTAssertEqual(result.changeSet.source, .rule)
        XCTAssertEqual(result.changeSet.ops.compactMap { $0.after?.taskId }, [deadline.id, reading.id])
        XCTAssertEqual(result.changeSet.ops.compactMap { $0.after?.start }, [d(9, 10), d(9, 12)])
        XCTAssertEqual(result.infeasible, [oversized.id])
    }

    func testPackingAvoidsMissingSecondDeadline() {
        var i = input()
        i.preferences.hours = .init(startMinute:540, endMinute:660)
        i.preferences.deepWorkStartMinute = 570
        i.preferences.deepWorkEndMinute = 600
        i.preferences.minChunkMinutes = 45
        let first = TaskItem(title:"Brief",estimateMinutes:30,dueDate:d(9,10))
        let second = TaskItem(title:"Interview",estimateMinutes:90,dueDate:d(9,11))
        i.tasks = [second, first]
        let result = Planner.planWeek(input:i)
        XCTAssertEqual(result.infeasible,[])
        XCTAssertEqual(result.changeSet.ops.compactMap { $0.after?.start }, [d(9,9), d(9,9,30)])
    }
    func testReplanStability() {
        var i = input(13)
        i.now = d(9,11); i.preferences.freezeHorizonMinutes = 30
        var pinned = block(d(9,9),d(9,9,30)); pinned.isPinned = true
        let missed = block(d(9,9,30),d(9,10)), frozen = block(d(9,11,10),d(9,11,40))
        let started = block(d(9,8),d(9,9)), ongoing = block(d(9,10,50),d(9,11,5))
        i.sessions = [.init(title:"Started",blockId:started.id,start:started.start,plannedMinutes:30)]
        i.blocks = [pinned,missed,frozen,started,ongoing]
        let result = Planner.replanDay(input:i)
        // The missed block moves to the earliest gap; the one whose time is now isn't missed, session or not.
        XCTAssertEqual(result.changeSet.ops.compactMap { $0.before?.id },[missed.id])
        XCTAssertEqual(result.changeSet.ops.first?.after?.start,d(9,11,40))
        i.blocks.removeAll { $0.id == missed.id }
        i.blocks += result.changeSet.ops.compactMap(\.after)
        XCTAssertTrue(Planner.replanDay(input:i).changeSet.isEmpty)
    }
    /// Replan at 10:00 with a 9:30–11:00 block: it stays, and missed work goes after it, not on top of it.
    func testReplanKeepsTheBlockWhoseTimeIsNow() {
        var i = input(13)
        i.now = d(9,10)
        let missed = block(d(9,9),d(9,9,30)), now = block(d(9,9,30),d(9,11))
        i.blocks = [missed, now]
        for result in [Planner.replanDay(input:i), Planner.replanWeek(day:i, week:i)] {
            XCTAssertEqual(result.changeSet.ops.compactMap { $0.before?.id }, [missed.id])
            XCTAssertEqual(result.changeSet.ops.first?.after?.start, d(9,11))
        }
        i.now = d(9,11)
        XCTAssertEqual(Set(Planner.replanDay(input:i).changeSet.ops.compactMap { $0.before?.id }), [missed.id, now.id])
    }
    /// Owner rule: a past, unticked block with a finished session is replanned; the session is left exactly as is.
    func testPastBlockWithFinishedSessionMovesAndSessionUntouched() {
        var i = input(13)
        i.now = d(9,11)
        let worked = block(d(9,9),d(9,10)), running = block(d(9,10),d(9,10,45))
        var finished = FocusSession(title:"Worked",blockId:worked.id,start:d(9,9),plannedMinutes:60); finished.end = d(9,9,40)
        let live = FocusSession(title:"Live",blockId:running.id,start:d(9,10),plannedMinutes:45)
        var ticked = block(d(9,8),d(9,8,30)); ticked.completedAt = d(9,8,30)
        i.blocks = [worked, running, ticked]
        i.sessions = [finished, live]
        let before = i.sessions
        for result in [Planner.replanDay(input:i), Planner.replanWeek(day:i, week:i)] {
            let moved = Set(result.changeSet.ops.filter { $0.kind == .move }.compactMap { $0.before?.id })
            XCTAssertTrue(moved.contains(worked.id), "finished session doesn't hold it")
            XCTAssertFalse(moved.contains(running.id), "session running now holds it")
            XCTAssertFalse(moved.contains(ticked.id), "ticked off stays")
            XCTAssertFalse(result.changeSet.ops.contains { $0.kind != .move && $0.before?.id == worked.id })
        }
        XCTAssertEqual(i.sessions, before)
    }
    func testRollover() {
        var i = input(14)
        i.now = d(9,17)
        i.blocks = [block(d(9,9),d(9,10))]
        XCTAssertEqual(Planner.rollover(input:i).changeSet.ops.first?.after?.start,d(10,9))
    }
    func testRoutineAndManualPreferences() {
        var i = input(14)
        var task = TaskItem(title:"Exercise",energy:.draining,routine:.init(timesPerWeek:3,minutes:45,preferredStartHour:13,preferredEndHour:14))
        i.tasks = [task]
        let result = Planner.planWeek(input:i)
        let blocks = result.changeSet.ops.compactMap(\.after)
        XCTAssertEqual(Set(blocks.map { cal.startOfDay(for:$0.start) }).count,3)
        XCTAssertTrue(blocks.allSatisfy { $0.kind == .routine && $0.minutes == 45 && cal.component(.hour,from:$0.start) == 13 })
        i.blocks = blocks
        XCTAssertTrue(Planner.planWeek(input:i).changeSet.isEmpty)
        let before = FindTime.candidates(for:task,input:i).first?.chunks
        task.energy = .energizing
        XCTAssertEqual(FindTime.candidates(for:task,input:i).first?.chunks,before)
    }
    func testTrajectory() {
        let season = Season(title:"S",start:d(1),end:d(11))
        var goal = Goal(title:"G",targetValue:10,progressValue:1)
        let week = input().interval
        // A counted goal goes by its count, whatever its milestones say.
        var mark = Milestone(goalId:goal.id,title:"Done",isDone:false)
        func trajectory() -> Trajectory { Analytics.trajectory(goal:goal,season:season,milestones:[mark],blocks:[],week:week,today:d(5),calendar:cal) }
        XCTAssertEqual(trajectory().progressFraction,0.1)
        XCTAssertEqual(trajectory().expectedFraction,0.5)
        XCTAssertEqual(trajectory().status,.offTrack)
        mark.isDone = true
        XCTAssertEqual(trajectory().progressFraction,0.1)
        goal.targetValue = nil
        XCTAssertEqual(trajectory().progressFraction,1)
        XCTAssertEqual(trajectory().status,.ahead)
    }
    func testFocusScore() {
        func span(_ kind: ActivityCategory,_ minutes: Int,_ app: String) -> ActivitySpan {
            .init(start:d(9),end:d(9).addingTimeInterval(Double(minutes*60)),bundleId:nil,appName:app,category:kind)
        }
        let spans = [span(.onPlan,8,"Write"),span(.offPlan,1,"Chat"),span(.idle,1,""),span(.privateApp,50,"Private")]
        let score = Analytics.focusScore(spans:spans)
        XCTAssertNil(score.score)
        XCTAssertFalse(Defaults.showFocusScore)
        XCTAssertEqual(score.onPlanApps,["Write"])
        XCTAssertEqual(score.offPlanApps,["Chat"])
        XCTAssertNil(Analytics.focusScore(spans:[spans[0]]).score)
        XCTAssertNil(Analytics.focusScore(spans:spans+[span(.neutral,7,"Unknown")]).score)
    }
    func testCapacityAndInsights() {
        var i = input()
        let goal = Goal(title:"Open the workshop")
        var b = block(d(9,9),d(9,11)); b.goalId = goal.id; b.completedAt = b.end
        i.blocks = [b,block(d(9,10),d(9,12)),block(d(9,15),d(9,16))]
        i.goals = [goal]; i.now = d(9,18); i.tasks = [.init(title:"Overdue",dueDate:d(8))]
        let c = Analytics.capacity(day:i.now,input:i)
        XCTAssertEqual([c.freeMinutes,c.plannedMinutes,c.doneMinutes,c.overbookedMinutes],[300,300,120,60])
        XCTAssertEqual(Analytics.insights(input:i,moveCounts:[b.id:3]).map(\.values),[[3],[60],[50,0],[]])
    }
    func testRecap() {
        let goal = UUID(), season = Season(title:"S",start:d(8),end:d(11))
        var s = FocusSession(title:"One",goalId:goal,start:d(8,11,30),plannedMinutes:60)
        s.end = d(8,12,30); s.pausedSeconds = 600
        var t = FocusSession(title:"Two",goalId:goal,start:d(9,9),plannedMinutes:10)
        t.end = d(9,9,10)
        let r = Analytics.recap(season:season,sessions:[s,t],calendar:cal)
        XCTAssertEqual(r.focusedHours,1); XCTAssertEqual(r.minutesByGoal[goal],60)
        XCTAssertEqual(r.bestStreak,2); XCTAssertEqual(r.heatmap.count,1)
        XCTAssertEqual(r.minutesByHour[11],25); XCTAssertEqual(r.heatmap[0],[50,10,0,0,0,0,0])
    }
    func testParserPhrases() {
        let goal = Goal(title:"Open the workshop")
        func parse(_ s: String) -> ParsedCapture { QuickCaptureParser.parse(s,goals:[goal],now:d(9,8),calendar:cal) }
        let full = parse("Pitch deck review thursday 2pm 1h #open-the-workshop !high due fri")
        XCTAssertEqual(full.title,"Pitch deck review"); XCTAssertEqual(full.date,d(12,14))
        XCTAssertEqual(full.durationMinutes,60); XCTAssertEqual(full.goalID,goal.id)
        XCTAssertEqual(full.dueDate,d(13)); XCTAssertEqual(full.priority,"high")
        for (word,day) in [("today",9),("tomorrow",10),("next week",16),("mon",9),("Tuesday",10),("Wed",11),
                           ("thursday",12),("friday",13),("sat",14),("sun",15),("next monday",16)] {
            let p = parse("Meet \(word)")
            XCTAssertEqual(p.title,"Meet",word); XCTAssertEqual(p.date,d(day),word)
        }
        for (token,n) in [("1h",60),("90m",90),("1h30",90),("for 90 minutes",90),("2 hours",120),("1h 15m",75)] {
            let p = parse("Read \(token)")
            XCTAssertEqual(p.durationMinutes,n,token); XCTAssertEqual(p.title,"Read",token)
        }
        for (phrase,time) in [("tonight",d(9,20)),("at 12am",d(9)),("12pm",d(9,12)),("18:45",d(9,18,45)),("tomorrow at 8:15 pm",d(10,20,15))] {
            XCTAssertEqual(parse("Run \(phrase)").date,time,phrase)
        }
        XCTAssertEqual(parse("Read due tomorrow").dueDate,d(10))
        XCTAssertEqual(parse("Keep #unmatched").title,"Keep #unmatched")
        let text = "📝 Write #open-the-workshop !low"
        XCTAssertEqual(parse(text).tokens.map { (text as NSString).substring(with:$0.range) },["#open-the-workshop","!low"])
        XCTAssertEqual(parse("Meet 2026-03-12").date,d(12))
        XCTAssertEqual(parse("Submit due March 12, 2026").dueDate,d(12))
    }

    // A 2h block missed at 11–13, replanned at 16:00 (work 9–18): it never shrinks and lands in the earliest whole 2h gap.
    func testReplanKeepsDurationAndUsesEarliestFittingGap() {
        var i = input()
        i.now = d(9,16)
        let missed = block(d(9,11),d(9,13))
        let event = ExternalEvent(id:"e",calendarId:"c",calendarTitle:"",title:"",start:d(10,10),end:d(10,11),isAllDay:false,isPrivate:false)
        i.blocks = [missed]; i.events = [event]
        let result = Planner.replanDay(input:i)
        XCTAssertEqual(result.changeSet.ops.count, 1)
        let after = result.changeSet.ops[0].after!
        XCTAssertEqual(after.duration, 2*3600, "duration unchanged")
        // Today 16–18 is exactly 2h: fits today.
        XCTAssertEqual(after.start, d(9,16))
        // With 17:00 now there is only 1h left today; tomorrow 9–10 is too short (event 10–11), so 11:00.
        i.now = d(9,17)
        let next = Planner.replanDay(input:i).changeSet.ops[0].after!
        XCTAssertEqual(next.start, d(10,11)); XCTAssertEqual(next.end, d(10,13))
    }

    func testReplanDoneAndFittingBlocksStay() {
        var i = input()
        i.now = d(9,12)
        let doneTask = TaskItem(title:"Done"); var t = doneTask; t.completedAt = d(9,10)
        var doneBlock = block(d(9,9),d(9,10)); doneBlock.taskId = t.id
        let future = block(d(9,13),d(9,14))
        let late = block(d(9,17),d(9,19))  // runs past work hours: no longer fits
        let missed = block(d(9,10),d(9,11))
        i.tasks = [t]; i.blocks = [doneBlock, future, late, missed]
        let ops = Planner.replanDay(input:i).changeSet.ops
        XCTAssertEqual(ops.compactMap { $0.before?.id }, [missed.id, late.id])
        XCTAssertEqual(ops[0].after?.start, d(9,12)); XCTAssertEqual(ops[0].after?.duration, 3600)
        XCTAssertEqual(ops[1].after?.start, d(9,14)); XCTAssertEqual(ops[1].after?.duration, 7200)
    }

    func testReplanOvernightHoursSpillPastMidnight() {
        var i = input()
        i.preferences.hours = .init(startMinute:20*60, endMinute:2*60)  // 20:00 → 02:00
        i.now = d(9,23)
        let missed = block(d(9,20),d(9,22))
        i.blocks = [missed, block(d(9,23),d(9,23,30))]
        let after = Planner.replanDay(input:i).changeSet.ops.first?.after
        XCTAssertEqual(after?.start, d(9,23,30)); XCTAssertEqual(after?.end, d(10,1,30))
    }
}

extension DoBearPlannerTests {
    func testFortyMeetingsOneGapAndCircularDependencies() throws {
        var i = input()
        i.preferences.hours = WorkHours(startMinute: 540, endMinute: 1155)
        i.preferences.minChunkMinutes = 15
        i.preferences.avoidsMeals = false
        func at(_ n: Int) -> Date { d(9, 9).addingTimeInterval(Double(n) * 900) }
        i.events = (0...40).filter { $0 != 16 }.map { n in
            ExternalEvent(id: "meeting-\(n)", calendarId: "c", calendarTitle: "C", title: "Meeting",
                          start: at(n), end: at(n + 1), isAllDay: false, isPrivate: false)
        }
        i.events.append(ExternalEvent(id: "instant", calendarId: "c", calendarTitle: "C", title: "Marker",
                                      start: at(16), end: at(16), isAllDay: false, isPrivate: false))
        XCTAssertEqual(FreeTime.intervals(input: i), [DateInterval(start: at(16), end: at(17))])
        i.tasks = (0..<500).map { TaskItem(title: "Task \($0)", estimateMinutes: 15, now: d(1)) }
        let ids = i.tasks.map(\.id)
        for n in 0..<499 { i.tasks[n].dependsOn = [ids[(n + 1) % 499]] }
        func plan(_ snapshot: PlanningInput) -> [Block] {
            PlannerService(preferences: snapshot.preferences, calendar: cal, now: snapshot.now) { _ in snapshot }
                .plan(.range(snapshot.interval), .fill).changeSet.ops.compactMap(\.after)
        }
        let blocks = plan(i)
        XCTAssertEqual(blocks.map(\.taskId), [ids.last!])
        XCTAssertEqual(blocks.first?.start, at(16))
        i.preferences.workDays = []
        XCTAssertTrue(plan(i).isEmpty)
    }
}
