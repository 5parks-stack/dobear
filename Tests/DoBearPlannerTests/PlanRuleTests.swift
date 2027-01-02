import DoBearCore
import XCTest

@testable import DoBearPlanner

/// A rule the owner saved ("economics only after 6pm") decides where DoBear may put that work, with AI off.
final class PlanRuleTests: XCTestCase {
    private let cal = AppCalendar.current
    /// Monday 14 May 2040, work hours 09:00 to 17:00, Monday to Friday.
    private func at(_ day: Int, _ hour: Double) -> Date {
        cal.date(byAdding: .minute, value: Int(hour * 60), to: cal.date(from: DateComponents(year: 2040, month: 5, day: 14 + day))!)!
    }
    private let econ = Goal(title: "Economics"), gym = Goal(title: "Gym")
    private func prefs(_ rules: [PlanRule]) -> PlannerPreferences {
        var p = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1020), bufferMinutes: 0, freezeHorizonMinutes: 0)
        p.savedRules = rules
        return p
    }
    private func input(_ rules: [PlanRule], now: Date, days: Int = 7, tasks: [TaskItem] = [], blocks: [Block] = [], events: [ExternalEvent] = []) -> PlanningInput {
        PlanningInput(interval: DateInterval(start: at(0, 0), end: at(days, 0)), now: now, calendar: cal, preferences: prefs(rules),
                      tasks: tasks, goals: [econ, gym], blocks: blocks, events: events)
    }
    private func hour(_ d: Date) -> Double { d.timeIntervalSince(cal.startOfDay(for: d)) / 3600 }

    func testHoursOutsideWorkHoursAreMeant() {
        let p = prefs([PlanRule(text: "Economics after 6", goalId: econ.id, from: 1080)])
        XCTAssertEqual(p.following(goalId: econ.id)?.hours(on: at(0, 0), calendar: cal), WorkHours(startMinute: 1080, endMinute: 1380))
        XCTAssertNil(p.following(goalId: gym.id), "other work isn't touched")
        XCTAssertNil(p.following())
        XCTAssertEqual(prefs([PlanRule(text: "Before 9", goalId: gym.id, to: 540)]).following(goalId: gym.id)?.hours(on: at(0, 0), calendar: cal),
                       WorkHours(startMinute: 360, endMinute: 540))
        XCTAssertEqual(prefs([PlanRule(text: "After 10", from: 600)]).following()?.hours(on: at(0, 0), calendar: cal), WorkHours(startMinute: 600, endMinute: 1020))
        XCTAssertEqual(prefs([PlanRule(text: "Late", goalId: gym.id, from: 1350)]).following(goalId: gym.id)?.hours(on: at(0, 0), calendar: cal),
                       WorkHours(startMinute: 1350, endMinute: 1440))
    }

    func testDaysOffAndNamedDays() {
        let weekend = prefs([PlanRule(text: "Gym on Saturday mornings", goalId: gym.id, from: 480, to: 720, days: [7], offDays: [1, 2, 3, 4, 5, 6])])
        XCTAssertEqual(weekend.following(goalId: gym.id)?.workDays, [7])
        let friday = prefs([PlanRule(text: "No gym on Fridays", goalId: gym.id, offDays: [6])])
        XCTAssertEqual(friday.following(goalId: gym.id)?.workDays, [2, 3, 4, 5])
        // Two rules for the same work both count.
        let both = prefs([PlanRule(text: "a", goalId: gym.id, from: 1080), PlanRule(text: "b", goalId: gym.id, offDays: [6])]).following(goalId: gym.id)
        XCTAssertEqual(both?.workDays, [2, 3, 4, 5])
        XCTAssertEqual(both?.hours(on: at(0, 0), calendar: cal).startMinute, 1080)
        // Hours that can't both hold leave no day, never the wrong one.
        XCTAssertEqual(prefs([PlanRule(text: "a", from: 1080), PlanRule(text: "b", to: 600)]).following()?.workDays, [])
    }

    func testTheClosestRuleWins() {
        let task = TaskItem(title: "Essay", goalId: econ.id)
        let p = prefs([PlanRule(text: "all", from: 600), PlanRule(text: "goal", goalId: econ.id, from: 1080), PlanRule(text: "task", taskId: task.id, to: 720)])
        XCTAssertEqual(p.following(goalId: econ.id, taskId: task.id)?.hours(on: at(0, 0), calendar: cal).endMinute, 720)
        XCTAssertEqual(p.following(goalId: econ.id, taskId: UUID())?.hours(on: at(0, 0), calendar: cal).startMinute, 1080)
        XCTAssertEqual(p.following(goalId: gym.id)?.hours(on: at(0, 0), calendar: cal).startMinute, 600)
    }

    func testReplanKeepsAMissedEveningInTheEvening() throws {
        let rule = PlanRule(text: "Economics after 6", goalId: econ.id, from: 1080)
        let study = TaskItem(title: "Fiscal policy", goalId: econ.id, estimateMinutes: 60), other = TaskItem(title: "Invoice", estimateMinutes: 30)
        let missed = Block(title: study.title, taskId: study.id, goalId: econ.id, start: at(0, 18), end: at(0, 19))
        let missedOther = Block(title: other.title, taskId: other.id, start: at(0, 15), end: at(0, 15.5))
        let later = Block(title: "Economics", goalId: econ.id, start: at(1, 20), end: at(1, 21))
        let blocks = [missed, missedOther, later]
        let set = Planner.replanDay(input: input([rule], now: at(1, 9), tasks: [study, other], blocks: blocks)).changeSet
        let moved = try XCTUnwrap(set.ops.first { $0.before?.id == missed.id }?.after)
        XCTAssertEqual(moved.start, at(1, 18))
        XCTAssertEqual(set.ops.first { $0.before?.id == missedOther.id }?.after?.start, at(1, 9), "work without a rule still uses the day")
        XCTAssertFalse(set.ops.contains { $0.before?.id == later.id }, "an evening the rule allows is not out of hours")
        // The evening is full: the next evening, never the morning.
        let full = ExternalEvent(id: "e", calendarId: "c", calendarTitle: "c", title: "Concert", start: at(1, 17.5), end: at(1, 23), isAllDay: false, isPrivate: false)
        let next = Planner.replanDay(input: input([rule], now: at(1, 9), tasks: [study, other], blocks: [missed], events: [full])).changeSet
        XCTAssertEqual(next.ops.first?.after?.start, at(2, 18))
    }

    func testPlanWeekKeepsToTheRule() {
        let rules = [PlanRule(text: "Economics after 6", goalId: econ.id, from: 1080), PlanRule(text: "No gym Friday", goalId: gym.id, offDays: [6])]
        let tasks = (0..<4).map { TaskItem(title: "Topic \($0)", goalId: econ.id, estimateMinutes: 60) } + (0..<5).map { TaskItem(title: "Session \($0)", goalId: gym.id, estimateMinutes: 60) }
        let ops = Planner.planWeek(input: input(rules, now: at(0, 8), tasks: tasks)).changeSet.ops.compactMap(\.after)
        XCTAssertEqual(ops.filter { $0.goalId == econ.id }.count, 4)
        XCTAssertTrue(ops.filter { $0.goalId == econ.id }.allSatisfy { hour($0.start) >= 18 && hour($0.end) <= 23 })
        XCTAssertEqual(ops.filter { $0.goalId == gym.id }.count, 5)
        XCTAssertTrue(ops.filter { $0.goalId == gym.id }.allSatisfy { cal.component(.weekday, from: $0.start) != 6 && hour($0.end) <= 17 })
    }

    func testReplacingAndDescribing() {
        let a = PlanRule(text: "After 6", goalId: econ.id, from: 1080), b = PlanRule(text: "After 7", goalId: econ.id, from: 1140)
        XCTAssertTrue(a.isReplaced(by: b))
        XCTAssertFalse(a.isReplaced(by: PlanRule(text: "After 7", goalId: gym.id, from: 1140)))
        XCTAssertFalse(PlanRule(text: "Nothing hard in a row").isReplaced(by: PlanRule(text: "After 7", from: 1140)))
        XCTAssertFalse(PlanRule(text: "x", from: 600, days: [2]).isReplaced(by: PlanRule(text: "y", from: 700, days: [3])))
        TimeFormat.styleOverride = .twentyFour
        defer { TimeFormat.styleOverride = nil }
        XCTAssertEqual(a.times(), "After 18:00")
        XCTAssertEqual(PlanRule(text: "", from: 480, to: 720, days: [7], offDays: [6]).times(), "08:00 to 12:00 on Sat. Not on Fri")
        XCTAssertEqual(PlanRule(text: "Nothing hard in a row").times(), "")
    }

    func testOlderPlannersStillOpen() throws {
        var s = AppSettings()
        s.planner.savedRules = [PlanRule(text: "After 6", from: 1080)]
        XCTAssertEqual(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(s)).planner.savedRules, s.planner.savedRules)
        XCTAssertNil(try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(AppSettings())).planner.savedRules)
    }
}

