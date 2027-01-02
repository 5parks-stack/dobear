import XCTest
@testable import DoBear
@testable import DoBearCore
@testable import DoBearAI // Local nudge values and the deterministic catch-up wrapper only.
import DoBearPlanner
import DoBearFocus

/// All fixtures are local. No AppEnvironment.start(), provider, EventKit read or real store.
@MainActor final class OfflinePlanningAuditTests: XCTestCase {
  private var env: AppEnvironment!
  private var folder: URL!
  private var monday: Date!
  private var originalPreferences: PlannerPreferences!
  private var originalClock: Date?
  private var store: DataStore { env.store }
  private var cal: Calendar { env.calendar }
  private var now: Date { AppClock.now }
  private var pending: ChangeSet? { store.pendingChangeSet }
  private var season: Season { store.data.seasons[0] }

  override func setUp() async throws {
    print("CASE",name)
    originalPreferences = AppCalendar.preferences
    originalClock = AppClock.override
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("offline-calendar-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    monday = AppCalendar.current.date(from: DateComponents(year: 2027, month: 1, day: 11))!
    AppClock.override = monday.addingTimeInterval(8 * 3600)
    let db = DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil)
    env = AppEnvironment(store: db)
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    env.selectedDate = now
    db.mutate(undoable: false) { d in
      d.settings.ai.enabled = false
      d.settings.onboardingCompleted = true
      d.settings.focus.showFloatingWidget = false
      d.settings.focus.defaultBlocking = .off
      d.settings.planner = PlannerPreferences(workDays: [2,3,4,5,6], hours: WorkHours(startMinute: 540, endMinute: 1020),
        deepWorkStartMinute: 540, deepWorkEndMinute: 720, bufferMinutes: 0, freezeHorizonMinutes: 0)
      d.settings.planner.avoidsMeals = false
      d.settings.planner.answerPlanning()
      d.seasons = [Season(title: "Winter", start: at(-14), end: at(70))]
    }
  }

  override func tearDown() async throws {
    XCTAssertFalse(store.settings.ai.enabled)
    XCTAssertTrue(store.data.aiLog.isEmpty)
    if env.engine.session != nil { env.engine.cancel() }
    store.propose(nil)
    store.saveNow()
    env = nil
    AppClock.override = originalClock
    AppCalendar.preferences = originalPreferences
    try FileManager.default.removeItem(at: folder)
  }

  private func at(_ day: Int, _ hour: Int = 0, _ minute: Int = 0) -> Date {
    let d = cal.date(byAdding: .day, value: day, to: monday)!
    return cal.date(byAdding: .minute, value: hour * 60 + minute, to: d)!
  }
  private func clock(_ day: Int, _ hour: Int, _ minute: Int = 0) {
    AppClock.override = at(day, hour, minute)
    env.selectedDate = now
  }
  private func label(_ d: Date) -> String {
    String(format: "%+dd %02d:%02d", cal.dateComponents([.day], from: monday, to: cal.startOfDay(for: d)).day!,
           cal.component(.hour, from: d), cal.component(.minute, from: d))
  }
  private func task(_ title: String, _ minutes: Int, _ due: Date? = nil, _ goal: Goal? = nil) -> TaskItem {
    TaskItem(title: title, goalId: goal?.id, estimateMinutes: minutes, dueDate: due, now: at(-10, 8))
  }
  private func block(_ t: TaskItem, _ start: Date, pinned: Bool = false) -> Block {
    Block(title: t.title, taskId: t.id, goalId: t.goalId, start: start,
          end: start.addingTimeInterval(Double(t.estimateMinutes * 60)), isPinned: pinned, now: at(-8))
  }
  private func protection(_ g: Goal, _ start: Date, _ end: Date) -> Block {
    var b = Block(title: "Protected", goalId: g.id, kind: .protected, start: start, end: end, now: at(-10))
    b.protectedGoalId = g.id
    return b
  }
  private func event(_ start: Date, _ end: Date, _ title: String = "Ward round") -> ExternalEvent {
    ExternalEvent(id: UUID().uuidString, calendarId: "invented", calendarTitle: "Away", title: title, start: start,
                  end: end, isAllDay: false, isPrivate: true)
  }
  private func seed(_ tasks: [TaskItem], _ blocks: [Block] = [], _ goals: [Goal] = [], _ events: [ExternalEvent] = []) {
    store.mutate(undoable: false) { $0.tasks = tasks; $0.blocks = blocks; $0.goals = goals }
    env.events = events
  }
  private func focus(_ b: Block, _ minutes: Int) -> FocusSession {
    var s = FocusSession(title: b.title, blockId: b.id, taskId: b.taskId, goalId: b.goalId, start: b.start,
                         plannedMinutes: b.minutes, blocking: .off, now: b.start)
    s.end = b.start.addingTimeInterval(Double(minutes * 60))
    return s
  }
  private func show(_ action: String, _ plan: ChangeSet?) {
    let slots = (plan?.ops ?? []).map { op in
      let b = op.after ?? op.before!
      return "\(op.kind) \(b.title) \(label(b.start)) \(b.minutes)m [\(op.reason)]"
    }
    print("PLAN \(action) | \(slots.joined(separator: " / ")) | parked \(plan?.notPlaced?.count ?? 0) | \(plan?.summary ?? "-")")
  }
  private func nudge(_ t: TaskItem, _ b: Block? = nil) -> Nudge {
    Nudge(id: t.id.uuidString, kind: b == nil ? .overdueTask : .missedBlock, title: t.title, detail: "",
          actions: [.bookSlot], fact: CoachFact(text: t.title, plainText: t.title), blockID: b?.id, taskID: t.id,
          goalID: t.goalId, weight: 1)
  }
  /// Compare unchanged snapshots at every independent entry point. A generated Book request
  /// represents the button handler, not evidence that a card was actually visible.
  @discardableResult private func compare(_ t: TaskItem, _ b: Block? = nil) -> [String: ChangeSet] {
    var plans = ["Today": env.planDay().changeSet, "Week": env.planner.plan(.week(now), .pick).changeSet,
                 "Replan": env.replanDayPlan().changeSet,
                 "Catch": CatchUp.plan(store.data, blocks: store.blocks, events: env.events, preferences: store.settings.planner, now: now)]
    plans["Fill"] = env.planner.lightDay(reflections: store.data.reflections)?.plan
    plans["Book"] = CoachProactive.shared.bookChange(nudge(t, b), env: env)
    for key in ["Today","Week","Replan","Catch","Fill","Book"] { show(key, plans[key]) }
    let first = FindTime.candidates(for: t, input: env.liveInput(DateInterval(start: now, end: at(7))), limit: 1).first
    print("FIND \(t.title) | \(first?.chunks.first.map { label($0.start) } ?? "none") | \(first?.reason ?? "-")")
    XCTAssertEqual(plans["Replan"]?.ops, plans["Catch"]?.ops)
    return plans
  }

  func testCallsForSchoolAndClientAreDistinct() {
    var a = task("Call", 20, at(0,12)), b = task("Call", 20, at(4,16))
    a.notes = "School office"; b.notes = "Client in Leeds"
    seed([a,b])
    let p = compare(a)
    for k in ["Today","Week"] {
      XCTAssertEqual(p[k]?.ops.compactMap(\.after).sorted { $0.start < $1.start }.compactMap(\.taskId), [a.id,b.id], k)
    }
  }

  func testExamEveWithNoPreparationTime() {
    clock(0,16)
    var g = Goal(seasonId: season.id, title: "Architecture")
    g.kind = .outcome
    let t = task("Past paper", 60, at(0,17), g)
    seed([t], [], [g], [event(now, at(0,17))])
    store.mutate(undoable: false) { $0.milestones = [Milestone(goalId: g.id, title: "Viva", dueDate: at(1,9), isPinned: true)] }
    for (k,p) in compare(t) {
      XCTAssertFalse(p.ops.contains { $0.after.map { $0.end > at(1) } == true }, "\(k) after exam cutoff")
    }
    XCTAssertTrue(FindTime.candidates(for: t, input: env.liveInput(env.restOfWeek)).isEmpty)
  }

