import DoBearCore
import XCTest

@testable import DoBearAI

final class LabelsOnlyTests: XCTestCase {
  func testLabelsOnlySendsCodesAndDecodesLocally() throws {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var d = AppData()
    d.settings.ai = AISettings(
      enabled: true, provider: .codex,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }),
      labelsOnly: true)
    d.settings.planner.rules = ["Zanzibar-rule never before nine"]
    let fitness = Goal(title: "Quokka Marathon", unit: "Wombat-units", notes: "Goal-note-Xylo")
    let other = Goal(title: "Platypus Book")
    let m1 = Milestone(goalId: fitness.id, title: "Base-Phase-Narwhal", order: 0)
    let m2 = Milestone(goalId: fitness.id, title: "Speed-Phase-Okapi", order: 1)
    d.goals = [fitness, other]
    d.milestones = [m1, m2]
    var run = TaskItem(
      title: "Run 5k Axolotl", goalId: fitness.id, milestoneId: m2.id, notes: "Task-note-Pangolin",
      subtasks: [Subtask(title: "Lace-shoes-Capybara", isDone: true), Subtask(title: "Stretch-Ibex")],
      estimateMinutes: 40, tags: ["tag-Tapir"])
    run.waitingOn = "Waiting-Gecko"
    let outline = TaskItem(title: "Outline Chinchilla", goalId: other.id)
    let loose = TaskItem(title: "Buy milk Lemur")
    d.tasks = [run, outline, loose]
    d.blocks = [
      Block(title: "Block-Meerkat", start: now.addingTimeInterval(36000), end: now.addingTimeInterval(37800)),
      Block(title: "Run 5k Axolotl", taskId: run.id, goalId: fitness.id,
            start: now.addingTimeInterval(40000), end: now.addingTimeInterval(41000)),
    ]
    d.reflections = [Reflection(kind: .note, date: now, text: "Journal-Hedgehog")]
    var input = CoachInput(data: d)
    input.now = now
    input.words = "Message-Armadillo, move it to tomorrow"
    input.history = [CoachTurn(.user, "History-Ocelot")]
    input.events = [
      ExternalEvent(
        id: "e1", calendarId: "c", calendarTitle: "Cal-Jackal", title: "Dentist Walrus",
        start: now.addingTimeInterval(3600), end: now.addingTimeInterval(5400), isAllDay: false,
        isPrivate: false)
    ]
    input.facts = [CoachFact(text: "Run 5k Axolotl slipped", plainText: "A task has slipped 2 times this week.", taskIDs: [run.id])]
    let window = DateInterval(start: now.addingTimeInterval(7200), duration: 7200)
    input.candidates = [.init(taskID: run.id, window: window)]

    let p = ContextGateway.preview(skill: .coachChat, input: input)
    let sent = p.rawPrompt + p.sharedSummary.joined(separator: "\n")
    for text in [
      "Quokka", "Platypus", "Narwhal", "Okapi", "Axolotl", "Pangolin", "Capybara", "Ibex", "Tapir",
      "Gecko", "Chinchilla", "Lemur", "Meerkat", "Hedgehog", "Armadillo", "Ocelot", "Walrus", "Jackal",
      "Xylo", "Wombat", "Zanzibar",
    ] {
      XCTAssertFalse(sent.contains(text), text)
    }
    XCTAssertEqual(p.rawPrompt, String(decoding: p.request.bytes, as: UTF8.self))
    XCTAssertTrue(p.rawPrompt.contains(CoachSystemPrompt.labelsOnlyNote.trimmingCharacters(in: .whitespacesAndNewlines)))

    let body = p.rawPrompt.components(separatedBy: "\n<data>\n").last!.components(separatedBy: "\n</data>").first!
    let json = try JSONSerialization.jsonObject(with: Data(body.utf8)) as! [String: Any]
    let goals = json["goals"] as! [[String: Any]]
    XCTAssertEqual(goals.map { $0["title"] as? String }, ["G1", "G2"])
    XCTAssertEqual((goals[0]["milestones"] as! [[String: Any]]).map { $0["code"] as? String }, ["G1.1", "G1.2"])
    let tasks = json["tasks"] as! [[String: Any]]
    XCTAssertEqual(tasks.map { $0["title"] as? String }, ["G1.2.1", "G2.0.1", "T1"])
    XCTAssertEqual(tasks[0]["subtasks"] as? Int, 2)
    XCTAssertEqual(tasks[0]["minutes"] as? Int, 40)
    let calendar = json["calendar"] as! [[String: String]]
    XCTAssertEqual(calendar.map { $0["title"]! }, ["busy"])
    XCTAssertEqual(calendar.compactMap { $0["code"] }, ["E1"])
    let blocks = json["blocks"] as! [[String: Any]]
    XCTAssertEqual(blocks.map { $0["title"] as? String }, ["busy", "G1.2.1"])
    XCTAssertEqual((json["candidates"] as! [[String: String]]).first?["task"], "G1.2.1")
    XCTAssertTrue(p.sharedSummary.contains("Tasks: G1.2.1 · G2.0.1 · T1"))

    // A coded reply decodes into the right ChangeSet, with real titles for display.
    let iso = ISO8601DateFormatter()
    let reply = """
      {"message":"Put G1.2.1 in the 7am window, before E1.","ops":[{"slot":"slot1","start":"\(iso.string(from: window.start))","end":"\(iso.string(from: window.start.addingTimeInterval(2400)))","reason":"G1.2 needs G1.2.1 done"}]}
      """
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "Sent")
    let result = try SkillValidator.decode(reply, preview: p, log: log)
    XCTAssertEqual(result.message, "Put Run 5k Axolotl in the 7am window, before Dentist Walrus.")
    let op = try XCTUnwrap(result.changeSet?.ops.first)
    XCTAssertEqual(op.kind, .add)
    XCTAssertEqual(op.after?.taskId, run.id)
    XCTAssertEqual(op.after?.title, "Run 5k Axolotl")
    XCTAssertEqual(op.reason, "Speed-Phase-Okapi needs Run 5k Axolotl done")
    XCTAssertEqual(p.displayText("G1 and G1.2 and T9"), "Quokka Marathon and Speed-Phase-Okapi and T9")

    // Old settings JSON without the field still decodes, as off.
    var old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(AISettings())) as! [String: Any]
    old.removeValue(forKey: "labelsOnly")
    let decoded = try JSONDecoder().decode(AISettings.self, from: JSONSerialization.data(withJSONObject: old))
    XCTAssertFalse(decoded.isLabelsOnly)
  }
}
