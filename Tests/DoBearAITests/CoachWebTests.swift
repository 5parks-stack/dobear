import XCTest
import DoBearCore
@testable import DoBearAI

/// Coach goes online only for a message the owner asked it to.
final class CoachWebTests: XCTestCase {
  private func preview(_ words: String, web: Bool? = nil, _ change: (inout AISettings) -> Void = { _ in }) -> GatewayPreview {
    var data = AppData()
    data.settings.ai.enabled = true
    data.settings.ai.provider = .codex
    change(&data.settings.ai)
    var i = CoachInput(data: data)
    i.words = words
    i.scope = .suggested(for: words, goals: [])
    if let web { i.scope?.web = web }
    return ContextGateway.preview(skill: .coachChat, input: i)
  }

  func testWordsThatAskForTheWeb() {
    for words in ["Go online and find when the exam is", "Can you check online?", "check online when Wimbledon starts and add it", "Look it up online",
                  "Search the web for a marathon plan", "please search online for flights", "Look on the internet for the date", "Google it",
                  "Check the internet for opening times", "Don’t guess, go online", "Do a quick web search for that",
                  "Move the gym to Friday and check online when the pool opens"] {
      XCTAssertTrue(ChatIntent.asksForWeb(words), words)
    }
    for words in ["Look up my essay task", "Move online banking to Friday", "Go online banking tomorrow", "Don't go online, just answer", "Answer without going online",
                  "Add a task to check online for flights", "Remind me to search the web for a venue", "Finish the online course", "Update the website", "Check the web site copy",
                  "Schedule time to go online and research", "How's my week?", "Do not search the web"] {
      XCTAssertFalse(ChatIntent.asksForWeb(words), words)
    }
  }

  func testOnlyThatMessageGetsWebSearch() {
    let off = preview("When is Wimbledon?"), on = preview("When is Wimbledon?", web: true)
    XCTAssertFalse(off.request.web)
    XCTAssertTrue(off.rawPrompt.contains("browse or reach the network"))
    XCTAssertTrue(on.request.web && on.repairRequest().web)
    XCTAssertTrue(on.rawPrompt.contains("Web search is on for this message only"))
    XCTAssertFalse(on.rawPrompt.contains("browse or reach the network"))
    XCTAssertTrue(on.sharedSummary.contains { $0.hasPrefix("Web search on") })
    XCTAssertNotEqual(off.request.sha256, on.request.sha256)
  }

  func testNeverWithALocalModelOrLabelsOnly() {
    for p in [preview("Go online and check", { $0.provider = .lmStudio }), preview("Go online and check", { $0.labelsOnly = true }), preview("Go online and check", web: false)] {
      XCTAssertFalse(p.request.web)
      XCTAssertTrue(p.rawPrompt.contains("You can't go online for this message") )
    }
  }

  func testNothingButSearchIsOpened() {
    let claude = ClaudeCodeProvider.arguments(web: true)
    XCTAssertEqual(claude[claude.firstIndex(of: "--tools")! + 1], "WebSearch")
    XCTAssertTrue(claude.contains("--safe-mode") && claude.contains("--strict-mcp-config"))
    XCTAssertEqual(ClaudeCodeProvider.arguments(web: false), ClaudeCodeProvider.arguments)
    let file = URL(fileURLWithPath: "/tmp/reply")
    let off = CodexProvider.arguments(output: file), on = CodexProvider.arguments(output: file, web: true)
    XCTAssertTrue(off.contains("web_search=\"disabled\"") && off.contains("code_mode_host"))
    XCTAssertTrue(on.contains("web_search=\"indexed\"") && !on.contains("code_mode_host"))
    XCTAssertEqual(on[on.firstIndex(of: "--sandbox")! + 1], "read-only")
    for tool in ["shell_tool", "unified_exec", "apps", "plugins", "browser_use", "computer_use"] { XCTAssertTrue(on.contains(tool), tool) }
  }

