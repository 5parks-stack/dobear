import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBearAI
@testable import DoBear

@MainActor final class CoachAuditJourneys: XCTestCase {
  private func stale(_ change: String) async throws {
    for provider in [AIProviderKind.claudeCode,.lmStudio] {
      let w = try AuditWorld("\(provider) \(change)",provider:provider); defer { w.close() }
      let t = w.job("Call lender",60,w.at(2,14)), next = w.job("Check invoice",30,w.at(2,16))
      w.seed([t,next])
      let words = "Schedule Call lender and Check invoice on Monday morning."
      let preview = ContextGateway.preview(skill:.coachChat,input:try w.preview(words))
      let loan = try XCTUnwrap(preview.slots.first { $0.value.task.id == t.id })
      let bill = try XCTUnwrap(preview.slots.first { $0.value.task.id == next.id })
      let answer = w.answer("Two jobs on Monday.",ops:[w.op(loan.key,t.title,w.at(0,10),minutes:60),w.op(bill.key,next.title,w.at(0,11))])
      try await w.canned(words,answer) {
        if change == "book" {
          w.action("manual 16:00") { w.env.apply(.add,before:nil,after:w.block(t,0,16),reason:"By hand") }
        } else {
          var revised = t
          revised.estimateMinutes = 15
          w.action("shorten to 15") { TaskFlow.save([revised],store:w.store) }
        }
      }
      w.assertThat(w.reply.contains(t.title) && w.reply.contains("Left out"),"explain the changed item")
      w.review(); w.keep()
      w.assertThat(w.active.filter { $0.taskId == t.id }.map(\.start) == (change == "book" ? [w.at(0,16)] : []),"manual action wins")
      w.assertThat(w.active.contains { $0.taskId == next.id },"keep unaffected row")
      w.later(1,8); w.replan(); w.discard()
    }
  }
  func testBankManuallyBookedInFlight() async throws { try await stale("book") }
  func testBankShortenedInFlight() async throws { try await stale("shorten") }

  func testNoRepairAfterPrivacyChange() async throws {
    let w = try AuditWorld("privacy during send"); defer { w.close() }
    let t = w.job("Willow counselling")
    w.seed([t])
    let input = try w.preview("Schedule my open task")
    var attempts = 0
    let provider = ScriptedCoach(kind:.claudeCode,answer:"invalid") {
      attempts += 1
      w.store.mutate { $0.tasks[0].isPrivate = true }
    }
    let service = CoachService(data:{ w.store.data }, providers:{ _ in [provider] })
    do {
      _ = try await service.send(service.preview(skill:.coachChat,input:input))
      XCTFail("invalid response accepted")
    } catch is CoachSendFailure {}
    XCTAssertEqual(attempts,1,"never repeat an old prompt after privacy changes")
  }
  func testCardLeftInTheChatWhileTheOwnerActs() async throws {
    for change in ["book","shorten"] {
      let w = try AuditWorld("card \(change)"); defer { w.close() }
      let t = w.job("Call lender",60,w.at(2,14))
      w.seed([t])
      try await w.canned("Schedule Call lender for Monday at 10am",w.answer("I suggest Monday at 10:00.",ops:[w.op("t1",t.title,w.at(0,10),minutes:60)]))
      if change == "book" {
        w.action("manual 16:00") { w.env.apply(.add,before:nil,after:w.block(t,0,16),reason:"By hand") }
      } else {
        var shorter = t; shorter.estimateMinutes = 15
        w.action("shorten to 15") { TaskFlow.save([shorter],store:w.store) }
      }
      w.review(); w.keep(required:false)
      w.assertThat(w.active.filter { $0.taskId == t.id }.map(\.start) == (change == "book" ? [w.at(0,16)] : []),"manual \(change) wins")
      w.assertThat(w.lastNotice.contains(t.title),"says why")
    }
  }

