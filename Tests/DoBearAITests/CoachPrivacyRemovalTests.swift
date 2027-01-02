import DoBearCore
import XCTest

@testable import DoBearAI

/// Private names and unshared habits stay on this Mac; lightening the load takes off only what may go.
final class CoachPrivacyRemovalTests: XCTestCase {
  private let cal = AppCalendar.current
  private var now: Date {
    cal.dateInterval(of: .weekOfYear, for: Date(timeIntervalSince1970: 1_768_400_000))!.start.addingTimeInterval(9 * 3600)
  }
  private func data() -> AppData {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .claudeCode,
      sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.planner.workDays = Set(1...7)
    return d
  }
  private func preview(_ d: AppData, _ words: String, history: [CoachTurn] = [], scope: CoachScope? = nil) -> GatewayPreview {
    var input = CoachInput(data: d)
    input.now = now; input.words = words; input.history = history; input.scope = scope
    return ContextGateway.preview(skill: .coachChat, input: input)
  }
  private func at(_ day: Int, _ title: String, task: UUID? = nil, goal: UUID? = nil) -> Block {
    let start = now.addingTimeInterval(Double(day) * 86400 + 3600)
    return Block(title: title, taskId: task, goalId: goal, start: start, end: start.addingTimeInterval(3600))
  }

  func testPrivateNamesNeverLeaveInAppText() {
    var d = data()
    let secret = Goal(title: "Hartley debt", isPrivate: true)
    d.goals = [secret]
    d.settings.ai.privateTags = ["health"]
    var tagged = TaskItem(title: "Clinic; results"); tagged.tags = ["health"]
    d.tasks = [TaskItem(title: "Ring Dr Moss", isPrivate: true), tagged, TaskItem(title: "Pay Sam", goalId: secret.id), TaskItem(title: "Write intro")]
    let reply = "I moved Ring Dr Moss for Hartley debt.\n[Proposed: move Ring Dr Moss from Mon to Tue; drop Clinic; results: On your list → Deleted; "
      + "move Write intro from Mon to Tue; book Pay Sam Tue 10:00. The owner kept this, so it is done.]"
    let p = preview(d, "Move write intro, and my words say Ring Dr Moss", history: [CoachTurn(.user, "what about Pay Sam?"), CoachTurn(.coach, reply)])
    for request in [p.rawPrompt, String(decoding: p.repairRequest(["Ring Dr Moss overlaps Hartley debt"]).bytes, as: UTF8.self)] {
      let history = request.components(separatedBy: "\"history\"").last!.components(separatedBy: "\n</data>").first!
      XCTAssertFalse(history.contains("for Hartley"), history)
      XCTAssertFalse(history.contains("Clinic"), history)
      XCTAssertFalse(history.contains("move Ring"), history)
      XCTAssertTrue(history.contains("3 other changes"), history)
      XCTAssertTrue(history.contains("move Write intro from Mon to Tue"), history)
      XCTAssertTrue(history.contains("what about Pay Sam?"), "typed words stay")
    }
    let note = String(decoding: p.repairRequest(["Ring Dr Moss overlaps Hartley debt"]).bytes, as: UTF8.self).components(separatedBy: "could not use your last reply:").last!
    XCTAssertFalse(note.contains("Ring Dr Moss"))
    XCTAssertFalse(note.contains("Hartley"))
  }

