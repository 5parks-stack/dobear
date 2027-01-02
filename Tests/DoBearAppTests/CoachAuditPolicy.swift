import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBearAI
@testable import DoBear

@MainActor final class CoachAuditPolicy: XCTestCase {
  func testPrivateRenameDoesNotExposeFormerName() async throws {
    let w = try AuditWorld("rename after chat"); defer { w.close() }
    var t = w.job("Marigold oncology")
    w.seed([t])
    try await w.canned("What call should I make?",w.answer("Marigold oncology is the call to make."))
    t.isPrivate = true; t.title = "Specialist"
    w.action("rename and mark private") { TaskFlow.save([t], store:w.store) }
    _ = try w.preview("What is next?")
    w.assertThat(!w.sealed.contains("Marigold oncology"),"old app-written title no longer shareable")
  }

  func testFocusOnlyConsent() throws {
    let w = try AuditWorld("routine"); defer { w.close() }
    w.seed([w.job("General checkup")])
    w.store.mutate(undoable:false) { $0.habits = [Habit(title:"Night breathing practice")] }
    _ = try w.preview("What habit did I miss?",scope:CoachScope(shares:[.focus]))
    w.assertThat(w.sealed.contains("Night breathing practice") && !w.sealed.contains("General checkup"),"focus and habits alone is enough")
  }

  private func missed(_ names: [String], event: Bool, enabled: Bool = true) async throws {
    for name in names {
      let w = try AuditWorld(name); defer { w.close() }
      let t = w.job(name,40,w.at(-2,14)), u = w.job("Issue refund",30,w.at(1,15))
      w.seed([t,u])
      w.store.updateSettings { $0.planner.leavePastEventsAlone = enabled }
      let service = CoachProactive.shared
      let card = service.nudges(w.env).first { $0.taskID == t.id && $0.kind == .overdueTask }
      let offer = card.flatMap { service.bookChange($0,env:w.env) }
      w.note("card \(card?.title ?? "none") Book \(offer.map(CoachProposalText.lines) ?? [])")
      w.assertThat((offer == nil) == event,"overdue card distinguishes events from unfinished work")
      let input = try w.preview("Find useful time for my backlog")
      let p = ContextGateway.preview(skill:.coachChat,input:input)
      let candidate = p.slots.first { $0.value.task.id == t.id }
      w.assertThat((candidate == nil) == event,"Coach slots for work only")
      if let candidate {
        try await w.canned(input.words,w.answer("I'd book \(name).",ops:[w.op(candidate.key,name,w.at(0,10),minutes:40)]))
        w.assertThat(!event || w.waiting == nil,"no expired appointment offered")
        w.discard()
      }
      if let light = w.env.planner.lightDay(reflections:[]) {
        w.note("Fill \(CoachProposalText.lines(light.plan))")
        w.assertThat(!event || !light.plan.ops.contains { $0.after?.taskId == t.id },"Fill skips old sittings")
      }
      let past = w.block(t,-2,14)
      w.store.mutate(undoable:false) { $0.blocks.append(past) }
      w.last[past.id] = past
      w.replan()
      let moved = w.waiting?.ops.contains { $0.after?.taskId == t.id } == true
      w.assertThat(event != moved,"Replan distinguishes past event from useful work")
      w.discard()
      try await w.canned("I am behind. Catch up.",w.answer("I’d recover missed work.",edits:[["op":"catchUp","reason":"Missed"]]))
      w.assertThat((w.waiting?.ops.contains { $0.after?.taskId == t.id } == true) != event,"Coach catch-up does the same")
      w.discard()
      let missedPreview = try w.preview("Can you schedule the missed work?")
      let missedOp = ContextGateway.preview(skill:.coachChat,input:missedPreview).slots.first { $0.value.task.id == t.id }
      if let missedOp {
        try await w.canned(missedPreview.words,w.answer("I'd move \(name).",ops:[w.op(missedOp.key,name,w.at(0,11),minutes:40)]))
        w.assertThat(!event || w.waiting == nil,"a missed block cannot bypass the past-event check")
      }
    }
  }
  func testPastEventsAreOrdinaryWorkByDefault() async throws { try await missed(["Final exam", "Dentist appointment", "Flight BA 123 to Rome"], event: false, enabled: false) }
  func testPastExamAcrossRoutes() async throws { try await missed(["Statistics Final exam","Dental appointment","Panel interview"],event:true) }

  func testExpiredTravelAndRoomNumbers() async throws { try await missed(["Flight BA 123 to Rome","Final exam in Hall B","Interview with Lina"],event:true) }

  func testUsefulWorkAboutEvents() async throws { try await missed(["Econometrics essay","Reimburse cancelled flight","Summarise recorded interview"],event:false) }