  func testPrivateCatchUpAndFollowUp() async throws {
    let w = try AuditWorld("Mia"); defer { w.close() }
    var g = Goal(seasonId:w.season.id,title:"ONYX fertility"); g.isPrivate = true
    let t = w.job("ONYX consultation forms",30,w.at(2,16),goal:g.id)
    let u = w.job("Print statement",30,w.at(3,16))
    w.seed([t,u],[w.block(t,-1,10),w.block(u,-1,11)],goals:[g],hidden:false)
    try await w.canned("I’m behind. Catch me up.",w.answer("I’d find time for missed work.",edits:[["op":"catchUp","reason":"Catch up"]]))
    w.assertThat(!w.sealed.contains("ONYX"),"first request is clean")
    w.keep()
    w.assertThat(w.active.contains { $0.taskId == t.id },"local planner recovers private work")
    w.later(1,8)
    _ = try w.preview("What changed?")
    w.note("second request history " + (w.sealed.components(separatedBy:"\"history\":").last.map { String($0.prefix(480)) } ?? ""))
    w.assertThat(!w.sealed.contains("ONYX"),"no private local titles in second request")
    w.tick(u); w.replan(); w.discard()
  }

  private func rules(_ sequence: [String]) async throws {
    let w = try AuditWorld(sequence.joined(separator:" ")); defer { w.close() }
    let g = Goal(seasonId:w.season.id,title:"Nursing")
    let t = w.job("Calculate dosages",45,w.at(4,16),goal:g.id)
    w.seed([t],[w.block(t,0,15)],goals:[g])
    for kind in sequence {
      let words = ["pm":"Only study Nursing after 6pm","off":"No Nursing on Fridays","again":"Always start Nursing after 6pm","fri":"Fridays from 10am are fine now for Nursing"][kind]!
      var e: [String:Any] = ["op":"rule","goal":"g1","text":words,"reason":"Placement limit"]
      if kind == "off" { e["off"] = ["fri"] }
      else if kind == "fri" { e["from"] = "10:00"; e["days"] = ["fri"] }
      else { e["from"] = "18:00" }
      try await w.canned(words,w.answer("I’d remember \(words).",edits:[e]))
      w.keep()
      w.note("saved \((w.store.settings.planner.savedRules ?? []).map { $0.text + " " + $0.times() })")
    }
    // Store.updateSettings is explicitly outside the undo stack.
    w.store.updateSettings { $0.ai.enabled = false }; w.check("turn AI off")
    w.later(1,8)
    let prefs = w.store.settings.planner.following(goalId:g.id) ?? w.store.settings.planner
    w.assertThat(prefs.hours(on:w.at(1),calendar:w.cal).startMinute == 1080,"Tuesday still evening only")
    if sequence.contains("off") {
      w.assertThat(sequence.last == "fri" ? prefs.workDays.contains(6) && prefs.hours(on:w.at(4),calendar:w.cal).startMinute == 600 : !prefs.workDays.contains(6),"Friday exception")
    } else { w.assertThat(w.store.settings.planner.savedRules?.count == 1,"equivalent rule remembered once") }
    w.replan(); w.keep()
    w.assertThat(w.active.contains { $0.taskId == t.id && w.cal.component(.hour,from:$0.start) >= 18 },"offline Replan honours afternoon restriction")
    w.week(); w.discard()
  }

  func testShiftRules() async throws { try await rules(["pm","off"]) }

  func testShiftRulesReverse() async throws { try await rules(["off","pm"]) }

  func testShiftRulesReworded() async throws { try await rules(["pm","again"]) }

  func testShiftFridayRelaxation() async throws { try await rules(["pm","off","fri"]) }