  func testSources() throws {
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let reply = #"{"message":"It starts on 28 June 2027.","ops":[],"sources":["https://www.wimbledon.com/a","file:///etc/hosts","javascript:alert(1)","https://me:pw@example.com","https://www.wimbledon.com/a","https://lta.org.uk","https://a.com","https://b.com"]}"#
    let p = preview("Go online and check when Wimbledon is")
    XCTAssertEqual(try SkillValidator.decode(reply, preview: p, log: log).sources?.map(\.absoluteString), ["https://www.wimbledon.com/a", "https://lta.org.uk", "https://a.com"])
    let extra = reply + "\n\nSources:\n- [Wimbledon](https://www.wimbledon.com/a)"
    XCTAssertEqual(try SkillValidator.decode(extra, preview: p, log: log).message, "It starts on 28 June 2027.")
    XCTAssertEqual(try SkillValidator.decode(#"{"message":"I can't tell.","ops":[]}"#, preview: p, log: log).sources, [])
    XCTAssertNil(try SkillValidator.decode(reply, preview: preview("When is Wimbledon?"), log: log).sources)
  }

  func testAskBeforeSendingAsksAgainForTheWeb() {
    let settings = AISettings(enabled: true)
    var grant = ConversationGrant()
    grant.record(CoachScope(shares: [.tasks]), settings: settings)
    XCTAssertFalse(grant.covers(CoachScope(shares: [.tasks], web: true), settings: settings))
    grant.record(CoachScope(shares: [.tasks], web: true), settings: settings)
    XCTAssertTrue(grant.covers(CoachScope(shares: [.tasks], web: true), settings: settings))
  }

  // MARK: Events found online

  private let cal = AppCalendar.current
  /// Monday 28 December 2026, 9:00.
  private var now: Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 28, hour: 9))! }

  /// What Coach may book after an earlier reply gave the kick-off. `found`: that reply searched the web.
  private func booked(_ title: String, day: Int = 31, hour: Int = 1, minute: Int = 45, found: Bool = true) throws -> EditOp? {
    var data = AppData()
    data.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    var i = CoachInput(data: data)
    i.now = now
    i.words = "add a watch party for it"
    i.history = [CoachTurn(.user, "go online and check"),
                 CoachTurn(.coach, "Chelsea’s next match is away to Ipswich Town on Thursday 31 December at 1:45 AM.", online: found)]
    i.scope = CoachScope(shares: [.goals, .tasks, .schedule])
    let p = ContextGateway.preview(skill: .coachChat, input: i)
    let start = ISO8601DateFormatter().string(from: cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!)
    let reply = #"{"message":"I’d add it.","ops":[],"edits":[{"op":"create","title":"\#(title)","minutes":120,"start":"\#(start)","reason":"Kick-off"}]}"#
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    return try SkillValidator.decode(reply, preview: p, log: log).changeSet?.edits?.first { $0.block != nil }
  }

  func testAnEventFoundOnlineIsBookedAtItsOwnTimeAndPinned() throws {
    let edit = try XCTUnwrap(booked("Chelsea watch party"))
    XCTAssertEqual(edit.block?.isPinned, true)
    XCTAssertTrue(edit.after.hasSuffix("pinned"), edit.after)
    XCTAssertNil(try? booked("Chelsea watch party", hour: 3), "another time that night")
    XCTAssertNil(try? booked("Chelsea watch party", day: 30), "another day")
    XCTAssertNil(try? booked("Statistics revision"), "work that isn't the event")
    XCTAssertNil(try? booked("Chelsea watch party", found: false), "a time Coach only made up")
    XCTAssertEqual(try booked("Statistics revision", day: 29, hour: 10, minute: 0)?.block?.isPinned, false, "ordinary work stays movable")
  }

  func testTheDayATextGives() {
    func day(_ d: Int, _ m: Int = 12) -> Date { cal.date(from: DateComponents(year: m == 12 ? 2026 : 2027, month: m, day: d, hour: 1))! }
    for text in ["on Thursday 31 December at 1:45 AM", "Dec 31st, 1:45", "31st of December", "on Thursday at 1:45 AM"] { XCTAssertTrue(OwnerWords.states(day(31), in: text, now: now), text) }
    XCTAssertTrue(OwnerWords.states(day(29), in: "tomorrow at 8 PM", now: now))
    XCTAssertFalse(OwnerWords.states(day(7, 1), in: "on Thursday 31 December", now: now), "another Thursday")
    XCTAssertFalse(OwnerWords.states(day(7, 1), in: "on Thursday", now: now), "Thursday next week")
  }
}
