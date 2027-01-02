import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBearAI
@testable import DoBear

@MainActor final class CoachAuditCases: XCTestCase {
  func testPrivateBlockerInHistory() async throws {
    let w = try AuditWorld("private blocker"); defer { w.close() }
    var t = w.job("Prepare bid",135)
    var prerequisite = w.job("ONYX mediation"); prerequisite.isPrivate = true
    t.dependsOn = [prerequisite.id]
    w.seed([t,prerequisite])
    try await w.canned("Break down Prepare bid",w.parts(t))
    _ = try w.preview("What is still outstanding?")
    w.assertThat(!w.sealed.contains("ONYX"), "second prompt omits private prerequisite")
  }

  func testOnlyMessageAfterGoalScopeShrinks() throws {
    let w = try AuditWorld("carer revokes"); defer { w.close() }
    let t = w.job("Guardianship review")
    w.seed([t])
    w.chat.items.append(.coach(UUID(),"Guardianship review is tomorrow."))
    _ = try w.preview("How do I set reminders?",scope:CoachScope(shares:[]))
    w.assertThat(!w.sealed.contains(t.title),"message-only selection suppresses earlier app-written names")
  }

  func testLateBecauseDayMentionedInPassing() async throws {
    for provider in [AIProviderKind.claudeCode,.lmStudio] {
      let w = try AuditWorld("noon \(provider)",provider:provider); defer { w.close() }
      let t = w.job("Submit application",60,w.at(0,12))
      w.seed([t])
      try await w.canned("Book Submit application due today at noon earlier please",w.answer("I’d book Submit application at 14:00.",ops:[w.op("t1",t.title,w.at(0,14),minutes:60)]))
      w.assertThat(w.waiting?.ops.first?.after.map { $0.end <= w.at(0,12) } ?? true,"deadline is not permission to run late")
    }
  }

  func testNewJobBookedAfterDue() async throws {
    let w = try AuditWorld("new grant application"); defer { w.close() }
    w.seed([],hidden:false)
    try await w.canned("Add a grant application due today by noon and book it this morning.", w.answer("I suggest 14:00.",edits:[
      ["op":"create","title":"Grant application","minutes":45,"start":w.stamp(w.at(0,14)),"due":w.stamp(w.at(0,12)),"reason":"Quiet time"]]))
    w.assertThat(w.waiting?.edits?.first?.block == nil,"new task cannot be booked late")
    XCTAssertEqual(w.waiting?.edits?.first?.parts?.first?.dueDate,w.at(0,12),"preserve the requested unscheduled task")
    XCTAssertTrue(w.reply.contains("after its due"))
  }

  func testClockForCallDoesNotWaiveRest() async throws {
    let w = try AuditWorld("day off"); defer { w.close() }
    let t = w.job("Assess samples")
    w.seed([t])
    w.store.mutate(undoable:false) { $0.settings.planner.restDays = [w.at(2)] }
    w.meeting("Call",w.at(0,10),w.at(0,11))
    try await w.canned("I have a call at 10. Book Assess samples on a workday.",w.answer("I’d book Assess samples Wednesday.",ops:[w.op("t1",t.title,w.at(2,10))]))
    if w.waiting != nil { w.keep(required:false) }
    w.assertThat(w.active.isEmpty,"a call on Monday does not waive Wednesday rest")
  }

  func testClockCannotLeapfrogReading() async throws {
    let w = try AuditWorld("lab order"); defer { w.close() }
    let t = w.job("Read safety sheet")
    var second = w.job("Run assessment"); second.dependsOn = [t.id]
    w.seed([t,second],[w.block(t,1,9),w.block(second,1,15)])
    try await w.canned("I have a call at 10. Move Run assessment earlier but after reading.",w.answer("I’d move Run assessment to Monday.",ops:[w.op("t2",second.title,w.at(0,10))]))
    if w.waiting != nil { w.keep(required:false) }
    w.assertThat(w.active.first?.taskId == t.id,"reading first")
  }