  private func pitch(_ phase: String) async throws {
    let w = try AuditWorld("Pitch "+phase); defer { w.close() }
    let t = w.job("Pitch client",135,w.at(4,16))
    w.seed([t])
    try await w.canned("Break down Pitch client",w.parts(t))
    w.review()
    let rows = try XCTUnwrap(w.waiting?.edits)
    let first = try XCTUnwrap(rows.first?.block)
    if phase == "after" { w.keep(retired:[t.id]) }
    w.meeting("Hospital",first.start,first.end)
    if phase != "after" {
      let chosen = phase == "partial" ? Set([rows[0].id,rows[2].id]) : Set(rows.map(\.id))
      w.keep(chosen,retired:[t.id])
      w.assertThat(w.store.tasks.filter { $0.tags.contains("pitch") }.count == chosen.count,"all and only kept tasks")
    } else { w.replan(); w.keep() }
    let firstKept = w.store.tasks.first { $0.title == "Interview buyers" }
    w.assertThat(firstKept != nil && (w.active.isEmpty || w.active.first?.taskId == firstKept?.id),"chain starts at research")
    w.later(1,8); w.replan()
    if w.waiting != nil { w.keep() }
    w.discard()
  }

  func testMeetingBeforeKeep() async throws { try await pitch("before") }

  func testMeetingBeforePartialKeep() async throws { try await pitch("partial") }

  func testMeetingAfterKeep() async throws { try await pitch("after") }

  func testReviewOutcomesAfterPartialKeepAndUndo() async throws {
    let w = try AuditWorld("Jo"); defer { w.close() }
    let t = w.job("Pitch client",135,w.at(4,16))
    w.seed([t])
    try await w.canned("Break down Pitch client",w.parts(t)); w.review()
    let rows = try XCTUnwrap(w.waiting?.edits)
    let before = w.snapshot()
    w.keep([rows[0].id,rows[2].id],retired:[t.id])
    w.later(1,8)
    let input = try w.preview("Which tasks did I actually keep?")
    let text = try XCTUnwrap(input.history.last?.text)
    w.note(text)
    w.assertThat(!text.contains("Draft terms") || !text.contains("The owner kept this, so it is done."),"no blanket kept status on omitted draft")
    w.assertThat(w.store.undo() == nil && w.snapshot() == before,"undo restores parent the next day")
    w.expected = Set(w.store.tasks.map(\.id)); w.check("Undo")
    let undone = try w.preview("Did I undo it?")
    w.assertThat(undone.history.last?.text.contains("The owner kept this") != true,"history no longer claims kept")
  }

  func testBookCardThenSchoolMeeting() throws {
    let w = try AuditWorld("parent"); defer { w.close() }
    let t = w.job("Pay aftercare",30,w.at(-1,17))
    w.seed([t])
    let card = try XCTUnwrap(CoachProactive.shared.nudges(w.env).first { $0.taskID == t.id })
    CoachProactive.shared.perform(.bookSlot,card,env:w.env)
    w.check("Book",draft:true)
    let b = try XCTUnwrap(w.waiting?.ops.first?.after)
    w.assertThat(b.start == card.slot?.start,"time matches card")
    w.meeting("Headteacher",b.start,b.end)
    w.keep(required:false)
    w.assertThat(!w.active.contains { $0.start == b.start },"avoid meeting")
    w.later(1,9); w.replan(); w.discard()
  }

  func testTwoWaitingChangesAndManualCorrection() async throws {
    let w = try AuditWorld("freelancer"); defer { w.close() }
    let t = w.job("Prepare quote",30,w.at(2,11))
    let u = w.job("Brief designer",30,w.at(2,15))
    w.seed([t,u])
    try await w.canned("Book Prepare quote at 10am Monday",w.answer("I suggest 10:00 for Prepare quote.",ops:[w.op("t1",t.title,w.at(0,10))]))
    try await w.canned("Book Brief designer at 10am Monday instead, find another time for the quote.",w.answer("I suggest 10:00 for Brief designer.",ops:[w.op("t2",u.title,w.at(0,10))]))
    w.keep()
    w.assertThat(w.active.count == 2 && w.active.first?.taskId == u.id,"new request wins without dropping earlier one")
    let latest = try w.preview("What changed?")
    w.note(latest.history.map(\.text).joined(separator:"\n"))
    if let b = w.active.first(where: { $0.taskId == t.id }) {
      w.assertThat(latest.history.contains { $0.text.contains(t.title) && $0.text.contains(TimeFormat.time(b.end)) },"history includes retimed quote")
    }
    w.tick(u); w.later(1,9); w.replan(); w.keep(); w.discard()
  }
}