  func testBidWinsTheLastGapBeforeClosing() {
    let g = Goal(seasonId: season.id, title: "Portfolio")
    let t = task("Polish screenshots", 90, nil, g), bid = task("Submit bid", 90, at(0,10,30))
    let b = block(t,at(-1,11))
    seed([t,bid], [b], [g], [event(at(0,10,30),at(0,17))])
    let p = compare(bid)
    for k in ["Today","Week"] {
      XCTAssertEqual(p[k]?.ops.compactMap(\.after).first { $0.taskId == bid.id }?.start, at(0,9), k)
    }
  }

  func testSecondPassStillNamesTheImpossibleTender() {
    let t = task("Receipts", 30), bid = task("Send signed bid", 180, at(0,11))
    seed([t,bid], [block(t,at(-1,12))], [], [event(at(0,11),at(0,17))])
    let p = compare(bid)
    XCTAssertTrue(p["Today"]?.notPlaced?.contains(bid.id) == true)
  }

  func testDifferentListsSameCallSameTime() {
    let family = TaskList(name: "Family"), firm = TaskList(name: "Firm")
    var a = task("Call", 15, at(0,14)), b = task("Call", 15, at(0,14))
    a.listId = family.id; b.listId = firm.id
    seed([a,b])
    store.mutate(undoable: false) { $0.taskLists = [family,firm] }
    let plans = compare(a)
    for k in ["Today","Week"] { XCTAssertEqual(plans[k]?.ops.count, 2, k) }
  }

  func testBookedGoalCopyIsNotASecondDeliverable() {
    let g = Goal(seasonId: season.id, title: "Books")
    let a = task("File VAT", 45, at(2,15), g), b = task("File VAT", 45, at(2,15), g)
    seed([a,b], [block(a,at(1,10))], [g])
    for (k,p) in compare(b) where k != "Book" {
      XCTAssertFalse(p.ops.contains { $0.after?.taskId == b.id }, k)
    }
  }

  func testUndatedPracticeTwiceOnDifferentDays() {
    let g = Goal(seasonId: season.id, title: "Scales")
    let a = task("F minor", 30, nil, g), b = task("F minor", 30, nil, g)
    seed([a,b], [], [g])
    let p = compare(a)
    XCTAssertEqual(p["Today"]?.ops.count, 1)
    XCTAssertEqual(Set((p["Week"]?.ops.compactMap(\.after) ?? []).map { cal.startOfDay(for: $0.start) }).count, 2)
  }

  private func eventCase(_ title: String, missed: Bool = false, useful: Bool = false) {
    let t = task(title, 45, at(-2,10)), b = block(t,at(-2,10))
    let live = task("Send timesheet", 30, at(0,15))
    seed([t,live], missed ? [b] : [])
    store.updateSettings { $0.planner.leavePastEventsAlone = true }
    let cards = CoachProactive.shared.nudges(env)
    print("CARDS", cards.map { $0.title + " " + $0.detail })
    let plans = compare(t, missed ? b : nil)
    for (k,p) in plans where !useful || ["Today","Week","Book"].contains(k) {
      XCTAssertEqual(p.ops.contains { $0.after?.taskId == t.id }, useful, "\(title) via \(k)")
    }
    if useful {
      XCTAssertTrue(cards.contains { $0.taskID == t.id && $0.actions.contains(.bookSlot) },title)
      XCTAssertFalse(FindTime.candidates(for:t,input:env.liveInput(env.restOfWeek)).isEmpty,title)
    } else {
      XCTAssertFalse(cards.contains { $0.taskID == t.id && $0.actions.contains(.bookSlot) })
      XCTAssertFalse(env.missedItems.contains { $0.block.taskId == t.id && $0.suggested != nil })
      XCTAssertTrue(FindTime.candidates(for: t, input: env.liveInput(env.restOfWeek)).isEmpty)
    }
  }

  func testExpiredExamNeverBookedFromReminder() { eventCase("Statistics Final exam") }
  func testMissedFlightNumberIsNotPortableWork() { eventCase("Flight AI 101 BOM to LHR", missed: true) }
  func testInterviewWithNamedCompanyHasPassed() { eventCase("Interview with Acme", missed: true) }
  func testElapsedDentistAppointment() { eventCase("Dentist appointment", missed: true) }
  func testLateWorkStillUsefulToRecruiter() { eventCase("Summarise interview", useful: true) }
  func testLateEssayStillUsefulToStudent() { eventCase("Finish essay about an interview", useful: true) }

  func testPinnedLabIsAnUpperBoundForPrep() {
    let prep = task("Sterilise slides", 120)
    var lab = task("Lab practical", 60); lab.dependsOn = [prep.id]
    seed([prep,lab], [block(prep,at(-1,11)), block(lab,at(0,10),pinned:true)], [], [event(at(0,11),at(0,13))])
    for (k,p) in compare(prep,store.blocks.first) where ["Replan","Catch","Week","Today"].contains(k) {
      XCTAssertFalse(p.ops.contains { $0.after?.taskId == prep.id && $0.after!.end > at(0,10) }, k)
      XCTAssertTrue(p.notPlaced?.contains(prep.id) == true || p.summary.contains("Lab"), k)
    }
  }

  func testLowEnergyCannotCancelTheOnlyDueShift() {
    store.updateSettings { $0.planner.workDays = [2]; $0.planner.hours = WorkHours(startMinute: 1080,endMinute: 1320) }
    let t = task("Finish bid",120,at(7,21))
    seed([t],[block(t,at(7,18))])
    let p = env.planner.eveningOff(env.nextWeekRange)
    show("Low energy",p)
    XCTAssertFalse(p?.ops.contains { $0.before?.taskId == t.id } ?? false)
  }

  func testImpossibleMondayReportVisibleOnFriday() {
    clock(4,17)
    let t = task("Print report",60,at(7,9))
    let b = block(t,at(3,14))
    seed([t],[b])
    compare(t,b)
    env.replan()
    print("REVIEW",env.notice ?? "-", env.notPlacedItems.map(\.task.title),env.outsideHoursSlots(t).map { label($0.start) })
    XCTAssertTrue(env.notPlacedItems.contains { $0.id == t.id })
    XCTAssertTrue(env.notice?.contains(t.title) == true || env.notPlacedItems.contains { $0.id == t.id })
    XCTAssertFalse(env.outsideHoursSlots(t).isEmpty)
    XCTAssertTrue(store.blocks == [b])
  }

  func testPartialFocusBeforeFortyMinuteOpening() throws {
    clock(0,17)
    let t = task("Send captions",60,at(1,9,40)), b = block(t,at(0,14))
    seed([t],[b],[],[event(at(1,9,40),at(1,12))])
    store.mutate(undoable:false) { $0.sessions = [focus(b,22)] }
    let p = compare(t,b)
    for k in ["Replan","Catch","Book"] { XCTAssertEqual(p[k]?.ops.first?.after?.minutes,38,k) }
    let slot = try XCTUnwrap(env.missedItems.first?.suggested)
    print("REVIEW",label(slot.start),slot.duration/60)
    XCTAssertEqual(slot.duration,38*60)
    XCTAssertLessThanOrEqual(slot.end,t.dueDate!)
    env.rollover()
    show("Rollover",pending)
    XCTAssertEqual(pending?.ops.first?.after?.minutes,38)
  }

  func testSameTwoHoursWhenAheadAndBehind() {
    var g = Goal(seasonId: season.id, title:"Language certificate",now:at(-14))
    g.weeklyHours = 4; g.progressMeasure = .count; g.targetValue = 100
    let tasks = (1...4).map { task("Dictation \($0)",30,nil,g) }
    var minutes = [Int]()
    for count in [80.0,1.0] {
      g.progressValue = count
      seed(tasks,[],[g],[event(at(0,11),at(0,17))])
      let state = env.trajectory(g)
      print("PACE",state.status,state.expectedFraction,state.progressFraction)
      XCTAssertEqual(state.isBehind,count == 1)
      let plans = compare(tasks[0])
      minutes.append(plans["Today"]!.ops.compactMap(\.after).reduce(0) { $0+$1.minutes })
    }
    XCTAssertEqual(minutes,[90,120])
  }

