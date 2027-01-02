import AppKit
import XCTest
import DoBearCore
import DoBearPlanner
@testable import DoBear

@MainActor final class PlannerTermTests: XCTestCase {
  private let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  private let cal = AppCalendar.current
  private var seed: UInt64 = 44203
  private func roll(_ n: Int) -> Int {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return Int(seed >> 32) % n
  }
  private func at(_ d: Int, _ h: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 11, day: 23 + d, hour: h))!
  }
  override func setUp() async throws {
    _ = NSApplication.shared
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    AppClock.override = at(0, 9)
  }
  override func tearDown() async throws {
    CalendarSelection.shared.clear()
    AppClock.override = nil
    try FileManager.default.removeItem(at: dir)
  }
  private func world(_ name: String = "store") -> AppEnvironment {
    let e = AppEnvironment(store: DataStore(fileURL: dir.appendingPathComponent(name + ".json"), buildTag: nil))
    e.calendarService = nil; e.remindersService = nil; e.sync.notesService = nil
    e.selectedDate = AppClock.now
    return e
  }
  private func same<T: Encodable>(_ a: T, _ b: T) -> Bool {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return (try! encoder.encode(a)) == (try! encoder.encode(b))
  }
  private func setup(_ e: AppEnvironment) {
    e.store.mutate(undoable: false) {
      $0.settings.planner = PlannerPreferences(workDays: Set(1...7), hours: WorkHours(startMinute: 540, endMinute: 1020), bufferMinutes: 0)
      $0.settings.planner.mealsOff = true
    }
  }
  func testMoveMustKeepUnplaceableSlotBusy() async {
    let e = world(); setup(e)
    let long = Block(title: "Field trip", start: at(0, 9), end: at(0, 18))
    let small = Block(title: "Read", start: at(1, 12), end: at(1, 13))
    e.store.mutate { $0.blocks = [long, small] }
    CalendarSelection.shared.set(["b" + long.id.uuidString, "b" + small.id.uuidString])
    CalendarSelectionActions.moveToNextFreeSlot(env: e)
    XCTAssertGreaterThanOrEqual(e.store.block(small.id)!.start, long.end)
  }
  func testMoveMustWarnBeforeMissingExam() async {
    AppClock.override = at(0, 23)
    let e = world(); setup(e)
    let t = TaskItem(title: "Submit", dueDate: at(0))
    let b = Block(title: t.title, taskId: t.id, start: at(0, 10), end: at(0, 11))
    e.store.mutate { $0.tasks = [t]; $0.blocks = [b] }
    CalendarSelection.shared.set(["b" + b.id.uuidString])
    CalendarSelectionActions.moveToNextFreeSlot(env: e)
    XCTAssertTrue(e.store.block(b.id)!.start < at(1) || e.notice != nil)
  }
  private func lecture(_ day: Int, full: Bool = false) -> ExternalEvent {
    ExternalEvent(id: "uni/\(day)", calendarId: "uni", calendarTitle: "Uni", title: "Lecture",
                  start: at(day, full ? 9 : 11), end: at(day, full ? 17 : 12), isAllDay: false, isPrivate: false)
  }

  func testThreeTermsAtEveryHour() async {
    var proposals = 0, late = 0, unnamed = 0
    for w in 0..<56 {
      let day = 7*w, hour = w % 24, full = w >= 32
      AppClock.override = at(day,hour)
      let e = world("term\(w)"); setup(e)
      let g = Goal(title: "Exam", now: at(day-7))
      let events = (0..<21).filter { full || $0 % 2 == 0 }.map { lecture(day+$0,full:full) }
      e.events = events
      let tasks = (0..<8).map { i in
        TaskItem(title: "\(i)", goalId: g.id, estimateMinutes: 30 * (1+roll(4)), dueDate: at(day+7+i%6), now: at(day-7))
      }
      let missed = Block(title: "Study", taskId: tasks[0].id, goalId: g.id, start: at(day-1,9), end: at(day-1,9)+Double(tasks[0].estimateMinutes*60))
      e.store.mutate(undoable:false) { data in
        data.tasks = tasks; data.goals = [g]; data.blocks = [missed]
        data.habits = [Habit(title:"Gym",reminderMinute:540)]
      }
      let p = e.planner, original = e.store.data
      let week = p.plan(.week(at(day+7)),.coming).changeSet
      var plans = [week,p.plan(.week(at(day+7)),.pick).changeSet,e.planDay().changeSet,e.replanDayPlan().changeSet,p.plan(.today,.fill).changeSet]
      if let fill = p.lightDay(reflections:[])?.plan { plans.append(fill) }
      let slots = CalendarSelectionMath.nextFreeSlots(for:[missed],input:e.input(DateInterval(start: AppClock.now,end:at(day+15))))
      if let s = slots[missed.id] {
        XCTAssertGreaterThanOrEqual(s,AppClock.now)
        XCTAssertFalse(events.contains { $0.start < s+missed.duration && $0.end > s })
      }
      XCTAssertEqual(e.store.data.blocks,original.blocks)
      XCTAssertEqual(e.store.data.tasks,original.tasks)
      for (index,plan) in plans.enumerated() {
        proposals += 1
        let placed = plan.ops.compactMap(\.after).sorted { $0.start < $1.start }
        for (a,b) in zip(placed,placed.dropFirst()) { XCTAssertLessThanOrEqual(a.end,b.start) }
        for b in placed {
          XCTAssertGreaterThanOrEqual(b.start,AppClock.now)
          XCTAssertGreaterThanOrEqual(cal.component(.hour,from:b.start),9)
          XCTAssertLessThanOrEqual(b.end,cal.startOfDay(for:b.start)+17*3600)
          XCTAssertFalse(events.contains { $0.start < b.end && $0.end > b.start })
        }
        for t in tasks.dropFirst() {
          let own = placed.filter { $0.taskId == t.id }
          XCTAssertLessThanOrEqual(own.reduce(0){$0+$1.minutes},t.estimateMinutes)
          if own.contains(where: { $0.end > t.dueDate!+86400 }) { late += 1 }
          if index == 0 && own.isEmpty && !(plan.notPlaced ?? []).contains(t.id) { unnamed += 1 }
        }
        if !plan.ops.isEmpty {
          _ = e.store.apply(plan)
          _ = e.store.undo()
          XCTAssertEqual(e.store.blocks.map(\.start),[missed.start])
          XCTAssertEqual(e.store.tasks,original.tasks)
        }
      }
      let text = week.ops.compactMap(\.after).sorted { $0.start < $1.start }.map { b in
        let m = Int(b.start.timeIntervalSince(at(day+7))/60)
        return "\(m/1440).\(m%1440/60):\(m%60)=\(b.title)/\(b.minutes)"
      }
      print("W\(w)",text.joined(separator:" "), "out", week.notPlaced?.count ?? 0)
    }
    XCTAssertEqual(late,0); XCTAssertEqual(unnamed,0)
    print("Plans",proposals,"late",late,"unnamed",unnamed)
  }

  func testYearOfChangingGoals() async {
    var e = world(); setup(e)
    let terms = (0..<4).map { Season(title:"Term \($0)",start:at(91*$0),end:at(91*$0+91)) }
    var goals = [Goal](), tasks = [TaskItem]()
    for term in terms {
      for i in 0..<8 {
        var g = Goal(seasonId:term.id,title:"\(term.title) G\(i)",now:at(0))
        g.weeklyHours = Double(1+roll(3)); g.startDate = term.start; g.endDate = term.end-86400
        goals.append(g)
        tasks.append(TaskItem(title:"Practice",goalId:g.id,estimateMinutes:45,routine:FlexibleRoutine(timesPerWeek:2,minutes:45),now:at(0)))
        tasks.append(TaskItem(title:"Paper",goalId:g.id,estimateMinutes:540,dueDate:term.end-86400,now:at(0)))
      }
    }
    e.store.mutate { $0.seasons = terms; $0.goals = goals; $0.tasks = tasks; $0.habits = [Habit(title:"Gym",reminderMinute:540)] }
    var count = 0, reopens = 0, oldRoutine = 0
    for w in 0..<52 {
      AppClock.override = at(7*w,8); e.selectedDate = AppClock.now
      let offset = w/13*8
      e.store.mutate { data in
        switch w%13 {
        case 2: data.goals[offset].pausedAt = AppClock.now
        case 4: data.goals[offset+1].archived = true
        case 6: data.goals[offset+2].deletedAt = AppClock.now
        case 8: data.goals[offset].pausedAt = nil
        case 10: data.goals[offset+3].endDate = at(7*w+30)
        default: break
        }
      }
      let plan = e.planner.plan(.week(AppClock.now),.pick).changeSet
      for b in plan.ops.compactMap(\.after) {
        guard let id = b.goalId, let g = e.store.data.goals.first(where: { $0.id == id }) else { continue }
        XCTAssertFalse(g.isPaused || g.archived || g.isDeleted,"week \(w) \(g.title)")
        if g.seasonId != terms[w/13].id { oldRoutine += 1; XCTAssertTrue(b.kind == .routine || e.store.blocks.contains { $0.taskId == b.taskId }, "an old season only keeps work already booked") }
        count += 1
      }
      _ = e.store.apply(plan)
      if roll(5) == 0 {
        let old = e.store.data
        e.store.saveNow(); e = world(); reopens += 1
        XCTAssertTrue(same(e.store.data.blocks,old.blocks) && same(e.store.data.goals,old.goals) && same(e.store.data.tasks,old.tasks))
      }
    }
    print("Year placements",count,"old",oldRoutine,"reopens",reopens)
    XCTAssertGreaterThan(count,52)
  }

  func testRoutineStopsAfterExamTerm() async {
    let e = world(); setup(e)
    let term = Season(title:"Autumn", start:at(-91), end:at(0))
    var g = Goal(seasonId:term.id,title:"Exam",now:at(-91))
    g.endDate = at(-1)
    let t = TaskItem(title:"Practice",goalId:g.id,routine:FlexibleRoutine(timesPerWeek:1,minutes:30),now:at(-91))
    e.store.mutate { $0.seasons = [term]; $0.goals = [g]; $0.tasks = [t] }
    XCTAssertFalse(e.planner.plan(.week(at(0)),.pick).changeSet.ops.contains { $0.after?.taskId == t.id })
  }
  // Q5 deliberately parks tasks before Keep. Pin down the scope of that exception.
  func testNoRoomOnlyParksBeforeKeep() async {
    let e = world(); setup(e)
    let t = TaskItem(title:"File form",estimateMinutes:30,dueDate:at(0),now:at(-1))
    e.events = [lecture(0,full:true)]
    e.store.mutate { $0.tasks = [t] }
    e.present(e.planDay())
    XCTAssertEqual(e.store.data.notPlaced,[t.id])
    XCTAssertEqual(e.store.tasks,[t])
    XCTAssertTrue(e.store.blocks.isEmpty)
  }

  func testFillAtEveryHour() async {
    var offers = 0
    for hour in 0..<24 {
      AppClock.override = at(hour,hour)
      let e = world("fill\(hour)"); setup(e)
      let t = TaskItem(title:"Revise",estimateMinutes:45,dueDate:at(hour+1),now:at(-1))
      e.store.mutate { $0.tasks = [t] }
      e.events = [lecture(hour)]
      if let plan = e.planner.lightDay(reflections:[])?.plan {
        offers += 1
        XCTAssertTrue(e.store.blocks.isEmpty)
        let blocks = plan.ops.compactMap(\.after)
        XCTAssertEqual(blocks.count,1)
        for b in blocks {
          XCTAssertGreaterThanOrEqual(b.start,max(AppClock.now,at(hour,9)))
          XCTAssertLessThanOrEqual(b.end,at(hour,17))
          XCTAssertTrue(b.end <= at(hour,11) || b.start >= at(hour,12))
        }
        _ = e.store.apply(plan); _ = e.store.undo()
        XCTAssertTrue(e.store.blocks.isEmpty)
      }
      e.events = [lecture(hour,full:true)]
      XCTAssertNil(e.planner.lightDay(reflections:[]))
    }
    XCTAssertGreaterThan(offers,0)
    print("Fill offers",offers)
  }
}
