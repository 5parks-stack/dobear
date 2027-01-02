import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBearAI

final class MissedAgreementTests: XCTestCase {
  let cal = AppCalendar.current
  func at(_ day: Int, _ hour: Int) -> Date {
    cal.date(from: DateComponents(year: 2027, month: 1, day: 11 + day, hour: hour))!
  }

  func testMissedAcrossScreens() {
    for age in [1, 2, 7, 8] {
      for full in [false, true] {
        for closed in [false, true] {
          for kind in ["goal", "loose", "pin", "half", "step", "habit", "off", "paused", "finished", "task"] {
            check(kind, age, full, closed)
          }
        }
      }
    }
  }

  private func check(_ kind: String, _ age: Int, _ full: Bool, _ closed: Bool) {
    var d = AppData()
    let now = at(0, 12), start = at(-age, 10)
    var prefs = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 540, endMinute: 1080))
    if kind == "off" { prefs.restDays = [at(0, 0)] }
    d.settings.planner = prefs
    var goal = Goal(title: kind)
    if kind == "paused" { goal.pausedAt = now }
    if kind == "finished" { goal.completedAt = now }
    var task = TaskItem(title: kind, estimateMinutes: 60)
    if kind == "habit" {
      let habit = Habit(title: kind)
      d.habits = [habit]
      task.habitId = habit.id
      task.dueDate = at(-age, 0)
    }
    if kind == "step" {
      let first = TaskItem(title: "First", estimateMinutes: 30)
      task.dependsOn = [first.id]
      d.tasks.append(first)
      d.blocks.append(Block(title: first.title, taskId: first.id, start: at(-age, 9), end: start))
    }
    let linked = ["goal", "paused", "finished"].contains(kind)
    if linked { d.goals = [goal] }
    if !linked && kind != "loose" { d.tasks.append(task) }
    var block = Block(title: kind, taskId: d.tasks.last?.id, goalId: linked ? goal.id : nil, start: start, end: at(-age, 11))
    block.isPinned = kind == "pin"
    d.blocks.append(block)
    if kind == "half" {
      var focus = FocusSession(title: kind, blockId: block.id, start: start, plannedMinutes: 60)
      focus.end = start.addingTimeInterval(1800)
      d.sessions = [focus]
    }
    if full { d.blocks.append(Block(title: "Busy", kind: .hold, start: now, end: at(40, 0))) }
    if closed { d.missedReviewedThrough = at(0, 0) }
    let service = PlannerService(preferences: prefs, calendar: cal, now: now) { range in
      var input = PlanningInput(interval: range, now: now, calendar: self.cal, preferences: prefs, tasks: d.tasks, goals: d.goals,
                                blocks: d.blocks, sessions: d.sessions)
      input.habits = d.habits ?? []
      return input
    }
    let since = MissedWork.since(reviewedThrough: d.missedReviewedThrough, now: now, calendar: cal)
    let rows = MissedWork.items(input: service.input(DateInterval(start: since, end: at(14, 0))), since: since)
    let row = rows.first { $0.id == block.id }
    let label = "\(kind) age=\(age) full=\(full) closed=\(closed)"
    XCTAssertEqual(row != nil, !closed && age <= 7 && kind != "habit", label)
    if full { XCTAssertNil(row?.suggested, label) }
    let cards = NudgeRules.evaluate(NudgeContext(data: d, events: [], now: now, calendar: cal, goalStatuses: [:]))
    XCTAssertFalse(cards.contains { $0.kind == .missedBlock && $0.blockID == block.id }, label)
    let coach = CatchUp.plan(d, blocks: d.blocks, events: [], preferences: prefs, now: now)
    let replan = service.plan(.today, .replan).changeSet
    XCTAssertEqual(coach.ops.map { $0.before?.id }, replan.ops.map { $0.before?.id }, label)
    XCTAssertEqual(coach.ops.map { $0.after?.start }, replan.ops.map { $0.after?.start }, label)
    XCTAssertEqual(coach.notPlaced, replan.notPlaced, label)
    let plans = [replan, service.plan(.today, .pick).changeSet, service.plan(.week(now), .pick).changeSet,
                 service.lightDay(reflections: [])?.plan]
    for (i, plan) in plans.enumerated() {
      let moved = plan?.ops.first { $0.before?.id == block.id }?.after
      if full || kind == "habit" { XCTAssertNil(moved, label) }
      if let moved {
        XCTAssertGreaterThanOrEqual(moved.start, now)
        if kind == "half" { XCTAssertEqual(moved.minutes, 30) }
        if kind == "off" { XCTAssertGreaterThanOrEqual(moved.start, at(1, 0)) }
      }
      if !full && age <= 7 && i < 3 && !["habit", "paused", "finished", "loose"].contains(kind) && !(i == 1 && kind == "off") {
        XCTAssertNotNil(moved, "\(label) action=\(i)")
      }
      if ProcessInfo.processInfo.environment["DOBEAR_MISSED_LOG"] != nil {
        print("AUDIT", label, i, plan == nil ? "absent" : moved != nil ? "move" :
          plan?.ops.contains { $0.before?.id == block.id } == true ? "return" :
          plan?.notPlaced?.contains(task.id) == true ? "named" : "silent", row?.suggested != nil)
      }
    }
  }
}

extension MissedAgreementTests {
  func testTwoWeeksOfDailyDecisions() {
    let prefs = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 540, endMinute: 1080))
    for day in 0..<14 {
      let now = at(day, 10), full = day >= 7
      let due = TaskItem(title: "Send", estimateMinutes: 30, dueDate: at(day, 17))
      let waiting = TaskItem(title: "Call", estimateMinutes: 30, dueDate: at(day, 16))
      let old = Block(title: due.title, taskId: due.id, start: at(day - 1, 10), end: at(day - 1, 11))
      let hold = Block(title: "Busy", kind: .hold, start: now, end: at(day + 35, 0))
      let service = PlannerService(preferences: prefs, calendar: cal, now: now) { interval in
        PlanningInput(interval: interval, now: now, calendar: self.cal, preferences: prefs,
                      tasks: [due, waiting], blocks: full ? [old, hold] : [old])
      }
      let fill = service.lightDay(reflections: [])?.plan
      XCTAssertEqual(fill == nil, full)
      let plans = [service.plan(.today, .replan).changeSet, service.plan(.today, .pick).changeSet,
                   service.plan(.week(now), .pick).changeSet, fill]
      for (index, plan) in plans.enumerated() {
        guard let plan else { continue }
        for task in index == 0 ? [due] : [due, waiting] {
          let placed = plan.ops.first { $0.after?.taskId == task.id }
          let named = plan.notPlaced?.contains(task.id) == true
          XCTAssertTrue(placed != nil || named, "day \(day) action \(index) silently skipped \(task.title)")
          if let placed {
            XCTAssertFalse(placed.reason.isEmpty)
            XCTAssertLessThanOrEqual(placed.after!.end, task.dueDate!)
          }
        }
      }
    }
  }
}