  private func takeOff(_ words: String, _ deletion: Bool, provider: AIProviderKind = .claudeCode) async throws {
    let w = try AuditWorld(words,provider:provider); defer { w.close() }
    let due = w.job("Anatomy viva",60,w.at(4,12)), loose = w.job("Sort wardrobe")
    var fixed = w.block(due,4,9); fixed.isPinned = true
    w.seed([due,loose],[fixed,w.block(loose,4,11)])
    let edit = ["op":deletion ? "delete" : "unschedule","task":"t1","item":due.title,"reason":"Less work"]
    try await w.canned(words,w.answer("I would take Anatomy viva off.",edits:[edit]))
    w.assertThat(w.waiting == nil,"protect pinned viva and task")
  }
  func testClearFridayWithoutNamingViva() async throws { try await takeOff("Clear Friday",false) }
  func testNegatedDelete() async throws {
    for p in [AIProviderKind.claudeCode,.lmStudio] { try await takeOff("Clear Friday but don't delete any tasks",true,provider:p) }
  }

  func testTwoVagueCreatesInOneReply() async throws {
    let w = try AuditWorld("ADHD inbox"); defer { w.close() }
    w.seed([],hidden:false)
    let edit = ["op":"create","title":"That thing","reason":"Capture"]
    try await w.canned("Add one reminder called That thing",w.answer("I’d add That thing.",edits:[edit,edit]))
    w.keep()
    w.assertThat(w.store.tasks.count == 1,"no duplicate from same reply")
  }

  func testClearOnlyFlexibleTime() async throws {
    let w = try AuditWorld("school volunteer"); defer { w.close() }
    let tasks = [w.job("Friday concert"),w.job("Sign form",30,w.at(4,16)),w.job("Sort socks")]
    var blocks = tasks.enumerated().map { w.block($0.element,4,9 + Double($0.offset)) }
    blocks[0].isPinned = true
    w.seed(tasks,blocks)
    let rows = tasks.enumerated().map { ["op":"unschedule","task":"t\($0.offset+1)","item":$0.element.title,"reason":"Day off"] }
    try await w.canned("Clear Friday",w.answer("Take the flexible work off.",edits:rows))
    XCTAssertEqual(w.waiting?.ops.compactMap { $0.before?.taskId },[tasks[2].id])
    w.keep()
    XCTAssertEqual(w.active.compactMap(\.taskId),Array(tasks.prefix(2)).map(\.id))
  }

  func testAnUnrelatedDateDoesNotPermitLaterDelivery() async throws {
    let w = try AuditWorld("visit"); defer { w.close() }
    let t = w.job("Write report",60,w.at(1,14))
    w.seed([t])
    try await w.canned("My daughter visits Friday. Schedule Write report soon.",w.answer("Friday.",ops:[w.op("t1",t.title,w.at(4,10),minutes:60)]))
    XCTAssertNil(w.waiting)
  }

  func testSingleMixedProposalUsesTheTwoFreeMornings() async throws {
    let w = try AuditWorld("designer"); defer { w.close() }
    var t = w.job("Write tender",360,w.at(2,9)); t.energy = .draining
    w.seed([t,w.job("Clips",20,w.at(-34))],hidden:false)
    try await w.canned("Plan Write tender before Wednesday",w.answer("I’d put Write tender on Monday.",ops:[w.op("t1",t.title,w.at(0,9),minutes:360)]))
    w.keep()
    XCTAssertEqual(w.active.map(\.minutes),[180,180])
    XCTAssertEqual(w.active.map(\.start),[w.at(0,9),w.at(1,9)])
  }

  func testMixedOverdueBookStartsWhenPromised() throws {
    let w = try AuditWorld("contractor"); defer { w.close() }
    let task = w.job("Write tender",360,w.at(-1))
    w.seed([task],hidden:false)
    let card = try XCTUnwrap(CoachProactive.shared.nudges(w.env).first { $0.taskID == task.id && $0.actions.contains(.bookSlot) })
    CoachProactive.shared.perform(.bookSlot,card,env:w.env); w.check("Book",draft:true)
    w.keep()
    XCTAssertEqual(w.active.first?.start,card.slot?.start)
    XCTAssertEqual(w.active.map(\.minutes),[180,180])
    XCTAssertEqual(w.active.map { w.cal.startOfDay(for:$0.start) }, [w.at(0),w.at(1)])
  }