  func testGoalPaceChangesTwoHourPlan() throws {
    var load = [Int]()
    for progress in [80.0,1.0] {
      let w = try AuditWorld("progress \(progress)"); defer { w.close() }
      var g = Goal(seasonId:w.season.id,title:"Translation",targetValue:100,unit:"pages",progressValue:progress,now:w.at(-7))
      g.progressMeasure = .count; g.weeklyHours = 10
      w.seed((1...5).map { w.job("Chapter \($0)",30,nil,goal:g.id) },goals:[g],hidden:false)
      w.store.mutate(undoable:false) {
        $0.seasons[0].start = w.at(-42)
        $0.settings.planner.hours = WorkHours(startMinute:540,endMinute:660)
      }
      let pace = w.env.trajectory(g).status
      w.note("pace \(pace)")
      w.assertThat(progress == 1 ? [.behind,.offTrack].contains(pace) : pace == .ahead,"opposite trajectories")
      w.chat.converse("Plan today",question:"Plan today",env:w.env)
      w.check("Plan today",draft:true)
      let n = (w.waiting?.ops ?? []).compactMap(\.after).reduce(0){ $0 + $1.minutes }
      load.append(n)
      w.discard()
    }
    XCTAssertEqual(load,[90,120],"Ahead leaves a buffer, behind uses the available two hours")
  }

  func testSameNamedErrandsWithDifferentDates() throws {
    let w = try AuditWorld("school fees"); defer { w.close() }
    var t = w.job("Pay fees",20,w.at(0,13)), u = w.job("Pay fees",20,w.at(2,13))
    t.notes = "Asha's nursery"; u.notes = "Noah's music school"
    w.seed([t,u],hidden:false)
    w.env.planWeek()
    let blocks = try XCTUnwrap(w.waiting).ops.compactMap(\.after)
    w.note("two different children \(blocks.map(w.when))")
    w.assertThat(Set(blocks.compactMap(\.taskId)) == [t.id,u.id] && blocks.allSatisfy { $0.end <= ($0.taskId == t.id ? t : u).dueDate! },"both genuine payments booked on time")
  }

  func testEveningOffProtectsDueForm() throws {
    let w = try AuditWorld("licence"); defer { w.close() }
    let t = w.job("Submit licence",30,w.at(0,20))
    w.seed([t],[w.block(t,0,19)])
    let p = w.env.planner.eveningOff(DateInterval(start:w.at(0),end:w.at(1)))
    w.note("evening off \(p.map(CoachProposalText.lines) ?? [])")
    w.assertThat(p == nil,"do not clear the only slot for a due licence")
  }

  func testDueWorkBeatsMissedNoDeadline() throws {
    let w = try AuditWorld("grant"); defer { w.close() }
    let m = w.job("Sort images",90), t = w.job("File grant",90,w.at(0,10.5))
    w.seed([m,t],[w.block(m,-1,10)],hidden:false)
    w.replan()
    w.assertThat(!(w.waiting?.ops ?? []).compactMap(\.after).contains { $0.taskId == m.id && $0.start < w.at(0,10.5) },"recovery leaves the last slot for the grant")
    if w.waiting != nil { w.keep() }
    w.env.present(w.env.planDay()); w.check("Plan today",draft:true)
    w.assertThat((w.waiting?.ops ?? []).contains { $0.after?.taskId == t.id && $0.after!.end <= w.at(0,10.5) } || w.active.contains { $0.taskId == t.id && $0.end <= w.at(0,10.5) },"grant fits")
  }

  func testThreeErrandsAndBehindGoal() throws {
    for freeTomorrow in [true,false] {
      let w = try AuditWorld("errands tomorrow \(freeTomorrow)"); defer { w.close() }
      var g = Goal(seasonId:w.season.id,title:"Portfolio",targetValue:100,unit:"studies",progressValue:1,now:w.at(-42)); g.progressMeasure = .count; g.weeklyHours = 6
      let goal = w.job("Paint study",90,nil,goal:g.id)
      let small = ["Buy stamps","Post parcel","Collect lamp"].map { w.job($0,30,w.at(1,17)) }
      w.seed(small + [goal],goals:[g],hidden:false)
      w.store.mutate(undoable:false) { $0.seasons[0].start = w.at(-42) }
      w.meeting("Class",w.at(0,10.5),w.at(0,18))
      if !freeTomorrow { w.meeting("Care",w.at(1,9),w.at(1,18)) }
      w.note("pace \(w.env.trajectory(g).status)")
      w.assertThat([.behind,.offTrack].contains(w.env.trajectory(g).status),"goal is behind")
      w.week()
      let ops = (w.waiting?.ops ?? []).compactMap(\.after)
      w.assertThat(ops.contains { $0.taskId == goal.id && $0.start == w.at(0,9) },"goal gets today's only opening")
      for t in small {
        w.assertThat(freeTomorrow ? ops.contains { $0.taskId == t.id && $0.start >= w.at(1) && $0.end <= t.dueDate! }
          : (w.waiting?.notPlaced ?? w.store.data.notPlaced ?? []).contains(t.id),"\(t.title) tomorrow or visibly unplaced")
      }
    }
  }

  func testHardWorkFirstThenTheFormDueToday() throws {
    let w = try AuditWorld("writer"); defer { w.close() }
    var t = w.job("Write essay",120,w.at(3,11)); t.energy = .draining
    let form = w.job("Sign form",20,w.at(0,17))
    w.seed([form,t],hidden:false)
    w.env.present(w.env.planDay()); w.check("Plan today",draft:true)
    let rows = try XCTUnwrap(w.waiting).ops.compactMap(\.after).sorted { $0.start < $1.start }
    w.assertThat(rows.first?.taskId == t.id && rows.contains { $0.taskId == form.id && $0.end <= w.at(0,17) },"essay in fresh hours, form in time")
  }
}