/// Rules that can both hold are both kept; a newer one replaces only what truly conflicts.
final class PlanRuleKeepingTests: XCTestCase {
  private func keep(_ rules: [PlanRule]) -> [PlanRule] {
    var d = AppData()
    for r in rules {
      var e = EditOp(kind: .rule, subject: "", before: "", after: r.text, reason: "")
      e.rule = r
      _ = e.apply(to: &d, now: Date())
    }
    return d.settings.planner.savedRules ?? []
  }
  private let evenings = PlanRule(text: "only study after 6pm", from: 1080)
  private let fridays = PlanRule(text: "no study on Fridays", offDays: [6])

  func testRulesThatCanBothHoldAreKept() {
    for order in [[evenings, fridays], [fridays, evenings]] {
      let saved = keep(order)
      XCTAssertEqual(saved.count, 2)
      var prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1080))
      prefs.savedRules = saved
      let out = prefs.following()
      XCTAssertEqual(out?.workDays.contains(6), false)
      XCTAssertEqual(out?.weekdayHours?[2]?.startMinute, 1080)
    }
    XCTAssertEqual(keep([evenings, PlanRule(text: "finish by 9pm", to: 1260)]).count, 2)
  }

  func testOnlyTheConflictingDaysChange() throws {
    let saved = keep([evenings, fridays, PlanRule(text: "Fridays from 10 is fine now", from: 600, days: [6])])
    XCTAssertEqual(saved.count, 2)
    XCTAssertEqual(saved.first?.days, [1, 2, 3, 4, 5, 7])
    XCTAssertEqual(saved.first?.from, 1080)
    XCTAssertEqual(saved.last?.from, 600)
    var prefs = PlannerPreferences(workDays: [2, 3, 4, 5, 6], hours: WorkHours(startMinute: 540, endMinute: 1080))
    prefs.savedRules = saved
    XCTAssertEqual(prefs.following()?.workDays.contains(6), true)
    XCTAssertEqual(prefs.following()?.weekdayHours?[6]?.startMinute, 600)
  }

  func testNewHoursStillReplace() {
    XCTAssertEqual(keep([evenings, PlanRule(text: "only study after 7pm", from: 1140)]).map(\.from), [1140])
    XCTAssertEqual(keep([evenings, PlanRule(text: "mornings only, before 9", to: 540)]).map(\.to), [540])
    let tue = PlanRule(text: "only on Tuesdays", offDays: [1, 2, 4, 5, 6, 7])
    XCTAssertEqual(keep([tue, PlanRule(text: "only on Wednesdays", offDays: [1, 2, 3, 5, 6, 7])]).map(\.text), ["only on Wednesdays"])
  }

  func testRulesThatReadAlikeButNameOtherDaysAreBothKept() {
    XCTAssertEqual(keep([PlanRule(text: "no study on Mondays", offDays: [2]), fridays]).count, 2)
    XCTAssertEqual(keep([PlanRule(text: "nothing hard on Mondays"), PlanRule(text: "nothing hard on Fridays")]).count, 2)
    XCTAssertEqual(keep([PlanRule(text: "gym after 6pm on Mondays", from: 1080, days: [2]), PlanRule(text: "gym after 7pm on Tuesdays", from: 1140, days: [3])]).count, 2)
  }

  /// A goal with hours of its own still keeps to the rules about everything, unless it names that day.
  func testRulesAboutEverythingHoldForAGoalWithItsOwnRule() {
    let goal = UUID()
    var prefs = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 540, endMinute: 1320))
    prefs.savedRules = [PlanRule(text: "nothing on Sundays", offDays: [1]), PlanRule(text: "nothing after 9pm", to: 1260),
                        PlanRule(text: "study after 6pm", goalId: goal, from: 1080)]
    let out = prefs.following(goalId: goal)
    XCTAssertEqual(out?.workDays.contains(1), false)
    XCTAssertEqual(out?.weekdayHours?[2]?.startMinute, 1080)
    XCTAssertEqual(out?.weekdayHours?[2]?.endMinute, 1260)
    prefs.savedRules![2].days = [1]
    XCTAssertEqual(prefs.following(goalId: goal)?.workDays.contains(1), true)
  }
}