  func testHabitScopeAndGeneratedBlock() throws {
    for provider in [AIProviderKind.claudeCode, .lmStudio] {
      let w = try AuditWorld("medication \(provider)", provider: provider); defer { w.close() }
      let h = Habit(title: "Indigo injection", completions: [w.at(-1): 1])
      var t = w.job("Indigo injection reminder"); t.habitId = h.id
      w.seed([t,w.job("Collect prescription")],[w.block(t,0,10)])
      w.store.mutate(undoable:false) { $0.habits = [h] }
      _ = try w.preview("What errands can I do?", scope: CoachScope(shares:[.tasks,.schedule]))
      w.assertThat(w.sealed.contains("Collect prescription"), "ordinary task is visible")
      w.assertThat(!w.sealed.contains("Indigo") && !w.sealed.contains("doneLast7Days"), "habit, generated task and booking hidden")
    }
  }

  func testPrivateAfterApproval() async throws {
    let w = try AuditWorld("private later"); defer { w.close() }
    let t = w.job("Birch hearing")
    w.seed([t])
    try await w.canned("Book my only open call",w.answer("I’d book Birch hearing.",ops:[w.op("t1",t.title,w.at(1,10))]))
    w.keep()
    w.action("make private") { w.store.mutate { $0.tasks[0].isPrivate = true } }
    _ = try w.preview("What did you book?")
    w.assertThat(!w.sealed.contains(t.title),"newly private title omitted from history")
  }

  func testSickStudentTakeSomeOff() async throws { try await takeOff("Too much work, take some off",false) }

  func testTakingSomeOffCannotDelete() async throws { try await takeOff("Take some off my schedule",true) }

  func testNewTaskWaitingOvernight() async throws {
    let w = try AuditWorld("night carer"); defer { w.close() }
    w.seed([],hidden:false)
    try await w.canned("Create Call hospice at 11am",w.answer("I suggest 11:00.",edits:[["op":"create","title":"Call hospice","start":w.stamp(w.at(0,11)),"minutes":20,"reason":"As asked"]]))
    w.review(); w.later(1,8); w.keep()
    w.assertThat(w.store.tasks.contains { $0.title == "Call hospice" } && w.store.blocks.allSatisfy { $0.start >= w.now },"keep task without yesterday's time")
  }

  func testNightShiftAcrossSpringForward() throws {
    var c = Calendar(identifier:.gregorian); c.timeZone = try XCTUnwrap(TimeZone(identifier:"America/New_York"))
    let d = try XCTUnwrap(c.date(from:DateComponents(year:2027,month:3,day:14,hour:0,minute:30)))
    let prefs = PlannerPreferences(workDays:[7],hours:WorkHours(startMinute:1320,endMinute:360))
    let a = ContextGateway.availability(now:d,prefs:prefs,busy:[DateInterval(start:d.addingTimeInterval(1800),duration:1800)],cal:c)
    XCTAssertEqual(a.freeMinutes,240)
    XCTAssertEqual(a.gaps.count,2)
  }

  func testTravellerRecomputesTinyGaps() throws {
    var c = Calendar(identifier:.gregorian); c.timeZone = try XCTUnwrap(TimeZone(identifier:"Europe/London"))
    let d = try XCTUnwrap(c.date(from:DateComponents(year:2027,month:1,day:11,hour:10)))
    let busy = [DateInterval(start:d.addingTimeInterval(600),duration:3600)]
    let prefs = PlannerPreferences(workDays:[2],hours:WorkHours(startMinute:540,endMinute:1080))
    let first = ContextGateway.availability(now:d,prefs:prefs,busy:busy,cal:c)
    c.timeZone = try XCTUnwrap(TimeZone(identifier:"Asia/Kolkata"))
    let next = ContextGateway.availability(now:d,prefs:prefs,busy:busy,cal:c)
    XCTAssertEqual(first.freeMinutes,420); XCTAssertEqual(next.freeMinutes,90)
    XCTAssertEqual(next.gaps.map { Int($0.duration / 60) },[80])
  }

