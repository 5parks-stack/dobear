import DoBearCore
import XCTest

@testable import DoBearAI

/// Chat with Claude or Codex sends each thing once, and leaves out far-off tasks unless the message needs them.
final class CoachLeanTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_768_400_000)
  private func preview(_ words: String, history: [CoachTurn] = [], provider: AIProviderKind = .claudeCode) -> GatewayPreview {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: provider, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.planner.workDays = Set(1...7)
    d.tasks = (0..<120).map { TaskItem(title: "Errand \($0)", estimateMinutes: 30, now: now) }
    d.tasks.append(TaskItem(title: "Renew passport", estimateMinutes: 30, now: now))
    let booked = d.tasks[100]
    let start = now.addingTimeInterval(86400)
    d.blocks = [Block(title: booked.title, taskId: booked.id, start: start, end: start.addingTimeInterval(1800))]
    var i = CoachInput(data: d); i.now = now; i.words = words; i.history = history
    return ContextGateway.preview(skill: .coachChat, input: i)
  }
  private func json(_ p: GatewayPreview) throws -> [String: Any] {
    let body = p.rawPrompt.components(separatedBy: "<data>\n").last!.components(separatedBy: "\n</data>").first!
    return try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
  }
  private func titles(_ p: GatewayPreview) throws -> [String] { (try json(p)["tasks"] as! [[String: Any]]).compactMap { $0["title"] as? String } }

  func testSendsBookedNamedAndLikelyTasksOnly() throws {
    let p = preview("put the passport thing on friday")
    let sent = try titles(p)
    XCTAssertEqual(sent.count, 41)
    XCTAssertTrue(sent.contains("Renew passport"))
    XCTAssertTrue(sent.contains("Errand 100"), "booked work is always there")
    XCTAssertEqual(try json(p)["tasksNotShown"] as? Int, 80)
    let rows = try json(p)["candidates"] as! [[String: String]]
    XCTAssertEqual(rows.compactMap { $0["action"] }, ["move"], "a task waiting for a time carries its own slot instead")
    XCTAssertEqual((try json(p)["tasks"] as! [[String: Any]]).filter { $0["slot"] != nil }.count, 40)
  }

  func testWholeListMessagesGetTheWholeList() throws {
    for words in ["delete everything thats more than 2 weeks overdue", "merge the duplicates", "how many errands do i have", "clean up my list"] {
      XCTAssertEqual(try titles(preview(words)).count, 121, words)
    }
    let after = [CoachTurn(.user, "merge the duplicates"), CoachTurn(.coach, "Shall I merge the 12 copies?")]
    XCTAssertEqual(try titles(preview("yes", history: after)).count, 121, "a yes still sees what was offered")
    XCTAssertEqual(try titles(preview("I have too much going on, sort everything out")).count, 41)
  }

  func testTimesAreShortAndReadBack() throws {
    let p = preview("move errand 100 to saturday")
    let start = try XCTUnwrap((try json(p)["blocks"] as! [[String: Any]]).first?["start"] as? String)
    XCTAssertEqual(start.count, 16, start)
    XCTAssertEqual(EditValidator.localTime(start), now.addingTimeInterval(86400).addingTimeInterval(-now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)))
    XCTAssertNil(EditValidator.localTime("tomorrow"))
  }

  /// Only DoBear's own rules go in the reusable part, identical for every message.
  func testRulesAreTheSameForEveryMessage() throws {
    let a = preview("move errand 100 to saturday"), b = preview("I have too much work for the next 2-3 days"), c = preview("only plan study after 6pm")
    let head = try XCTUnwrap(a.request.head)
    XCTAssertEqual(head, b.request.head); XCTAssertEqual(head, c.request.head)
    XCTAssertFalse(head.contains("Errand")); XCTAssertFalse(head.contains("saturday"))
    XCTAssertEqual(Data(head.utf8) + a.request.rest, a.request.bytes)
    XCTAssertEqual(a.repairRequest(["x"]).head, head)
    XCTAssertTrue(a.request.isChat && a.repairRequest(["x"]).isChat)
  }
}
