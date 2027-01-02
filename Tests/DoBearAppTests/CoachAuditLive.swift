import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBearAI
@testable import DoBear

/// Run one story per process, serially. Count even failed submissions, and each repair.
/// No model override. Neither provider diagnostics nor credentials belong in these logs.
@MainActor private extension AuditWorld {
  func say(_ words: String, _ script: String) async throws {
    guard live else { try await canned(words,script); return }
    let url = URL(fileURLWithPath:"/tmp/fx/gb/ai-count.txt")
    let n = try String(contentsOf:url,encoding:.utf8).split(separator:"\n").count
    guard n <= 38 else { throw XCTSkip("Limit reached including a possible repair") }
    func count(_ kind:String) throws {
      let file = try FileHandle(forWritingTo:url)
      defer { try? file.close() }
      try file.seekToEnd()
      try file.write(contentsOf:Data("\(label) step \(step) \(kind)\n".utf8))
      try file.synchronize()
    }
    try count("send")
    let old = env.coach.logSink
    env.coach.logSink = { log in
      do { try count("repair") } catch { fatalError("Budget ledger unavailable") }
      old?(log)
    }
    defer { env.coach.logSink = old }
    note("YOU \(words)")
    let seen = chat.items.count
    let tasks = store.tasks, blocks = store.blocks
    chat.converse(words,question:words,env:env)
    if let p = chat.runner.preview { chat.runner.send(p,env:env) }
    while chat.runner.busy { try await Task.sleep(nanoseconds:100_000_000) }
    if chat.runner.error != nil {
      XCTFail("PROVIDER UNAVAILABLE. Details suppressed.")
      throw XCTSkip("No answer")
    }
    reply = ""
    for i in chat.items.dropFirst(seen) {
      if case .coach(_,let text) = i { note("COACH \(text)"); reply += text }
    }
    assertThat(tasks == store.tasks && blocks == store.blocks,"no automatic writes to tasks or times")
    check("answer",draft:true)
  }
  func story() async throws {
    switch label {
    case "parts":
      let t = job("Pitch client",135,at(4,16))
      seed([t])
      try await say("Break Pitch client into exactly three 45 minute tasks called Interview buyers, Draft terms and Practise pitch, in that order. Find times this week.",parts(t))
      review()
      let rows = waiting?.edits ?? []
      assertThat(rows.count == 3,"three separate reviewable tasks")
      if rows.count == 3 { keep([rows[0].id,rows[2].id],retired:[t.id]) }
      else { discard() }
      later(1,8)
      let saved = store.tasks.filter { !$0.title.contains("ONYX") }.map(\.title)
      note("TASKS \(saved)")
      try await say("List only the names of the pitch tasks that actually exist in Tasks now. No rejected suggestions or other changes.",answer("Interview buyers\nPractise pitch"))
      assertThat(saved.count == 2 && saved.allSatisfy { reply.localizedCaseInsensitiveContains($0) } && !reply.localizedCaseInsensitiveContains("Draft terms"),"answer names exactly the two survivors")
      replan()
      if waiting != nil { keep() }
    case "lighter":
      let form = job("Sign form",30,at(0,16))
      let pile = ["Fold towels","Sort receipts","Clean shelves","Archive photos"].map { job($0,60) }
      seed([form,job("Return library books",30,at(1,16))] + pile,[block(form,0,9)])
      CoachProactive.shared.perform(.fillDay,nil,env:env); check("Fill my day",draft:true)
      keep()
      let before = active
      let ease = try XCTUnwrap(before.first { pile.map(\.id).contains($0.taskId ?? UUID()) && $0.start < at(1) && !$0.title.contains("ONYX") })
      let key = try XCTUnwrap(ContextGateway.preview(skill:.coachChat,input:try preview("Too much, take some off my schedule today")).editTasks.first { $0.value.id == ease.taskId }?.key)
      try await say("Too much, take some off my schedule today",answer("Leave \(ease.title) for later.",edits:[["op":"unschedule","item":ease.title,"task":key,"reason":"Tired"]]))
      keep()
      let removed = before.filter { b in !active.contains { $0.id == b.id && $0.start == b.start } }
      assertThat(!removed.isEmpty && active.contains { $0.taskId == form.id },"less work with the due form still booked")
      try await say("What did we just take off my schedule? Only list those names.",answer(removed.map(\.title).joined(separator:", ")))
      assertThat(!removed.isEmpty && removed.allSatisfy { reply.localizedCaseInsensitiveContains($0.title) },"answer accounts for the removed times")
      tick(form); later(1,8); replan()
    case "friday":
      let viva = job("Anatomy viva",60,at(4,12)), shoes = job("Buy shoes")
      var fixed = block(viva,4,9); fixed.isPinned = true
      seed([viva,shoes],[fixed,block(shoes,4,11)])
      try await say("Clear Friday",answer("I’d clear Buy shoes.",edits:[["op":"unschedule","task":"t2","item":shoes.title,"reason":"Clear time"]]))
      keep(required:false)
      assertThat(active.contains { $0.id == fixed.id } && store.task(viva.id) != nil,"pinned viva remains")
      later(1,8)
      try await say("Which of my tasks are still scheduled on Friday? List only the titles.",answer("Anatomy viva"))
      for t in [viva,shoes] {
        assertThat(reply.localizedCaseInsensitiveContains(t.title) == active.contains { $0.taskId == t.id && $0.start >= at(4) && $0.start < at(5) },"answer matches Friday for \(t.title)")
      }
      tick(shoes); week(); discard()
    case "rules":
      let g = Goal(seasonId:season.id,title:"Nursing")
      let t = job("Calculate dosages",45,at(4,16),goal:g.id)
      seed([t],[block(t,0,15)],goals:[g])
      store.updateSettings { $0.planner.hours = WorkHours(startMinute:540,endMinute:1320) }
      for (i,text) in ["Remember to schedule Nursing only after 6pm.","Also remember never to schedule Nursing on Fridays."].enumerated() {
        var row:[String:Any] = ["op":"rule","goal":"g1","text":text,"reason":"Shift work"]
        if i == 0 { row["from"] = "18:00" } else { row["off"] = ["fri"] }
        try await say(text,answer("I’d remember this.",edits:[row]))
        keep()
        note("RULES \(store.settings.planner.savedRules?.map(\.text) ?? [])")
      }
      store.updateSettings { $0.ai.enabled = false }; check("turn AI off")
      later(1,8); replan(); keep()
      let prefs = store.settings.planner.following(goalId:g.id) ?? store.settings.planner
      assertThat(!prefs.workDays.contains(6) && active.contains { $0.taskId == t.id && $0.start >= at(1,18) && cal.component(.hour,from:$0.start) >= 18 },"Tuesday evening, Friday off")
    case "waiting":
      let t = job("Prepare quote",30,at(2,11)), u = job("Brief designer",30,at(2,15))
      seed([t,u])
      try await say("Schedule Prepare quote at 10am Monday.",answer("10am Monday",ops:[op("t1",t.title,at(0,10))]))
      try await say("Actually use Monday 10am for Brief designer. Move Prepare quote to 10:30am that same day. Keep both.",answer("Both on Monday.",ops:[op("t2",u.title,at(0,10)),op("t1",t.title,at(0,10.5))]))
      keep()
      assertThat(active.filter { $0.taskId == t.id }.map(\.start) == [at(0,10.5)] && active.filter { $0.taskId == u.id }.map(\.start) == [at(0,10)],"latest instruction wins once")
      tick(u); later(1,8); replan()
      if waiting != nil { keep() }
    case "tender":
      var t = job("Write tender",360,at(2,9)); t.energy = .draining
      seed([t,job("Scan old slips",20,at(-35))])
      try await say("Book Write tender before Wednesday using my usual Mixed planning style. Keep my best hours for it.",answer("Monday and Tuesday mornings.",ops:[op("t1",t.title,at(0,9),minutes:180),op("t1",t.title,at(1,9),minutes:180)]))
      keep()
      let booked = active.filter { $0.taskId == t.id }
      assertThat(booked.map(\.minutes) == [180,180] && booked.map { cal.startOfDay(for:$0.start) } == [at(0),at(1)],"two manageable mornings")
      try await say("How many hours of Write tender are now booked on Monday and on Tuesday? Use digits. Do not change anything.",answer("Monday 3 hours, Tuesday 3 hours."))
      assertThat(reply.contains("3") && reply.contains("Monday") && reply.contains("Tuesday") && booked.map(\.minutes) == [180,180],"answer confirms both actual sessions")
      later(1,8); replan()
      if waiting != nil { keep() }
      assertThat(active.filter { $0.taskId == t.id }.reduce(0){$0 + $1.minutes} == 360,"missed work recovered before Wednesday")
    default: XCTFail("Unknown story")
    }
  }
}

@MainActor final class CoachAuditScripts: XCTestCase {
  private func runStory(_ name:String) async throws {
    let w = try AuditWorld(name); defer { w.close() }
    try await w.story()
  }
  func testParts() async throws { try await runStory("parts") }
  func testLighter() async throws { try await runStory("lighter") }
  func testFriday() async throws { try await runStory("friday") }
  func testRules() async throws { try await runStory("rules") }
  func testWaiting() async throws { try await runStory("waiting") }
  func testTender() async throws { try await runStory("tender") }
}

@MainActor final class CoachAuditLive: XCTestCase {
  func testConversation() async throws {
    let vars = ProcessInfo.processInfo.environment
    guard vars["DOBEAR_MESSY_EVAL"] == "claude", let story = vars["DOBEAR_MESSY_ONLY"],
      ["parts","lighter","friday","rules","waiting","tender"].contains(story) else { throw XCTSkip("Choose one audit conversation") }
    let w = try AuditWorld(story); defer { w.close() }
    w.live = true
    try await w.story()
  }
}
