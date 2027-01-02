import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBearAI
@testable import DoBear

@MainActor final class CoachAuditEdges: XCTestCase {
  func testAmbiguousDayAndSeparatedDay() async throws {
    for words in ["Book the report due Monday before lunch","I have class Monday. Book the report early."] {
      let w = try AuditWorld(words); defer { w.close() }
      let t = w.job("Report",30,w.at(0,12))
      w.seed([t],hidden:false)
      try await w.canned(words,w.answer("I'd use Monday at 14:00.",ops:[w.op("t1",t.title,w.at(0,14))]))
      w.assertThat(w.waiting?.ops.first?.after.map { $0.end <= t.dueDate! } ?? true,"do not turn a deadline or class into permission")
    }
  }

  func testUnambiguousLateNeedsWarning() async throws {
    let w = try AuditWorld("deliberately late"); defer { w.close() }
    let t = w.job("Refund",30,w.at(0,12))
    w.seed([t],hidden:false)
    w.acceptedLate = [t.id]
    try await w.canned("Put Refund on Tuesday at 11am even though it will be late.",w.answer("Tuesday at 11am.",ops:[w.op("t1",t.title,w.at(1,11))]))
    let p = try XCTUnwrap(w.waiting)
    let text = w.reply + CoachProposalText.lines(p).joined() + p.ops.map(\.reason).joined()
    w.assertThat(p.ops.first?.after?.start == w.at(1,11) && (text.contains("late") || text.contains("after its due")),"name the cost of an explicit late booking")
  }

  func testNoRoomBeforeNine() async throws {
    let w = try AuditWorld("district nurse"); defer { w.close() }
    let t = w.job("Upload report",60,w.at(1,9))
    w.seed([t],hidden:false)
    w.meeting("Clinic",w.at(0,9),w.at(0,18))
    try await w.canned("Can you fit Upload report in before its deadline?",w.answer("I’d use this evening.",ops:[w.op("t1",t.title,w.at(0,19),minutes:60)]))
    w.assertThat(w.waiting == nil && w.reply.localizedCaseInsensitiveContains("evening") && (w.reply.contains("?") || w.reply.contains("doesn’t fit") || w.reply.contains("Left out")),"explain the problem, offer the evening, await agreement")
    w.discard(); w.week()
    w.assertThat(w.waiting?.ops.isEmpty != false,"no silent late or after-hours booking in ordinary week either")
  }

  func testEarlierStepRefusedAtKeep() throws {
    let w = try AuditWorld("architect"); defer { w.close() }
    let a = w.job("Inspect site",60,w.at(1,15))
    var b = w.job("Draw plans",90,w.at(2,15)); b.dependsOn = [a.id]
    var c = w.job("Issue estimate",30,w.at(3,15)); c.dependsOn = [b.id]
    w.seed([a,b,c],hidden:false)
    let proposed = [w.block(a,0,9),w.block(b,0,10),w.block(c,0,12)]
    w.env.proposeChangeSet(ChangeSet(source:.ai,title:"Site visit and quote",ops:proposed.map { ChangeOp(kind:.add,before:nil,after:$0,reason:"Before deadline") }))
    w.check("review a chain of new bookings",draft:true)
    let rows = try XCTUnwrap(w.waiting).ops.compactMap(\.after)
    w.assertThat(rows.count == 3,"the whole chain was proposed")
    let slot = try XCTUnwrap(rows.first { $0.taskId == a.id })
    w.meeting("School exit",slot.start,slot.end)
    w.keep(required:false)
    w.assertThat(w.active.isEmpty && !w.lastNotice.isEmpty,"reject and explain downstream bookings")
    w.later(1,8); w.week()
    if w.waiting != nil { w.keep() }
  }

  func testDuePulledForwardWhileReviewIsOpen() async throws {
    let w = try AuditWorld("earlier courier"); defer { w.close() }
    var t = w.job("Send signed contract",30,w.at(2,15))
    w.seed([t])
    try await w.canned("Find a time for Send signed contract",w.answer("Tomorrow morning.",ops:[w.op("t1",t.title,w.at(1,10))]))
    w.review()
    t.dueDate = w.at(0,15)
    w.action("client needs it today") { TaskFlow.save([t],store:w.store) }
    w.keep(required:false)
    w.assertThat(w.active.allSatisfy { $0.end <= t.dueDate! } && !w.lastNotice.isEmpty,"late row explained and skipped")
    w.week(); w.discard(); w.later(1,8)
  }

  func testFinishFirstWithRoom() throws {
    let w = try AuditWorld("film editor"); defer { w.close() }
    let t = w.job("Render documentary",360,w.at(2,12))
    w.seed([t],hidden:false)
    w.store.updateSettings { $0.planner.workStyle = .finishFirst }
    w.week()
    w.assertThat(w.waiting?.ops.compactMap(\.after).map(\.minutes) == [360],"finish first directive")
  }

  func testProtectedSessionsWithPrerequisiteAndMissedPart() throws {
    let w = try AuditWorld("public tender"); defer { w.close() }
    let a = w.job("Read scoring criteria",30,w.at(0,10))
    var b = w.job("Write tender",360,w.at(3,9)); b.energy = .draining; b.dependsOn = [a.id]
    var reserved = Block(title:"Tender window",kind:.protected,start:w.at(0,10),end:w.at(0,13))
    reserved.protectedTaskId = b.id
    w.seed([a,b],[w.block(a,0,9),reserved],hidden:false)
    w.later(0,9.5); w.tick(a)
    w.week()
    let proposal = try XCTUnwrap(w.waiting)
    w.assertThat(proposal.ops.compactMap(\.after).filter { $0.taskId == b.id }.map(\.minutes) == [180,180],"split uses reserved and open sessions")
    w.keep()
    w.later(1,8); w.replan()
    if w.waiting != nil { w.keep() }
    let times = w.active.filter { $0.taskId == b.id }
    w.assertThat(times.map(\.minutes) == [180,180] && Set(times.map { w.cal.startOfDay(for:$0.start) }) == [w.at(1),w.at(2)],"Tuesday and Wednesday still fit before Thursday")
  }

  func testHalfKeptLongWork() throws {
    let w = try AuditWorld("long translation"); defer { w.close() }
    let t = w.job("Translate article",360,w.at(3,9))
    w.seed([t],hidden:false)
    w.week()
    let rows = try XCTUnwrap(w.waiting?.ops)
    w.assertThat(rows.count == 2,"two reviewable sessions")
    if let first = rows.first { w.keep([first.id],required:false) }
    w.assertThat(w.active.reduce(0){ $0 + $1.minutes } <= 180,"never silently expand selection")
    w.week()
    let combined = (w.waiting?.applied(to:w.store.blocks) ?? w.store.blocks).filter { $0.taskId == t.id }
    w.assertThat(combined.reduce(0){$0 + $1.minutes} == 360,"remainder still offered once")
    w.discard(); w.later(1,8); w.replan()
  }
}