  func testEssayGetsFreshHoursFormFitsAfterLunch() {
    var essay = task("Thesis argument",120,at(3,17)); essay.energy = .draining
    let form = task("Library form",20,at(0,17))
    seed([essay,form], [], [], [event(at(0,11),at(0,13),"Seminar and lunch")])
    store.updateSettings { $0.planner.answerPlanning(style:.mix,energy:true) }
    let plans = compare(essay)
    for k in ["Today","Week","Fill"] {
      let bs = plans[k]?.ops.compactMap(\.after) ?? []
      XCTAssertEqual(bs.first { $0.taskId == essay.id }?.start,at(0,9),k)
      XCTAssertTrue(bs.contains { $0.taskId == form.id && $0.start >= at(0,13) && $0.end <= at(0,17) },k)
    }
  }

  private func errands(_ tomorrow: Bool) {
    var g = Goal(seasonId:season.id,title:"Portfolio",now:at(-14))
    g.weeklyHours = 3; g.progressMeasure = .count; g.targetValue = 100; g.progressValue = 1
    let work = task("Case study",90,nil,g)
    let tasks = ["Post receipts","Buy envelopes","Collect parcel"].map { task($0,30,at(1,12)) }
    var events = [event(at(0,10,30),at(0,17))]
    if !tomorrow { events.append(event(at(1,9),at(1,17))) }
    seed([work]+tasks,[],[g],events)
    XCTAssertTrue(env.trajectory(g).isBehind)
    let p = compare(work)
    for k in ["Today","Week"] {
      let bs = p[k]?.ops.compactMap(\.after) ?? []
      XCTAssertTrue(bs.contains { $0.taskId == work.id && $0.start == at(0,9) }, k)
      if k == "Week" {
        for t in tasks {
          if tomorrow { XCTAssertTrue(bs.contains { $0.taskId == t.id && $0.start >= at(1) && $0.end <= at(1,12) }, t.title) }
          else { XCTAssertTrue(p[k]?.notPlaced?.contains(t.id) == true || p[k]?.ops.contains { $0.after?.taskId == t.id && $0.reason.contains("deadline") } == true,t.title) }
        }
      }
    }
  }
  func testBehindGoalThenTomorrowsErrands() { errands(true) }
  func testBehindGoalAndNoRoomForErrandsTomorrow() { errands(false) }

  private func longWork(_ style: WorkStyle, whole: Bool = false, reserved: Bool = false, energy: Bool = false) {
    var g = Goal(seasonId:season.id,title:"Design")
    g.weeklyHours = 8
    var t = task("Write proposal",360,at(2,15),g)
    if whole { t.keepWhole = true }
    if energy { t.energy = .draining }
    store.updateSettings { $0.planner.answerPlanning(style:style,energy:energy); $0.focus.pomodoro = .long }
    seed([t],reserved ? [protection(g,at(0,9),at(0,15))] : [],[g])
    let plans = compare(t)
    let split = !whole && style == .mix
    let parts = plans["Week"]!.ops.compactMap(\.after).sorted { $0.start < $1.start }
    XCTAssertEqual(parts.map(\.minutes),split ? [180,180] : [360])
    if split {
      XCTAssertEqual(parts.map { cal.startOfDay(for:$0.start) },[at(0),at(1)])
      // These are future, unbooked proposals. The overdue and missed-work buttons are not offered.
      XCTAssertFalse(CoachProactive.shared.nudges(env).contains { $0.taskID == t.id && $0.actions.contains(.bookSlot) })
      XCTAssertEqual(plans["Today"]?.ops.compactMap(\.after).map(\.minutes),[180])
      for k in ["Today","Fill"] where plans[k] != nil {
        XCTAssertEqual(plans[k]!.ops.compactMap(\.after).map(\.minutes),[180],k)
      }
    }
  }
  func testMixedProposalWithEnergy() { longWork(.mix,energy:true) }
  func testMixedProposalInsideProtectedMonday() { longWork(.mix,reserved:true) }
  func testSixHoursWhenFinishFirst() { longWork(.finishFirst) }
  func testSixHoursWhenExplicitlyWhole() { longWork(.mix,whole:true) }

  func testNightShiftDateOnlyAndTinyGaps() {
    clock(0,23,51)
    store.updateSettings { $0.planner.hours = WorkHours(startMinute:1320,endMinute:120); $0.planner.lateHoursCountForPreviousDay = true }
    let t = task("Check pump",5,at(0)), late = task("Handover",35,at(1,1))
    seed([t,late],[],[],[event(at(1,0,2),at(1,0,15))])
    let p = compare(t)
    let bs = p["Today"]!.ops.compactMap(\.after)
    XCTAssertTrue(bs.contains { $0.taskId == t.id && $0.start == at(0,23,55) && $0.end == at(1) })
    XCTAssertTrue(bs.contains { $0.taskId == late.id && $0.start == at(1,0,15) })
  }

  func testTravellerChangingZonesKeepsOneWindowAtLocalNine() {
    var london = Calendar(identifier:.gregorian), tokyo = london
    london.timeZone = TimeZone(identifier:"Europe/London")!
    tokyo.timeZone = TimeZone(identifier:"Asia/Tokyo")!
    let start = london.date(from:DateComponents(year:2027,month:3,day:22))!
    let rule = ProtectedRule(weekdays:[2],startMinute:540,endMinute:600,startDay:start,now:start)
    store.mutate(undoable:false) { d in
      d.protectedRules = [rule]
      ProtectedWindows.sync(&d,now:start,calendar:london)
    }
    let afterDST = store.blocks.first { london.component(.day,from:$0.start) == 29 }!
    XCTAssertEqual(london.component(.hour,from:afterDST.start),9)
    let arrival = london.date(byAdding:.day,value:3,to:start)!
    store.mutate(undoable:false) { ProtectedWindows.sync(&$0,now:arrival,calendar:tokyo) }
    let local = store.blocks.filter { tokyo.isDate($0.start,inSameDayAs:afterDST.start) }
    print("TOKYO",local.map { tokyo.component(.hour,from:$0.start) })
    XCTAssertEqual(local.map { tokyo.component(.hour,from:$0.start) },[9])
  }

  func testPrivateTaskAndPrivateMeetingStayLocal() throws {
    let g = Goal(seasonId:season.id,title:"Confidential",isPrivate:true)
    let t = task("Review care plan",30,at(0,12),g)
    seed([t],[],[g],[event(at(0,9),at(0,10,2))])
    store.updateSettings { $0.planner.bufferMinutes = 10 }
    let plans = compare(t)
    XCTAssertEqual(plans["Today"]?.ops.first?.after?.start,at(0,10,15))
    XCTAssertFalse(try XCTUnwrap(plans["Today"]?.ops.first).reason.contains("Ward round"))
  }

  func testOnlyOneChanceToSubmitTenderThisWeek() {
    let g = Goal(seasonId:season.id,title:"Portfolio")
    let loose = task("Archive photos",90,nil,g), bid = task("Submit signed tender",90,at(0,10,30))
    let events = [event(at(0,10,30),at(0,17))] + (1...4).map { event(at($0,9),at($0,17)) }
    seed([loose,bid],[block(loose,at(-1,11))],[g],events)
    let p = compare(bid)
    for k in ["Week","Today"] {
      XCTAssertTrue(p[k]!.ops.contains { $0.after?.taskId == bid.id && $0.after?.start == at(0,9) },k)
    }
  }

  func testDueReservationMustStartOnTheGrid() {
    let missed = task("Sort post",31), upload = task("Upload application",30,at(0,10,2))
    seed([missed,upload],[block(missed,at(-1,14))],[],[event(at(0,10,2),at(0,17))])
    let plans = compare(upload)
    for k in ["Week","Today"] {
      XCTAssertTrue(plans[k]!.ops.contains { $0.after?.taskId == upload.id && $0.after!.end <= upload.dueDate! },k)
    }
  }

  func testPricedAlternativesForOwner() {
    var g = Goal(seasonId:season.id,title:"Illustration")
    g.weeklyHours = 3
    let t = task("Design cover",60,at(4,16),g)
    seed([t],[protection(g,at(2,14),at(2,15))],[g])
    show("Choice A",env.planner.plan(.week(now),.pick).changeSet)
    XCTAssertEqual(env.planner.plan(.week(now),.pick).changeSet.ops.first?.after?.start,at(2,14))
    let a = task("Scan receipts",30), b = task("Update portfolio",60,nil,g)
    var early = a; early.createdAt = at(-20)
    seed([early,b],[],[g])
    show("Choice B",env.planDay().changeSet)
    var x = task("Collect by bike",45,at(0,14)), y = task("Pay courier",10,at(0,14))
    x.choiceGroupId = UUID(); y.choiceGroupId = x.choiceGroupId
    seed([x,y])
    let p = env.planDay().changeSet
    show("Choice C",p)
    XCTAssertEqual(p.ops.first?.after?.taskId,x.id)
    XCTAssertEqual(p.alternatives?.first?.others,[y.id])
    XCTAssertEqual(p.ops.count,1)
    XCTAssertEqual(p.alternatives?.count,1)
  }