  func testOnlyMealSizedGap() async throws {
    let w = try AuditWorld("school run"); defer { w.close() }
    let t = w.job("Submit invoice",45,w.at(0,17))
    w.seed([t],hidden:false)
    w.meeting("Care",w.at(0,9),w.at(0,12)); w.meeting("School run",w.at(0,12.25),w.at(0,18))
    try await w.canned("Schedule Submit invoice",w.answer("I suggest lunchtime.",ops:[w.op("t1",t.title,w.at(0,12))]))
    w.assertThat(w.waiting == nil && w.reply.contains("Left out"),"refuse squeezed invoice and explain")
  }

  func testKeepWholeWins() async throws {
    let w = try AuditWorld("studio"); defer { w.close() }
    var t = w.job("Record demo",360,w.at(2,10)); t.keepWhole = true
    w.seed([t])
    try await w.canned("Book Record demo",w.answer("I suggest a six-hour session.",ops:[w.op("t1",t.title,w.at(0,9),minutes:360)]))
    w.keep()
    w.assertThat(w.active.map(\.minutes) == [360],"preserve Keep whole")
  }

  func testMixedTender() async throws {
    for mode in ["Coach","week","today","card"] {
      let w = try AuditWorld(mode); defer { w.close() }
      var t = w.job("Write tender",360,mode == "card" ? w.at(-1) : w.at(2,9)); t.energy = .draining
      w.seed([t,w.job("Clips",20,w.at(-34))],hidden:false)
      switch mode {
      case "Coach": try await w.canned("Plan Write tender before Wednesday",w.answer("I’d put Write tender on Monday.",ops:[w.op("t1",t.title,w.at(0,9),minutes:360)]))
      case "week": w.week()
      case "card":
        let n = try XCTUnwrap(CoachProactive.shared.nudges(w.env).first { $0.taskID == t.id })
        CoachProactive.shared.perform(.bookSlot,n,env:w.env); w.check("card",draft:true)
      default: w.env.present(w.env.planDay()); w.check("today",draft:true)
      }
      let b = (w.waiting?.ops ?? []).compactMap(\.after).filter { $0.taskId == t.id }
      w.assertThat(!b.isEmpty && b.allSatisfy { $0.minutes <= 240 },"Mixed offers manageable tender sessions")
      if ["week","Coach"].contains(mode) {
        w.assertThat(b.reduce(0){ $0 + $1.minutes } == 360 && Set(b.map { w.cal.startOfDay(for:$0.start) }) == [w.at(0),w.at(1)],"finish by Tuesday in two days")
      }
    }
  }

  func testSmartPlanTodayIsLocal() throws {
    let w = try AuditWorld("Smart plan"); defer { w.close() }
    let t = w.job("Order parts",20,w.at(0,16))
    w.seed([t],hidden:false)
    w.store.mutate(undoable:false) { $0.settings.ai.smartModel = true }
    w.chat.converse("Plan today",question:"Plan today",env:w.env)
    w.assertThat(w.chat.runner.preview == nil && !w.chat.runner.busy && w.waiting?.ops.first?.after?.taskId == t.id,"ordinary day stays local")
    w.discard()
    w.chat.converse("Plan today with Coach",question:"Plan today",coachDraft:true,env:w.env)
    w.assertThat(w.chat.runner.preview != nil,"separate draft needs provider")
    w.chat.runner.preview = nil; w.chat.previewClosed()
  }

  func testWaitingPrivateTimeIsOccupied() async throws {
    let w = try AuditWorld("protected clinic"); defer { w.close() }
    let t = w.job("Pay supplier")
    var g = Goal(seasonId:w.season.id,title:"ONYX surgery"); g.isPrivate = true
    var b = Block(title:"ONYX surgery",goalId:g.id,kind:.protected,start:w.at(0,9),end:w.at(0,11))
    b.protectedGoalId = g.id
    w.seed([t],[b],goals:[g],hidden:false)
    try await w.canned("Book Pay supplier at 10am",w.answer("I’d book Pay supplier.",ops:[w.op("t1",t.title,w.at(0,10))]))
    w.assertThat(!w.sealed.contains("ONYX") && w.waiting == nil,"private protected time remains unavailable and anonymous")
  }
}
