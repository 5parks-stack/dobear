import XCTest
@testable import DoBearAI
import DoBearCore

/// Optional: DOBEAR_LIVE_LMSTUDIO=1 swift test --filter LiveLocalCoachTests (needs LM Studio running; synthetic data only).
final class LiveLocalCoachTests: XCTestCase {
  func testFreeTimeQuestion() async throws {
    try XCTSkipUnless(ProcessInfo.processInfo.environment["DOBEAR_LIVE_LMSTUDIO"] != nil)
    var cal = Calendar.current; cal.timeZone = .current
    let now = cal.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
    func at(_ h: Int) -> Date { cal.date(bySettingHour: h, minute: 0, second: 0, of: now)! }
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .lmStudio)
    d.settings.planner.workDays = Set(1...7)
    d.tasks = [TaskItem(title: "Write essay draft", dueDate: cal.date(byAdding: .day, value: 2, to: now))]
    var input = CoachInput(data: d)
    input.now = now
    input.events = [
      ExternalEvent(id: "a", calendarId: "c", calendarTitle: "W", title: "Lecture", start: at(11), end: at(13), isAllDay: false, isPrivate: false),
      ExternalEvent(id: "b", calendarId: "c", calendarTitle: "W", title: "Gym", start: at(15), end: at(16), isAllDay: false, isPrivate: false),
    ]
    input.words = "how much free time do I have left today, and when is the essay due?"
    input.scope = CoachScope.suggested(for: input.words, goals: [])
    input.scope?.shares.formUnion([.schedule, .tasks])
    let p = ContextGateway.preview(skill: .coachChat, input: input)
    let reply = try await LMStudioProvider(settings: d.settings.ai).complete(p.request)
    print("LIVE REPLY:", reply)
    XCTAssertTrue(p.rawPrompt.contains("freeMinutesLeftToday"))
    XCTAssertTrue(reply.contains("300") || reply.contains("5 hours"), reply)  // 10–11, 13–15, 16–18
  }
}