  // MARK: Journeys. The clock, incoming events and settings are external inputs.
  // An introduced clash can exist until the person requests a repair. Never allow a
  // proposal or a saved change to create one. Keep the original stored state for undo.
  private func equal(_ a: AppData, _ b: AppData) -> Bool {
    UndoStep.same(a,b) && a.notPlaced == b.notPlaced && a.missedReviewedThrough == b.missedReviewedThrough
      && a.aiLog == b.aiLog && a.activity == b.activity && a.interruptedSessions == b.interruptedSessions
      && a.schemaVersion == b.schemaVersion && a.screenTimeRewards == b.screenTimeRewards && a.followUpsClosed == b.followUpsClosed
  }

  private func audit(_ scene: String, _ blocks: [Block], changed: Set<UUID>, line: UInt) {
    let work = blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.completedAt == nil && $0.end > now }
    let prefs = store.settings.planner
    let ids = Dictionary(uniqueKeysWithValues:store.tasks.map { ($0.id,$0) })
    for b in work {
      let reason = "\(scene) \(b.title) \(label(b.start))"
      for other in blocks where other.id != b.id && !other.isDeleted && other.start < b.end && b.start < other.end {
        if other.kind == .protected && other.start <= b.start && other.end >= b.end {
          if let id = b.taskId, let t = ids[id], other.releasesUnusedTime != true {
            XCTAssertTrue(ProtectedWindows.accepts(other,t,goals:store.goals,milestones:store.milestones,calendar:cal),reason,line:line)
          } else if let id = other.protectedGoalId { XCTAssertEqual(id,b.goalId,reason,line:line) }
        } else { XCTFail("\(reason) overlaps \(other.title)",line:line) }
      }
      if changed.contains(b.id) {
        let p = prefs.following(goalId:b.goalId,taskId:b.taskId) ?? prefs
        let day = cal.startOfDay(for:b.start)
        XCTAssertTrue([day,cal.date(byAdding:.day,value:-1,to:day)!].contains { d in
          let w = p.hours(on:d,calendar:cal).window(on:d,calendar:cal)
          return p.isWorking(d,calendar:cal) && w.start <= b.start && w.end >= b.end
        },reason + " violates hours or rest",line:line)
        let pad = Double(p.bufferMinutes * 60)
        for e in env.events where e.occupiesTime {
          XCTAssertFalse(e.start.addingTimeInterval(-pad) < b.end && b.start < e.end.addingTimeInterval(pad),reason+" meeting/buffer",line:line)
        }
      }
      guard let id = b.taskId else { continue }
      guard let t = ids[id] else { XCTFail(reason+" orphan",line:line); continue }
      XCTAssertFalse(t.isDone || t.status == .waiting,reason,line:line)
      if b.subtaskId == nil { XCTAssertEqual(b.title,t.title,reason,line:line) }
      if let due = t.dueDate, due >= cal.startOfDay(for:now) {
        let cap = due == cal.startOfDay(for:due) ? cal.date(byAdding:.day,value:1,to:due)! : due
        XCTAssertLessThanOrEqual(b.end,cap,reason+" late",line:line)
      }
      for step in TaskRules.blockers(t,byId:ids) {
        let prior = work.filter { $0.taskId == step.id }
        XCTAssertTrue(!prior.isEmpty && prior.allSatisfy { $0.end <= b.start }, reason+" before "+step.title,line:line)
      }
      if t.routine == nil {
        let sum = work.filter { $0.taskId == id }.reduce(0) { $0+$1.minutes }
        XCTAssertLessThanOrEqual(sum,t.estimateMinutes,reason+" duplicate allocation",line:line)
      }
      for o in work where o.taskId != id {
        if let u = o.taskId.flatMap({ids[$0]}), u.title == t.title && u.notes == t.notes && u.goalId == t.goalId &&
            u.dueDate == t.dueDate && u.listId == t.listId && u.habitId == nil && (u.dueDate != nil || cal.isDate(b.start,inSameDayAs:o.start)) {
          XCTFail(reason+" copy",line:line)
        }
      }
    }
    for b in blocks where changed.contains(b.id) && !b.isDeleted && b.completedAt == nil && !b.kind.isReservation {
      XCTAssertGreaterThanOrEqual(b.start,now,scene+" new time in past",line:line)
      XCTAssertGreaterThan(b.end,b.start,scene,line:line)
    }
  }

  private func step(_ name: String, undo: Bool = false, deleting: Set<UUID> = [], line: UInt = #line, _ action: () -> Void) {
    let before = store.data, waiting = pending
    env.notice = nil
    action()
    let after = store.data
    let changes = store.blocks.filter { b in !before.blocks.contains { $0.id == b.id && !$0.isDeleted && $0.start == b.start && $0.end == b.end } }
    let added = Set(changes.map(\.id))
    print("STEP \(name) @ \(label(now)) | \(env.notice ?? "-") |",changes.map { "\($0.title) \(label($0.start)) \($0.minutes)m" })
    XCTAssertFalse(after.settings.ai.enabled,line:line)
    XCTAssertTrue(after.aiLog.isEmpty,line:line)
    XCTAssertEqual(FiguresCheck(env).wrong,[],name,line:line)
    XCTAssertTrue(Set(before.tasks.filter { !$0.isDeleted }.map(\.id)).subtracting(deleting).isSubset(of:Set(store.tasks.map(\.id))),name+" task lost",line:line)
    audit(name,store.blocks,changed:added,line:line)
    if let p = pending, p != waiting {
      show(name,p)
      XCTAssertFalse(p.ops.contains { $0.reason.isEmpty },name,line:line)
      audit(name+" preview",p.applied(to:store.blocks),changed:Set(p.ops.compactMap(\.after?.id)),line:line)
      XCTAssertEqual(before.blocks,after.blocks,name+" changed before Keep",line:line)
    }
    if undo && !equal(before,after) {
      XCTAssertTrue(store.canUndo,name,line:line)
      XCTAssertNil(store.undo(),line:line)
      XCTAssertTrue(equal(before,store.data),name+" one undo did not restore all data",line:line)
      XCTAssertEqual(FiguresCheck(env).wrong,[],name+" undo",line:line)
      XCTAssertNil(store.redo(),line:line)
      XCTAssertTrue(equal(after,store.data),name+" redo",line:line)
      XCTAssertEqual(FiguresCheck(env).wrong,[],name+" redo",line:line)
    }
  }

  private func keep(_ ids: Set<UUID>? = nil, line: UInt = #line) throws {
    let p = try XCTUnwrap(pending,line:line)
    step("Keep",undo:true,line:line) {
      let saved = env.accept(p,only:ids,kept:true)
      if !saved { XCTAssertNotNil(env.notice,"rejection without reason",line:line) }
      for op in p.ops where ids?.contains(op.id) ?? true {
        if let b = op.after {
          let real = store.block(b.id)
          let matched = real?.start == b.start && real?.end == b.end && real?.taskId == b.taskId
          XCTAssertTrue(matched || env.notice != nil,"silently changed \(b.title)",line:line)
        } else if let old = op.before {
          XCTAssertTrue(store.block(old.id) == nil || env.notice != nil,"silently retained \(old.title)",line:line)
        }
      }
    }
  }

  private enum Edit { case done, deleted, waiting, renamed, prerequisite, shortened, earlier, duplicate, rule, rest, hours, protected, buffer }
  private func stale(_ change: Edit) throws {
    let t = task("Deliver samples",60,at(2,16)), other = task("Prepare label",20,at(3,16))
    seed([t,other])
    step("Sunday evening") { clock(-1,21) }
    step("Monday opens") { clock(0,8) }
    step("Plan week") { env.planWeek() }
    let old = try XCTUnwrap(pending?.ops.first { $0.after?.taskId == t.id }?.after)
    let newer = task("Obtain permit",30)
    step("Changed \(change)",undo:true,deleting:change == .deleted ? [t.id] : []) {
      switch change {
      case .done: Actions.setDone(true,task:t,store:store)
      case .deleted: store.trash(t.id,in:\.tasks,what:"Task")
      case .duplicate: env.apply(.add,before:nil,after:block(t,at(1,13)),reason:"Place by hand")
      case .protected:
        var reservation = Block(title:"Other client",kind:.protected,start:old.start,end:old.end)
        reservation.protectedTaskId = other.id
        env.apply(.add,before:nil,after:reservation,reason:"Protect")
      case .buffer:
        env.events = [event(old.start.addingTimeInterval(-1800),old.start.addingTimeInterval(-60))]
      case .rest: store.mutate { $0.settings.planner.restDays = [cal.startOfDay(for:old.start)] }
      case .rule: store.mutate { $0.settings.planner.savedRules = [PlanRule(text:"After 2",taskId:t.id,from:840)] }
      case .hours: store.mutate { $0.settings.planner.hours = WorkHours(startMinute:780,endMinute:1020) }
      default:
        var edit = t
        switch change {
        case .renamed: edit.title = "Deliver red samples"
        case .waiting: edit.status = .waiting; edit.waitingOn = "Lab"
        case .prerequisite: edit.dependsOn = [newer.id]
        case .shortened: edit.estimateMinutes = 15
        case .earlier: edit.dueDate = at(0,9,30)
        default: break
        }
        store.mutate { d in d.tasks[0] = edit; if change == .prerequisite { d.tasks.append(newer) } }
      }
    }
    step("Check before Keep") { clock(0,8,30) }
    try keep()
    let kept = store.blocks.filter { !$0.kind.isReservation && $0.taskId == t.id }
    if change == .renamed {
      XCTAssertEqual(kept.map(\.title),["Deliver red samples"])
    } else {
      XCTAssertFalse(kept.contains { $0.id == old.id },"stale row kept after \(change)")
      XCTAssertNotNil(env.notice,"explain \(change)")
      if change == .duplicate { XCTAssertEqual(kept.count,1) }
    }
    if ![Edit.rest,.hours].contains(change) { XCTAssertTrue(store.blocks.contains { $0.taskId == other.id }) }
    step("Tuesday morning") { clock(1,8) }
  }

  func testJourneyTickBeforeKeep() throws { try stale(.done) }
  func testJourneyDeleteBeforeKeep() throws { try stale(.deleted) }
  func testJourneyWaitBeforeKeep() throws { try stale(.waiting) }
  func testJourneyRenameBeforeKeep() throws { try stale(.renamed) }
  func testJourneyNewDependencyBeforeKeep() throws { try stale(.prerequisite) }
  func testJourneyCorrectEstimateBeforeKeep() throws { try stale(.shortened) }
  func testJourneyEarlierDeadlineBeforeKeep() throws { try stale(.earlier) }
  func testJourneyManualBookingBeforeKeep() throws { try stale(.duplicate) }
  func testJourneyNewRuleBeforeKeep() throws { try stale(.rule) }
  func testJourneyIllnessBeforeKeep() throws { try stale(.rest) }
  func testJourneyShorterShiftBeforeKeep() throws { try stale(.hours) }
  func testJourneyProtectionBeforeKeep() throws { try stale(.protected) }
  func testJourneyTravelBufferBeforeKeep() throws {
    store.updateSettings { $0.planner.bufferMinutes = 10 }
    try stale(.buffer)
  }

  func testJourneySetupToFocusAfterNewMeeting() throws {
    store.mutate(undoable:false) { $0.seasons = []; $0.settings.onboardingCompleted = false }
    let flow = OnboardingFlow(), g = DraftGoal(title:"Journal",weeklyHours:1)
    let draft = DraftTask(title:"First entry",minutes:60)
    step("Setup") {
      flow.attach(env); flow.journey.start = at(0)
      flow.journey.goals = [g]
      flow.journey.milestones = [DraftMilestone(goalID:g.id,title:"January",tasks:[draft])]
      flow.journey.firstWeekFill = .full
      flow.planFirstWeek()
      show("Setup",flow.journey.plan)
    }
    step("Keep first week",undo:true) { XCTAssertTrue(flow.keepPlan()) }
    let b = try XCTUnwrap(store.blocks.first { $0.taskId == draft.id })
    step("Plan week again") { env.planWeek() }
    XCTAssertNil(pending)
    step("New meeting") { env.events = [event(b.start,b.end)] }
    step("Replan") { env.replan() }
    try keep()
    let moved = try XCTUnwrap(store.block(b.id))
    XCTAssertGreaterThanOrEqual(moved.start,b.end)
    step("22 minutes into the booking") { AppClock.override = moved.start.addingTimeInterval(22 * 60) }
    step("Record the interrupted session",undo:true) { store.upsert(focus(moved,22),in:\.sessions) }
    step("Tuesday") { clock(1,8) }
    step("Recover") { env.replan() }
    try keep()
    XCTAssertEqual(store.block(b.id)?.minutes,38)
    XCTAssertEqual(store.sessions.count,1)
  }

  func testJourneyRunningBlockWithStartNextAndCancel() throws {
    let first = task("Batch invoices",60), next = task("Export receipts",30,at(1,15))
    let a = block(first,at(0,9)), b = block(next,at(0,10))
    seed([first,next],[a,b])
    step("Inside first block") { clock(0,9,25) }
    step("Replan") { env.replan() }
    XCTAssertNil(pending)
    XCTAssertEqual(store.block(a.id)?.start,a.start)
    step("Finish first",undo:true) { Actions.setDone(true,block:a,env:env) }
    step("At handoff") { clock(0,10) }
    let upcoming = try XCTUnwrap(EndOfBlockFlow.next(after:a.id,env:env))
    XCTAssertEqual(upcoming.id,b.id)
    let before = store.data
    // Run the button's session builder and simulate the persisted start and cancellation.
    // The OS activity sampler in FocusEngine.start belongs outside this fixture.
    let session = BlockSession.make(upcoming,task:next,preferences:store.settings.focus,now:now,sitesEnabled:false)
    XCTAssertEqual(session.blockId,b.id)
    XCTAssertEqual(session.plannedMinutes,30)
    step("Start next",undo:true) { store.upsert(session,in:\.sessions) }
    step("Cancel with no credit") { store.mutate(undoable:false) { $0.sessions.removeAll { $0.id == session.id } } }
    XCTAssertTrue(equal(before,store.data))
    XCTAssertNil(env.engine.session)
    step("Next shift") { clock(1,8) }
    step("Replan cancelled session") { env.replan() }
    try keep()
    XCTAssertEqual(store.block(b.id)?.start,at(1,9))
  }

  func testJourneyRestSkipAndOrder() throws {
    let habit = Habit(title:"Breathing",now:at(-7))
    var daily = task("Breathing",15,at(1)); daily.habitId = habit.id
    let a = task("Proof CV",30,at(2,11))
    var b = task("Submit CV",30,at(2,12)); b.dependsOn = [a.id]
    seed([daily,a,b],[block(daily,at(1,9)),block(a,at(1,10)),block(b,at(1,11))])
    store.mutate(undoable:false) { $0.habits = [habit] }
    step("Sick tomorrow") { env.proposeChangeSet(env.planner.rest(day:at(1),skipHabits:true).changeSet) }
    try keep()
    XCTAssertTrue(store.habits[0].skips.contains(at(1)))
    XCTAssertTrue(env.isRestDay(at(1)))
    step("Stay home") { clock(1,10) }
    step("Light day suppressed") { XCTAssertNil(env.planner.lightDay(reflections:[])) }
    step("Recover") { clock(2,8) }
    step("Plan today") { env.present(env.planDay()) }
    let bs = pending?.applied(to:store.blocks) ?? store.blocks
    XCTAssertTrue(bs.contains { $0.taskId == b.id && $0.start >= at(2,9,30) && $0.end <= at(2,12) } ||
                  env.notPlacedItems.contains { $0.id == b.id } || (env.notice?.contains(b.title) == true),
                  "No warning about the missing submission")
  }

  func testJourneyMoveSeasonThroughNamedTime() throws {
    let g = Goal(seasonId:season.id,title:"Edition")
    let t = task("Send to press",60,at(1,10),g)
    let b = block(t,at(1,9)), w = protection(g,at(8,9),at(8,10))
    seed([t],[b,w],[g],[event(at(8,10),at(8,15))])
    step("Sunday review") { clock(-1,19) }
    step("Monday") { clock(0,8) }
    var edit = EditOp(kind:.seasonDates,subject:"Winter",before:"Original",after:"Later",reason:"Press delayed")
    edit.seasonId = season.id; edit.originalStart = season.start; edit.originalEnd = season.end
    edit.seasonStart = at(-7); edit.seasonEnd = at(77); edit.moveWork = true
    var plan = ChangeSet(source:.rule,title:"Delay season",ops:[],createdAt:now)
    plan.edits = [edit]
    step("Move work") { env.proposeChangeSet(plan) }
    try keep()
    XCTAssertEqual(store.block(b.id)?.start,w.start)
    XCTAssertEqual(store.task(t.id)?.dueDate,at(8,10))
    step("Destination week") { clock(7,8) }
    step("Plan again") { env.planWeek() }
    XCTAssertTrue(pending?.ops.isEmpty ?? true)
  }

  func testJourneyCarryGoalThenUseItsReservation() throws {
    let old = Season(title:"Old",start:at(-40),end:at(1))
    let new = Season(title:"New",start:at(1),end:at(60))
    var g = Goal(seasonId:old.id,title:"Biology")
    g.kind = .project; g.endDate = at(0)
    let t = task("Review dataset",45,at(3,14),g)
    seed([t],[protection(g,at(1,14),at(1,15))],[g])
    store.mutate(undoable:false) { $0.seasons = [old] }
    step("Carry",undo:true) {
      store.mutate { d in
        d.seasons.append(new)
        SeasonCarryOver.apply([g.id],to:new,in:&d,now:now)
      }
    }
    XCTAssertNil(store.goal(g.id)?.endDate)
    step("Plan before start") { env.present(env.planDay()) }
    XCTAssertNil(pending)
    step("New season") { clock(1,8) }
    step("Plan day") { env.present(env.planDay()) }
    try keep()
    let b = try XCTUnwrap(store.blocks.first { $0.taskId == t.id })
    XCTAssertEqual(b.start,at(1,14))
    step("Finish",undo:true) { Actions.setDone(true,block:b,env:env) }
    step("Next day") { clock(2,8) }
    step("Replan") { env.replan() }
    XCTAssertNil(pending)
  }

  func testJourneyOutcomeCleanupLastsBeyondHorizon() {
    var g = Goal(seasonId:season.id,title:"Spanish")
    g.kind = .outcome; g.endDate = at(0,11)
    var r = ProtectedRule(weekdays:[6],startMinute:540,endMinute:600,startDay:at(-7),now:at(-7))
    r.protectedGoalId = g.id
    seed([],[],[g])
    store.mutate(undoable:false) { $0.protectedRules = [r] }
    step("Generate repeats") { env.syncProtectedTime() }
    XCTAssertEqual(store.blocks.count,8)
    step("Exam ends") { clock(1,9) }
    let cleanup = OutcomeCleanup.plan(goal:g,data:store.data,now:now)
    step("Release protected windows",undo:true) {
      store.mutate { OutcomeCleanup.apply(cleanup,goal:g.id,removeBlocks:false,deleteTasks:false,releaseWindows:true,archiveHabits:false,to:&$0,now:now) }
    }
    XCTAssertTrue(store.blocks.isEmpty)
    step("Next Monday") { clock(7,8) }
    step("Sync repeats") { env.syncProtectedTime() }
    print("RELEASE",store.blocks.map { label($0.start) })
    XCTAssertTrue(store.blocks.isEmpty)
    step("After horizon") { clock(63,9) }
    step("Sync again") { env.syncProtectedTime() }
    XCTAssertTrue(store.blocks.isEmpty)
  }

  private func split(_ automatic: Bool, interrupted: Bool = false, partial: Bool = false) throws {
    let t = task("Accessibility review",automatic ? 135 : 90,at(3,12))
    store.updateSettings { s in
      s.planner.hours = WorkHours(startMinute:540,endMinute:585)
      s.planner.splitLongTasksAutomatically = automatic
    }
    seed([t])
    step("Sunday night") { clock(-1,21) }
    if !automatic { step("Approve split",undo:true) { env.answerSplit(.split,taskId:t.id) } }
    step("Monday") { clock(0,8) }
    let p = env.planner.plan(.week(now),.pick).changeSet
    show("Before store",p)
    XCTAssertEqual(p.ops.compactMap(\.after).map(\.minutes),Array(repeating:45,count:automatic ? 3 : 2))
    step("Plan week") { env.planWeek() }
    let first = try XCTUnwrap(pending?.ops.first)
    XCTAssertEqual(pending?.ops.compactMap(\.after).map(\.minutes),p.ops.compactMap(\.after).map(\.minutes))
    if interrupted { step("Tuesday gets taken") { env.events = [event(at(1,9),at(1,10))] } }
    try keep(partial ? [first.id] : nil)
    if interrupted { XCTAssertTrue(store.blocks.isEmpty) }
    else { XCTAssertEqual(store.blocks.reduce(0) { $0+$1.minutes }, partial ? 45 : t.estimateMinutes) }
    if partial {
      print("HALF",env.notice ?? "-",env.notPlacedItems.map(\.minutes))
      XCTAssertTrue(env.notice?.contains("45") == true || env.notPlacedItems.contains { $0.id == t.id && $0.minutes == 45 })
    }
    step("Plan remaining") { env.planWeek() }
    if partial {
      XCTAssertEqual(pending?.ops.compactMap(\.after).reduce(0) { $0+$1.minutes },45)
    }
    step("Discard") { store.propose(nil) }
    step("Tuesday") { clock(1,8) }
    step("Replan missed part") { env.replan() }
    if !partial && !interrupted {
      let after = pending?.applied(to:store.blocks) ?? store.blocks
      XCTAssertEqual(after.filter { $0.start >= now }.reduce(0) { $0+$1.minutes },t.estimateMinutes)
    }
  }
  func testJourneyTwoApprovedParts() throws { try split(false) }
  func testJourneyThreeAutomaticParts() throws { try split(true) }
  func testJourneyOnePartConflicts() throws { try split(false,interrupted:true) }
  func testJourneyOnlyFirstPartKept() throws { try split(false,partial:true) }

  func testJourneyOnlySplitQuestionAndNothingElse() {
    let t = task("Illustrate poster",90,at(1,14))
    seed([t])
    store.updateSettings { $0.planner.hours = WorkHours(startMinute:540,endMinute:585) }
    step("Sunday") { clock(-1,20) }
    step("Monday") { clock(0,8) }
    step("Check split") { XCTAssertEqual(env.planner.plan(.week(now),.pick).changeSet.splitQuestions,[t.id]) }
    step("Plan week") { env.planWeek() }
    step("Review options") {
      XCTAssertTrue(pending?.splitQuestions?.contains(t.id) == true || env.notice?.lowercased().contains("split") == true)
    }
    step("Tuesday") { clock(1,8) }
  }

  func testJourneyCardBookMeetingArrivesBeforeKeep() throws {
    let t = task("Pay late licence fee",30,at(-1,13))
    seed([t])
    step("Monday") { clock(0,9) }
    let c = try XCTUnwrap(CoachProactive.shared.nudges(env).first { $0.taskID == t.id && $0.actions.contains(.bookSlot) })
    step("Book quoted time") { CoachProactive.shared.perform(.bookSlot,c,env:env) }
    let b = try XCTUnwrap(pending?.ops.first?.after)
    XCTAssertEqual(b.start,c.slot?.start)
    step("Meeting takes time") { env.events.append(event(b.start,b.end)) }
    try keep()
    XCTAssertTrue(store.blocks.isEmpty)
    step("Replacement offered") { XCTAssertGreaterThanOrEqual(pending?.ops.first?.after?.start ?? .distantPast,b.end) }
    if pending != nil { try keep() }
    step("Tuesday") { clock(1,8) }
  }

  func testJourneyRefusedFirstStepMustStopSecond() throws {
    let a = task("Receive specimens",30,at(1,10))
    var b = task("Run analysis",30,at(1,12)); b.dependsOn = [a.id]
    seed([a,b],[block(a,at(-1,11)),block(b,at(-1,12))])
    step("See misses") { XCTAssertEqual(env.missedItems.count,2) }
    step("Replan") { env.replan() }
    let slot = try XCTUnwrap(pending?.ops.first { $0.after?.taskId == a.id }?.after)
    step("Meeting consumes first slot") { env.events.append(event(slot.start,slot.end)) }
    try keep()
    XCTAssertFalse(store.blocks.contains { $0.start >= now })
    step("Tuesday") { clock(1,8) }
    step("Try again") { env.replan() }
    XCTAssertEqual(pending?.ops.count,2)
  }

  func testJourneyFillDiscardKeepAndUndo() throws {
    var g = Goal(seasonId:season.id,title:"Thesis")
    g.weeklyHours = 3
    let t = task("Proof appendix",45,at(1,15),g)
    seed([t],[],[g])
    let card = try XCTUnwrap(CoachProactive.shared.nudges(env).first { $0.kind == .lightDay })
    step("Fill") { CoachProactive.shared.perform(.fillDay,card,env:env) }
    let b = try XCTUnwrap(pending?.ops.first?.after)
    step("Discard") { store.propose(nil) }
    step("Parent called in") { env.events = [event(b.start,b.end)] }
    step("Fill again") { CoachProactive.shared.perform(.fillDay,card,env:env) }
    try keep()
    XCTAssertEqual(store.blocks.count,1)
    step("Next day") { clock(1,8) }
    step("Replan") { env.replan() }
    try keep()
    XCTAssertEqual(store.blocks.first?.start,at(1,9))
  }

  func testJourneyMissedPartOfLongProposal() throws {
    let t = task("Write bid",360,at(2,17))
    store.updateSettings { $0.planner.workStyle = .mix }
    seed([t])
    step("Plan week") { env.planWeek() }
    try keep()
    XCTAssertEqual(store.blocks.map(\.minutes),[180,180])
    step("First day lost") { clock(1,8) }
    step("Replan") { env.replan() }
    try keep()
    let days = Set(store.blocks.map { cal.startOfDay(for:$0.start) })
    XCTAssertEqual(days,[at(1),at(2)])
    step("Check week") { env.planWeek() }
    XCTAssertNil(pending)
  }

  func testJourneyReplanWhilePausedFocusIsRunning() throws {
    let t = task("Prepare handoff",60,at(1,16)), b = block(t,at(0,9))
    seed([t],[b])
    step("Previous evening") { clock(-1,21) }
    step("Ready to focus") { clock(0,9,40) }
    var active = BlockSession.make(b,task:t,preferences:store.settings.focus,now:now,sitesEnabled:false)
    active.start = now
    active.pausedSeconds = 600
    step("Start and pause") { store.mutate(undoable:false) { $0.sessions = [active] } }
    XCTAssertEqual(store.sessions.first?.blockId,b.id)
    step("Time passes") { clock(0,10,5) }
    step("Replan while still focused") { env.replan() }
    XCTAssertFalse(pending?.ops.contains { $0.before?.id == b.id } == true)
    step("Cancel") { store.mutate(undoable:false) { $0.sessions = [] } }
  }

  func testJourneyNeedMoreTimeIsOneUndo() {
    let t = task("Check payroll",60,at(1,16)), b = block(t,at(0,9))
    seed([t],[b])
    step("Sunday") { clock(-1,21) }
    step("Monday morning") { clock(0,9) }
    step("End of shift block") { clock(0,10) }
    step("Need 30 minutes",undo:true) {
      XCTAssertTrue(EndOfBlockFlow.needMoreTime(t,minutes:30,endedBlockID:b.id,env:env))
    }
    XCTAssertEqual(TimeCredit.creditedMinutes(store.task(t.id)!, blocks:store.blocks, sessions:store.sessions),60,accuracy:0.1)
    step("Tuesday") { clock(1,8) }
    step("Replan unfinished work") { env.replan() }
    XCTAssertEqual(pending?.ops.compactMap(\.after).map(\.minutes),[30])
  }

  /// Asked for more time twice: both finished blocks stay ticked, and no one-minute part is left behind.
  func testJourneyNeedMoreTimeTwice() throws {
    let t = task("Check payroll",45,at(1,16))
    var b = block(t,at(0,9)); b.isPinned = true; b.end = b.start.addingTimeInterval(45*60)
    seed([t],[b])
    step("End of block") { clock(0,9,46) }
    step("Need 30 minutes",undo:true) { XCTAssertTrue(EndOfBlockFlow.needMoreTime(t,minutes:30,endedBlockID:b.id,env:env)) }
    let extra = try XCTUnwrap(store.blocks.first { $0.id != b.id })
    step("End of the extra time") { clock(0,10,21) }
    step("Need 20 more",undo:true) { XCTAssertTrue(EndOfBlockFlow.needMoreTime(store.task(t.id)!,minutes:20,endedBlockID:extra.id,env:env)) }
    XCTAssertEqual(store.blocks.filter { $0.completedAt != nil }.map(\.id).sorted { $0.uuidString < $1.uuidString }, [b.id,extra.id].sorted { $0.uuidString < $1.uuidString })
    XCTAssertEqual(store.task(t.id)?.subtasks.count,0)
    XCTAssertEqual(store.task(t.id)?.estimateMinutes,95)
    XCTAssertEqual(TimeCredit.creditedMinutes(store.task(t.id)!, blocks:store.blocks, sessions:store.sessions),75,accuracy:0.6)
  }

  func testJourneyReviewDeclinesMissedFirstStep() throws {
    let a = task("Order components",30,at(1,12))
    var b = task("Fit components",60,at(1,14)); b.dependsOn = [a.id]
    let old = [block(a,at(-3,11)),block(b,at(-3,12))]
    seed([a,b],old)
    step("Sunday") { clock(-1,18) }
    step("Monday") { clock(0,8) }
    step("Replan") { env.replan() }
    let later = try XCTUnwrap(pending?.ops.first { $0.after?.taskId == b.id })
    XCTAssertTrue(pending?.ops.contains { $0.after?.taskId == a.id } == true)
    step("Read the choices") { XCTAssertEqual(pending?.ops.count,2) }
    try keep([later.id])
    XCTAssertEqual(store.blocks,old)
    XCTAssertNotNil(env.notice)
    step("Tuesday") { clock(1,8) }
    step("Plan again") { env.replan() }
    XCTAssertEqual(pending?.ops.count,2)
  }

  func testJourneyRuleExceptionRetainsOtherDays() throws {
    let g = Goal(seasonId:season.id,title:"Shop")
    let t = task("Polish brass",30,at(1,17),g)
    seed([t],[],[g])
    let rules = [PlanRule(text:"Shop 13 to 16",goalId:g.id,from:780,to:960),
                 PlanRule(text:"Shop after 14 on Monday",goalId:g.id,from:840,days:[2])]
    for rule in rules {
      var edit = EditOp(kind:.rule,subject:"Shop",before:"",after:rule.text,reason:"Childcare")
      edit.rule = rule
      var plan = ChangeSet(source:.rule,title:"New hours",ops:[],createdAt:now)
      plan.edits = [edit]
      step("Review rule") { env.proposeChangeSet(plan) }
      try keep()
    }
    let prefs = try XCTUnwrap(store.settings.planner.following(goalId:g.id))
    XCTAssertEqual(prefs.hours(on:at(0),calendar:cal),WorkHours(startMinute:840,endMinute:960))
    XCTAssertEqual(prefs.hours(on:at(1),calendar:cal),WorkHours(startMinute:780,endMinute:960))
    step("Late Monday") { clock(0,16) }
    step("Plan week") { env.planWeek() }
    XCTAssertEqual(pending?.ops.first?.after?.start,at(1,13))
    step("Tuesday") { clock(1,8) }
    try keep()
  }

  func testJourneyFreshDeadlineWhileSplitWaits() throws {
    var t = task("Review contract",90,at(2,12))
    store.updateSettings { $0.planner.hours = WorkHours(startMinute:540,endMinute:585) }
    seed([t])
    step("Sunday") { clock(-1,20) }
    step("Approve split",undo:true) { env.answerSplit(.split,taskId:t.id) }
    step("Monday") { clock(0,8) }
    step("Plan week") { env.planWeek() }
    XCTAssertEqual(pending?.ops.count,2)
    t = try XCTUnwrap(store.task(t.id))
    t.dueDate = at(1,9,15)
    step("Client moves cutoff",undo:true) { store.upsert(t,in:\.tasks) }
    try keep()
    XCTAssertTrue(store.blocks.isEmpty)
    XCTAssertNotNil(env.notice)
  }

  func testUndatedSecondSessionSurvivesCompletion() {
    let g = Goal(seasonId:season.id,title:"Chamber music")
    var a = task("Scales",30,nil,g)
    let b = task("Scales",30,nil,g)
    var past = block(a,at(-3,10))
    past.completedAt = past.end
    a.status = .done
    a.completedAt = past.end
    seed([a,b],[past],[g])
    let p = compare(b)
    XCTAssertEqual(p["Week"]?.ops.compactMap(\.after?.taskId),[b.id])
  }

  func testFinishFirstGivesWayWhenOnlyTwoShortDaysFit() {
    let t = task("Build accessible site",360,at(1,12))
    store.updateSettings { $0.planner.answerPlanning(style:.finishFirst,energy:false) }
    seed([t],[],[],[event(at(0,12),at(0,17)),event(at(1,12),at(1,17))])
    let p = compare(t)
    XCTAssertEqual(p["Week"]?.ops.compactMap(\.after).map(\.minutes),[180,180])
    XCTAssertTrue(p["Week"]!.ops.compactMap(\.after).allSatisfy { $0.end <= t.dueDate! })
  }

  func testJourneyMixedPrerequisiteUnlocksOnlyAfterCompletion() throws {
    let t = task("Build exhibit",360,at(2,17))
    var s = task("Photograph exhibit",60,at(2,17)); s.dependsOn = [t.id]
    seed([t,s])
    step("Plan exhibit") { env.planWeek() }
    let parts = try XCTUnwrap(pending).ops.compactMap(\.after)
    XCTAssertEqual(parts.map(\.minutes),[180,180])
    XCTAssertTrue(parts.allSatisfy { $0.taskId == t.id }, "Do after stays locked until the work is done")
    try keep()
    step("Tuesday after both sessions") { clock(1,12) }
    step("Exhibit finished",undo:true) { Actions.setDone(true,task:t,store:store) }
    step("Plan photos") { env.planWeek() }
    try keep()
    let photo = try XCTUnwrap(store.blocks.first { $0.taskId == s.id })
    XCTAssertTrue(parts.allSatisfy { $0.end <= photo.start })
    XCTAssertLessThanOrEqual(photo.end,s.dueDate!)
  }

  func testJourneyOneDayMixedKeepsBalanceVisible() throws {
    let t = task("Write report",360,at(2,17))
    seed([t])
    step("Plan one day") { env.present(env.planDay()) }
    XCTAssertEqual(pending?.ops.compactMap(\.after).map(\.minutes),[180])
    try keep()
    step("Today again") { env.present(env.planDay()) }
    XCTAssertNil(pending)
    step("Check rest of week") { env.planWeek() }
    XCTAssertEqual(pending?.ops.compactMap(\.after).map(\.minutes),[180])
    try keep()
    XCTAssertEqual(store.blocks.map { cal.startOfDay(for:$0.start) },[at(0),at(1)])
    step("Tuesday") { clock(1,8) }
    step("Check missed session") { env.replan() }
    XCTAssertEqual(pending?.ops.first?.after?.start,at(2,9))
  }

  func testNoRoomForMoreTimePreservesOriginalBlock() {
    let t = task("Review maps",60), b = block(t,at(0,9))
    seed([t],[b],[],[event(at(0,10),at(16,17))])
    clock(0,10)
    let before = store.data
    XCTAssertFalse(EndOfBlockFlow.needMoreTime(t,minutes:30,endedBlockID:b.id,env:env))
    XCTAssertTrue(equal(before,store.data))
  }

  func testLargeUnsplitJobDoesNotDisappear() {
    var t = task("Everything",900,at(1,12)); t.keepWhole = true
    let u = task("?",10,at(0,10))
    seed([t,u])
    let p = compare(t)
    XCTAssertTrue(p["Week"]?.notPlaced?.contains(t.id) == true)
    XCTAssertEqual(p["Week"]?.ops.compactMap(\.after?.taskId),[u.id])
  }

  func testProtectedTimeCountsTowardTheDay() {
    var g = Goal(seasonId:season.id,title:"Animation")
    g.weeklyHours = 8
    let t = task("Render lake",120,nil,g)
    let admin = (1...7).map { task("File receipt \($0)",30) }
    seed([t]+admin,[protection(g,at(0,9),at(0,11))],[g],[event(at(0,13),at(0,17))])
    let p = compare(t)
    let bs = p["Today"]!.ops.compactMap(\.after)
    XCTAssertTrue(bs.contains { $0.taskId == t.id && $0.start == at(0,9) })
    XCTAssertLessThanOrEqual(bs.reduce(0) { $0+$1.minutes },192)
  }

  func testJourneyStaleExamCardAfterMidnight() throws {
    let t = task("Algebra exam",60,at(0,13)), prior = task("Return books",15)
    let old = block(t,at(0,9))
    seed([t,prior],[old])
    store.updateSettings { $0.planner.leavePastEventsAlone = true }
    step("Before exam") { clock(0,10,15) }
    let card = try XCTUnwrap(CoachProactive.shared.nudges(env).first { $0.taskID == t.id && $0.actions.contains(.bookSlot) })
    step("Book from card") { CoachProactive.shared.perform(.bookSlot,card,env:env) }
    XCTAssertNotNil(pending)
    step("Review later") { clock(0,11) }
    step("After exam") { clock(0,16) }
    step("Midnight") { clock(1,0,1) }
    try keep()
    XCTAssertEqual(store.blocks,[old])
    step("Retry card") { CoachProactive.shared.perform(.bookSlot,card,env:env) }
    XCTAssertTrue(pending?.ops.isEmpty ?? true)
  }
}

