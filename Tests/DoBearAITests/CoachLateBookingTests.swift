import DoBearCore
import XCTest

@testable import DoBearAI

/// Coach books past a due date only on the day the owner asked for.
final class CoachLateBookingTests: XCTestCase {
  private let cal = Calendar.current
  /// Tuesday 24 November 2026, 10:00. The essay is due on Wednesday.
  private var now: Date { cal.date(from: DateComponents(year: 2026, month: 11, day: 24, hour: 10))! }
  private func at(_ n: Int, _ hour: Int) -> Date { cal.date(bySettingHour: hour, minute: 0, second: 0, of: cal.date(byAdding: .day, value: n, to: now)!)! }

  private func books(_ words: String, _ day: Int) throws -> Bool {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.settings.planner.workDays = Set(1...7)
    let essay = TaskItem(title: "History essay", estimateMinutes: 60, dueDate: cal.startOfDay(for: at(1, 0)), now: at(-3, 9))
    d.tasks = [essay]
    var input = CoachInput(data: d)
    input.words = words
    input.now = now
    let preview = ContextGateway.preview(skill: .coachChat, input: input)
    let key = try XCTUnwrap(preview.slots.first { $0.value.task.id == essay.id }?.key, words)
    let iso = ISO8601DateFormatter()
    let reply = #"{"message":"Booked.","ops":[{"slot":"\#(key)","item":"History essay","start":"\#(iso.string(from: at(day, 14)))","end":"\#(iso.string(from: at(day, 15)))","reason":"Free then"}]}"#
    let log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    let result = try? SkillValidator.decode(reply, preview: preview, log: log)
    return !(result?.changeSet?.ops.isEmpty ?? true)
  }

  func testADayMentionedInPassingDoesNotAllowALateBooking() throws {
    for words in ["I have class Monday, find time for my essay", "find time for my essay, I'm away on Friday", "book my essay, it's due Wednesday",
                  "book my essay tomorrow", "I've got a shift on Thursday so fit my essay in"] {
      XCTAssertFalse(try books(words, 2), words)
    }
    XCTAssertFalse(try books("I have class Monday, find time for my essay", 6), "nor on that very day")
    XCTAssertTrue(try books("I have class Monday, find time for my essay", 1), "in time is fine")
  }

  func testWhenItIsDueIsNoRequestForTheEvening() {
    for words in ["the reading is due tomorrow night, find time for that", "essay deadline is late Friday so fit it in", "it's due saturday"] {
      XCTAssertFalse(OwnerWords.wantsOffHours(words), words)
    }
    for words in ["book the reading tonight", "it's due friday, i can do it after 7pm", "due monday so put it at the weekend", "due tomorrow can you do tonight"] {
      XCTAssertTrue(OwnerWords.wantsOffHours(words), words)
    }
  }

  func testDueWorkThatOnlyFitsOutsideWorkHoursIsOfferedNotBooked() throws {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    let essay = TaskItem(title: "History essay", estimateMinutes: 60, dueDate: cal.startOfDay(for: at(1, 0)), now: at(-3, 9))
    d.tasks = [essay]
    d.blocks = [0, 1].map { Block(title: "Shift", start: at($0, 9), end: at($0, 18), isPinned: true) }
    func preview(_ words: String) -> GatewayPreview {
      var input = CoachInput(data: d); input.words = words; input.now = now
      return ContextGateway.preview(skill: .coachChat, input: input)
    }
    let p = preview("my history essay is due tomorrow night, find time for it")
    XCTAssertTrue(p.rawPrompt.contains("offerOutsideWorkHours\":"))
    XCTAssertTrue(p.rawPrompt.contains("with their real day and time"))
    XCTAssertFalse(p.rawPrompt.contains("\"outsideWorkHours\":["))
    let iso = ISO8601DateFormatter(), log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
    let key = try XCTUnwrap(p.slots.first { $0.value.task.id == essay.id }?.key)
    let reply = #"{"message":"Booked.","ops":[{"slot":"\#(key)","item":"History essay","start":"\#(iso.string(from: at(0, 20)))","end":"\#(iso.string(from: at(0, 21)))","reason":"Free then"}]}"#
    XCTAssertTrue((try? SkillValidator.decode(reply, preview: p, log: log))?.changeSet?.ops.isEmpty ?? true, "not without asking")
    let asked = preview("my history essay is due tomorrow, book it tonight")
    XCTAssertTrue(asked.rawPrompt.contains("\"outsideWorkHours\":["))
  }

