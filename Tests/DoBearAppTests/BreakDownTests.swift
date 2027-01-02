import DoBearAI
import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Breaking down a task from chat to Keep, the way the app does it, with a made-up reply in place of the Coach.
@MainActor final class BreakDownTests: XCTestCase {
  private struct Reply: SealedProvider {
    let kind = AIProviderKind.codex
    let text: String
    func status() async -> ProviderStatus { ProviderStatus(available: true, detail: "") }
    func complete(_ request: SealedRequest) async throws -> String { text }
  }
  private var folder: URL!
  private var env: AppEnvironment!
  private var goal = Goal(title: "9 in economics")
  private var store: DataStore { env.store }
  private var now = Date()

  private func at(_ day: Int, _ hour: Int) -> Date {
    env.calendar.date(bySettingHour: hour, minute: 0, second: 0, of: env.calendar.date(byAdding: .day, value: day, to: env.calendar.startOfDay(for: now))!)!
  }

  override func setUp() async throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-parts-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    now = env.calendar.date(from: DateComponents(year: 2040, month: 5, day: 16, hour: 10))!
    AppClock.override = now
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.planner.workDays = Set(1...7)
      d.settings.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 17 * 60)
      d.settings.planner.avoidsMeals = false
      d.settings.ai = AISettings(enabled: true, provider: .codex, sharing: Dictionary(uniqueKeysWithValues: DataCategory.allCases.map { ($0, .full) }))
      d.goals = [self.goal]
      d.tasks = [TaskItem(title: "Understand fiscal policy", goalId: self.goal.id, estimateMinutes: 180)]
    }
  }
  override func tearDown() async throws {
    AppClock.override = nil
    env = nil
    try? FileManager.default.removeItem(at: folder)
  }

  private func json() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(store.data), as: UTF8.self)
  }

  private func plan() async throws -> ChangeSet {
    let text = #"{"message":"Three parts.","ops":[],"edits":[{"op":"planWork","task":"t1","title":"Understand fiscal policy","tag":"fiscal","parts":[{"title":"Taxes","minutes":60,"note":"Write a summary"},{"title":"Debt","minutes":60,"note":"Explain a deficit"},{"title":"Past papers","minutes":60,"note":"Mark two answers"}],"reason":"Smaller"}]}"#
    let coach = CoachService(data: { self.store.data }, providers: { _ in [Reply(text: text)] })
    var input = CoachInput(data: store.data)
    input.words = CoachBreakdown.question
    input.now = now
    input.events = env.busyForCoach(DateInterval(start: now, end: at(14, 0)))
    input.waiting = env.coachChat.waiting(store)
    let result = try await coach.send(coach.preview(skill: .coachChat, input: input))
    return try XCTUnwrap(result.changeSet)
  }

  func testKeepThenOneUndo() async throws {
    let waiting = Block(title: "Dentist", start: at(0, 10), end: at(1, 17))
    env.proposeChangeSet(ChangeSet(source: .user, title: "Dentist", ops: [ChangeOp(kind: .add, before: nil, after: waiting, reason: "")]))
    let set = try await plan()
    XCTAssertTrue((set.edits ?? []).compactMap(\.block).allSatisfy { $0.start >= waiting.end }, "clear of what is waiting")
    env.proposeCoachPlan(set)
    let all = try XCTUnwrap(store.pendingChangeSet)
    XCTAssertEqual(all.changeCount, 4)
    let before = try json()
    XCTAssertTrue(env.accept(all, only: CoachProposalText.defaultSelection(all), kept: true))
    XCTAssertEqual(store.tasks.map(\.title), ["Taxes", "Debt", "Past papers"])
    XCTAssertEqual(store.blocks.count, 4)
    XCTAssertNil(store.undo())
    XCTAssertEqual(try json(), before)
  }

  func testAPartWhoseTimeWentIsStillAdded() async throws {
    env.proposeCoachPlan(try await plan())
    let set = try XCTUnwrap(store.pendingChangeSet)
    let first = try XCTUnwrap(set.edits?.first?.block)
    // Kept a while later: the first time has passed and something new sits on the second.
    AppClock.override = first.end
    let second = try XCTUnwrap(set.edits?[1].block)
    store.mutate(undoable: false) { $0.blocks.append(Block(title: "Call", start: second.start, end: second.end)) }
    XCTAssertTrue(env.accept(set, only: CoachProposalText.defaultSelection(set), kept: true))
    XCTAssertEqual(store.tasks.count, 3)
    // Parts stay in order, so none is booked ahead of the first. New times wait for a Keep of their own.
    XCTAssertEqual(store.blocks.compactMap(\.taskId).count, 0)
    let offer = try XCTUnwrap(store.pendingChangeSet)
    let next = offer.ops.compactMap(\.after)
    XCTAssertEqual(next.compactMap(\.taskId), store.tasks.filter { set.edits?.compactMap(\.parts?.first?.id).contains($0.id) == true }.map(\.id))
    XCTAssertTrue(zip(next, next.dropFirst()).allSatisfy { $0.end <= $1.start } && next.allSatisfy { $0.start >= first.end })
    XCTAssertTrue(env.accept(offer, kept: true))
    XCTAssertEqual(store.blocks.compactMap(\.taskId).count, next.count)
  }

  func testOfferedOnlyWhereItWorks() throws {
    let task = try XCTUnwrap(store.tasks.first)
    XCTAssertTrue(CoachBreakdown.offered(task, store))
    XCTAssertEqual(CoachBreakdown.biggest(store).map(\.id), [task.id])
    XCTAssertTrue(OwnerWords.clockMinutes(in: CoachBreakdown.question).isEmpty)
    var secret = task
    secret.isPrivate = true
    XCTAssertFalse(CoachBreakdown.offered(secret, store))
    store.updateSettings { $0.ai.privateGoalIds = [self.goal.id] }
    XCTAssertFalse(CoachBreakdown.offered(task, store))
    store.updateSettings { $0.ai.privateGoalIds = []; $0.ai.enabled = false }
    XCTAssertFalse(CoachBreakdown.offered(task, store))
  }
}
