import DoBearCore
import XCTest

@testable import DoBearAI

final class RestDaySkillTests: XCTestCase {
  func testRestDayMovesOfferedBlockOnly() throws {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let task = TaskItem(title: "Write draft")
    let block = Block(title: "Write draft", taskId: task.id, start: now.addingTimeInterval(3 * 3600), end: now.addingTimeInterval(4 * 3600))
    d.tasks = [task]
    d.blocks = [block]
    var i = CoachInput(data: d)
    i.now = now
    let window = DateInterval(start: now.addingTimeInterval(86400), duration: 4 * 3600)
    i.interval = DateInterval(start: now.addingTimeInterval(80000), duration: 7 * 86400)
    i.candidates = [CandidateSlot(taskID: task.id, blockID: block.id, window: window)]
    let p = ContextGateway.preview(skill: .restDay, input: i)
    XCTAssertTrue(p.sharedSummary.contains("Planner: 1 candidate slots"))
    let log = AIRequestLogEntry(skill: "restDay", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let iso = ISO8601DateFormatter()
    func reply(_ start: Date) -> String {
      "{\"message\":\"Moved it to tomorrow.\",\"ops\":[{\"slot\":\"slot1\",\"reason\":\"Rest\",\"start\":\"\(iso.string(from: start))\",\"end\":\"\(iso.string(from: start.addingTimeInterval(3600)))\"}]}"
    }
    let ok = try SkillValidator.decode(reply(window.start), preview: p, log: log)
    XCTAssertEqual(ok.changeSet?.title, "Rest day")
    XCTAssertEqual(ok.changeSet?.ops.first?.kind, .move)
    XCTAssertEqual(ok.changeSet?.ops.first?.before?.id, block.id)
    // Back onto the rest day (outside the offered window) is rejected.
    XCTAssertThrowsError(try SkillValidator.decode(reply(block.start), preview: p, log: log))
  }
}