  func testADayOffTheyNameHasRoomAndAShortAnswerKeepsItsRequest() throws {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    d.tasks = [TaskItem(title: "Letter", estimateMinutes: 60, now: at(-3, 9))]
    let friday = (0..<7).first { cal.component(.weekday, from: at($0, 9)) == 6 }!
    func windows(_ words: String, _ history: [CoachTurn] = []) -> Bool {
      var input = CoachInput(data: d); input.words = words; input.now = at(friday, 10); input.history = history
      return ContextGateway.preview(skill: .coachChat, input: input).rawPrompt.contains("\"outsideWorkHours\":[")
    }
    XCTAssertTrue(windows("move Letter to a free time tomorrow afternoon"), "a Saturday")
    XCTAssertFalse(windows("move Letter to Monday afternoon"))
    XCTAssertFalse(windows("Letter is due tomorrow, find time for it"))
    XCTAssertTrue(windows("2pm", [CoachTurn(.user, "move Letter to tomorrow"), CoachTurn(.coach, "What time tomorrow?")]))
    XCTAssertFalse(windows("2pm", [CoachTurn(.user, "move Letter to tomorrow"), CoachTurn(.coach, "Moved.")]), "not an answer")
  }

  func testTheDayTheOwnerAskedForIsTheirsToChoose() throws {
    for (words, day) in [("book my essay on Friday", 3), ("it's due Wednesday but put my essay on Friday", 3), ("put my essay on the 27th", 3), ("move my essay to 27 Nov", 3),
                         ("put my essay at the weekend", 4), ("book my essay next week", 7), ("book my essay after Friday", 4), ("late is fine, I'm free Friday for my essay", 3)] {
      XCTAssertTrue(try books(words, day), words)
    }
    XCTAssertFalse(try books("book my essay on Friday", 4), "Saturday isn't Friday")
    XCTAssertFalse(try books("put my essay on the 27th", 4))
  }
}

extension CoachLateBookingTests {
  /// Coach asks "Would 07:00 to 08:00 tomorrow work?" without repeating the task's name.
  func testAYesToAnOfferedTimeBooksThatTaskAtThatTimeOnly() throws {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
    let essay = TaskItem(title: "History essay", estimateMinutes: 60, dueDate: cal.startOfDay(for: at(1, 0)), now: at(-3, 9))
    let lab = TaskItem(title: "Lab report", estimateMinutes: 60, dueDate: cal.startOfDay(for: at(1, 0)), now: at(-3, 9))
    d.tasks = [essay, lab]
    d.blocks = [0, 1].map { Block(title: "Shift", start: at($0, 9), end: at($0, 18), isPinned: true) }
    func booked(_ reply: String, _ words: String = "yes, do that", task: TaskItem? = nil, day: Int = 1, hour: Int = 7) throws -> Bool {
      let task = task ?? essay
      var input = CoachInput(data: d); input.now = now; input.words = words
      input.history = [CoachTurn(.user, "find time for my essay"), CoachTurn(.coach, reply), CoachTurn(.user, words)]
      let p = ContextGateway.preview(skill: .coachChat, input: input)
      let key = try XCTUnwrap(p.slots.first { $0.value.task.id == task.id }?.key)
      let iso = ISO8601DateFormatter(), log = AIRequestLogEntry(skill: "coachChat", provider: .codex, sharedSummary: [], characterCount: 0, outcome: "")
      let json = #"{"message":"I’d book it.","ops":[{"slot":"\#(key)","item":"\#(task.title)","start":"\#(iso.string(from: at(day, hour)))","end":"\#(iso.string(from: at(day, hour + 1)))","reason":"You agreed"}]}"#
      return !((try? SkillValidator.decode(json, preview: p, log: log))?.changeSet?.ops.isEmpty ?? true)
    }
    let offer = "I’d keep the Lab report. The history essay won’t fit within your work hours. Would 07:00 to 08:00 tomorrow work?"
    XCTAssertTrue(try booked(offer))
    XCTAssertTrue(try booked(offer + "\n[Proposed: due Lab report: Fri 25 Dec → Thu 24 Dec; new task History essay: New → 1 h. The owner kept this, so it is done.]"), "the note after Keep")
    XCTAssertTrue(try booked("The Lab report still fits, but there’s no room for the history essay. Would 7am tomorrow work?"))
    XCTAssertFalse(try booked(offer, "no, leave it"), "only a yes")
    XCTAssertFalse(try booked(offer, task: lab), "not the other task")
    XCTAssertFalse(try booked("The history essay won’t fit, and nor will the Lab report. Would 07:00 tomorrow work?"), "named last wins")
    XCTAssertFalse(try booked(offer, hour: 8), "the end of the offer isn't a start")
    XCTAssertFalse(try booked(offer, hour: 19), "07:00 is the morning")
    XCTAssertFalse(try booked(offer.replacingOccurrences(of: "07:00 to 08:00 tomorrow", with: "19:00 tomorrow"), day: 0, hour: 19), "not another day")
    XCTAssertFalse(try booked("The history essay won’t fit. Would 07:00 or 19:00 tomorrow work?"), "two times need a choice")
  }

  func testPromptPreservesDeadlineOnExplicitLateMove() {
    XCTAssertTrue(CoachSkill.chatInstructions.contains("keep the deadline unchanged"))
    XCTAssertTrue(CoachSkill.chatInstructions.contains("without editing the rule"))
  }
}