  func testHabitsGoOnlyWithFocusAndHabits() {
    var d = data()
    let habit = Habit(title: "Morning swim")
    var task = TaskItem(title: "Swim lengths"); task.habitId = habit.id
    d.habits = [habit]; d.tasks = [task, TaskItem(title: "Write intro")]
    d.blocks = [at(1, "Swim lengths", task: task.id)]
    let history = [CoachTurn(.coach, "Ok.\n[Proposed: move Swim lengths from Mon to Tue. Waiting.]")]
    var off = d; off.settings.ai.sharing[.focusEnergy] = .off
    let scoped = CoachScope(shares: [.goals, .tasks, .schedule])
    for p in [preview(off, "plan my week", history: history), preview(d, "plan my week", history: history, scope: scoped)] {
      XCTAssertFalse(p.rawPrompt.contains("Morning swim"))
      XCTAssertFalse(p.rawPrompt.contains("Swim lengths"))
      XCTAssertTrue(p.rawPrompt.contains("Write intro"))
      XCTAssertTrue(p.rawPrompt.contains(#""title":"busy""#), p.rawPrompt)
    }
    let on = preview(d, "plan my week")
    XCTAssertTrue(on.rawPrompt.contains("Morning swim"))
    XCTAssertTrue(on.rawPrompt.contains("Swim lengths"))
  }

  private func week() -> (AppData, loose: Block, dentist: Block, pinned: Block, exam: Block, task: TaskItem) {
    var d = data()
    var goal = Goal(title: "Learn Spanish"); goal.priority = .worth
    let exam = TaskItem(title: "Physics exam revision", estimateMinutes: 60, dueDate: now.addingTimeInterval(3 * 86400))
    let dentist = TaskItem(title: "Dentist", estimateMinutes: 60, dueDate: now.addingTimeInterval(4 * 86400))
    let loose = at(1, "Learn Spanish", goal: goal.id)
    let visit = at(2, "Dentist", task: dentist.id)
    var pinned = at(3, "Piano"); pinned.isPinned = true
    let revise = at(4, "Physics exam revision", task: exam.id)
    d.goals = [goal]; d.tasks = [exam, dentist]; d.blocks = [loose, visit, pinned, revise]
    return (d, loose, visit, pinned, revise, exam)
  }
  private func reply(_ p: GatewayPreview, _ edit: String) throws -> SkillResult {
    let log = AIRequestLogEntry(skill: "coachChat", provider: .claudeCode, sharedSummary: [], characterCount: 0, outcome: "")
    return try SkillValidator.decode(#"{"message":"Ok.","ops":[],"edits":[\#(edit)]}"#, preview: p, log: log, allowIncompleteFallback: true)
  }
  private func takes(_ block: Block, _ p: GatewayPreview) -> Bool {
    guard let ref = p.blockRefs.first(where: { $0.value.id == block.id })?.key else { return false }
    return (try? reply(p, #"{"op":"unschedule","block":"\#(ref)","reason":"x"}"#))?.changeSet?.ops.map(\.kind) == [.remove]
  }
  private func deletes(_ p: GatewayPreview) -> Bool {
    (try? reply(p, #"{"op":"delete","task":"t1","reason":"x"}"#))?.changeSet?.edits?.map(\.kind) == [.drop]
  }

  func testAskingAboutAHabitByNameOffersFocusAndHabits() {
    let gym = Habit(title: "Gym", schedule: .timesPerWeek, timesPerWeek: 3, now: Date())
    XCTAssertTrue(CoachScope.suggested(for: "cancel gym tomorrow", goals: [], habits: [gym]).shares.contains(.focus))
    XCTAssertFalse(CoachScope.suggested(for: "cancel the dentist tomorrow", goals: [], habits: [gym]).shares.contains(.focus))
  }

  func testTakeSomeOffOnlyTakesWhatMayGo() {
    let w = week()
    for words in ["Take some off", "I have too much on, take some off", "can you clear some of it, I'm overwhelmed"] {
      let p = preview(w.0, words)
      XCTAssertTrue(takes(w.loose, p), words)
      XCTAssertFalse(takes(w.pinned, p), words)
      XCTAssertFalse(takes(w.exam, p), words)
      XCTAssertFalse(takes(w.dentist, p), words)
      XCTAssertFalse(deletes(p), words)
    }
    let yes = preview(w.0, "yes", history: [CoachTurn(.user, "too much"), CoachTurn(.coach, "Shall I take some off?")])
    XCTAssertTrue(takes(w.loose, yes))
    XCTAssertFalse(takes(w.exam, yes))
    XCTAssertFalse(deletes(yes))
  }

  func testNamedRemovalsStillWork() {
    let w = week()
    XCTAssertTrue(takes(w.dentist, preview(w.0, "cancel the dentist")))
    XCTAssertTrue(takes(w.dentist, preview(w.0, "I'm overwhelmed, cancel the dentist")))
    XCTAssertFalse(takes(w.exam, preview(w.0, "take some off but keep the physics exam")))
    XCTAssertTrue(takes(w.pinned, preview(w.0, "take the piano off Thursday")))
    XCTAssertTrue(takes(w.exam, preview(w.0, "yes", history: [CoachTurn(.coach, "I'd take Physics exam revision off.")])))
    XCTAssertFalse(deletes(preview(w.0, "take the physics exam revision off")))
    for words in ["delete the physics exam revision", "get rid of the revision task", "scrap it, the revision"] {
      XCTAssertTrue(deletes(preview(w.0, words)), words)
    }
    XCTAssertTrue(deletes(preview(w.0, "yes", history: [CoachTurn(.coach, "Want me to delete the physics exam revision?")])))
  }
}

extension CoachPrivacyRemovalTests {
  func testNegatedScrapAndCancelCannotDeleteTasks() {
    let w = week()
    for words in ["don't scrap the physics exam revision", "move my day but do not cancel that task"] {
      XCTAssertFalse(deletes(preview(w.0, words)), words)
    }
    XCTAssertTrue(deletes(preview(w.0, "scrap the physics exam revision")))
  }
}