extension OfflinePlanningAuditTests {
  func testPastEventSwitchAcrossScreens() throws {
    clock(0, 11)
    let exam = task("Final exam", 30, at(-1, 9)), old = block(exam, at(0, 10))
    let due = task("Send notes", 30, at(0, 16))
    seed([exam, due], [old])
    env.park([exam.id])
    let initial = try XCTUnwrap(env.replanDayPlan().changeSet.ops.first { $0.before?.id == old.id })
    let basis = ProposalBasis(try XCTUnwrap(initial.after), data: store.data, blocks: [])
    for enabled in [false, true, false] {
      store.updateSettings { $0.planner.leavePastEventsAlone = enabled }
      let plans = compare(exam, old)
      for name in ["Today", "Week", "Fill", "Replan", "Catch", "Book"] {
        XCTAssertEqual(plans[name]?.ops.contains { $0.after?.taskId == exam.id } ?? false, !enabled, name)
      }
      XCTAssertEqual(env.missedItems.first?.suggested != nil, !enabled)
      XCTAssertEqual(env.notPlacedItems.contains { $0.id == exam.id }, !enabled)
      let cards = NudgeRules.evaluate(CoachProactive.shared.context(env))
      XCTAssertEqual(cards.contains { $0.kind == .missedBlock && $0.taskID == exam.id }, !enabled)
      XCTAssertEqual(CatchUpSummary.since(at(-2), data: store.data, now: now).missedBlocks.contains(exam.title), !enabled)
      XCTAssertEqual(ProposalBasis.staleReason(initial, basis: basis, data: store.data, vacated: [old.id], added: [], reopened: []) == nil, !enabled)
      XCTAssertEqual(FindTime.candidates(for: exam, input: env.input(env.restOfWeek)).isEmpty, enabled)
      var data = store.data
      data.blocks = []
      let freeCards = NudgeRules.evaluate(NudgeContext(data: data, events: [], now: now, calendar: cal, goalStatuses: [:]))
      XCTAssertEqual(freeCards.contains { $0.kind == .overdueTask && $0.taskID == exam.id }, !enabled)
    }
  }
}
