import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Faults found while going through setup on a fresh install.
@MainActor final class SetupFixesTests: XCTestCase {
  private final class Lists: RemindersService, @unchecked Sendable {
    var chosen: String?
    func remindersAccess() -> AccessState { .granted }
    func requestRemindersAccess() async -> Bool { true }
    func lists() -> [CalendarInfo] {
      ["Fixed", "Reminders"].map { CalendarInfo(id: $0, title: $0, sourceTitle: "iCloud", colorHex: "#000000", isWritable: true) }
    }
    func defaultListId() -> String? { chosen }
    func sync(tasks: [TaskItem], listId: String?) async throws -> [TaskItem] { tasks }
    func sync(tasks: [TaskItem], listId: String?, review: SyncDeletionReview) async throws -> (tasks: [TaskItem], review: SyncDeletionReview) { (tasks, review) }
  }

  private var env: AppEnvironment!
  private var store: DataStore { env.store }
  override func setUp() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dobear-setup-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
  }
  private func open(_ ramble: String = "Get a job") -> OnboardingFlow {
    let flow = OnboardingFlow()
    flow.attach(env)
    store.updateSettings { $0.userName = "Sam" }
    flow.journey.welcomed = true
    flow.advance()
    flow.journey.coachChosen = true
    flow.journey.ramble = ramble
    flow.advance(); flow.advance()
    XCTAssertEqual(flow.journey.step, .week)
    return flow
  }

  func testRemindersUsesTheRealDefaultListAndNeverTheFirst() async {
    let lists = Lists()
    env.remindersService = lists
    let flow = open()
    await flow.connectReminders()
    XCTAssertNil(store.settings.remindersListId, "no default list: the user picks one")
    lists.chosen = "Reminders"
    await flow.connectReminders()
    XCTAssertEqual(store.settings.remindersListId, "Reminders")
    XCTAssertEqual(flow.defaultList, "Reminders")
  }

  func testCommitmentsKeepTheirTimeClearAndBecomeASupportArea() throws {
    let flow = open()
    let before = try XCTUnwrap(flow.journey.freeHours)
    flow.addCommitment("School")
    let c = try XCTUnwrap(flow.journey.commitments?.first)
    XCTAssertLessThan(try XCTUnwrap(flow.journey.freeHours), before - 15, "School hours aren’t free")
    let area = try XCTUnwrap(store.goal(c.id))
    XCTAssertTrue(area.isSupportArea)
    XCTAssertEqual(store.data.protectedRules?.first?.protectedGoalId, area.id)

    flow.advance()
    XCTAssertTrue(flow.journey.milestones(for: c.id).isEmpty, "no made-up tasks for a support area")
    XCTAssertFalse(flow.journey.milestones.isEmpty)
    flow.advance(); flow.journey.drawSignature = false; flow.journey.signature = "Sam"; flow.advance()
    XCTAssertEqual(flow.journey.step, .launch)
    let windows = store.blocks.filter { $0.kind == .protected && !$0.isDeleted }
    XCTAssertFalse(windows.isEmpty)
    let planned = (flow.journey.plan?.ops ?? []).compactMap(\.after)
    XCTAssertFalse(planned.isEmpty)
    for b in planned { XCTAssertFalse(windows.contains { $0.start < b.end && b.start < $0.end }, "\(b.title) during School") }

    var fewer = c; fewer.days = [2]
    flow.setCommitment(fewer)
    XCTAssertTrue(store.blocks.filter { $0.kind == .protected && !$0.isDeleted && $0.start > AppClock.now }.allSatisfy { AppCalendar.current.component(.weekday, from: $0.start) == 2 })
    flow.removeGoal(c.id)
    XCTAssertTrue(flow.journey.commitments?.isEmpty == true)
    XCTAssertTrue(store.data.protectedRules?.allSatisfy(\.isDeleted) == true)
    XCTAssertTrue(store.blocks.filter { $0.kind == .protected && !$0.isDeleted && $0.start > AppClock.now }.isEmpty)
    XCTAssertNil(store.goals.first { $0.id == c.id && !$0.isDeleted })
  }

  func testACommitmentRenamedOnTheGoalsPageKeepsItsNewName() throws {
    let flow = open()
    flow.addCommitment("School")
    let c = try XCTUnwrap(flow.journey.commitments?.first)
    var area = try XCTUnwrap(flow.journey.goals.first { $0.id == c.id })
    area.title = "Sixth form"
    flow.updateDraftGoal(area)
    var fewer = try XCTUnwrap(flow.journey.commitments?.first); fewer.days = [2]
    flow.setCommitment(fewer)
    XCTAssertEqual(flow.journey.commitments?.first?.title, "Sixth form")
    XCTAssertEqual(store.goal(c.id)?.title, "Sixth form")
  }

  func testAWindowRemovedInTheAppStaysRemoved() throws {
    var flow = open()
    flow.addCommitment("School")
    flow.setUpLater()
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-3600)], ofItemAtPath: SetupDraft.url(store).path)
    store.mutate { $0.protectedRules?[0].deletedAt = Date() }
    flow = OnboardingFlow()
    flow.attach(env)
    XCTAssertEqual(flow.journey.commitments?.first?.days, [])
    flow.commitSeason()
    XCTAssertTrue(store.data.protectedRules?.allSatisfy(\.isDeleted) == true)
  }

  func testSigningShowsTheSignatureThenMovesOn() async throws {
    let flow = open()
    flow.advance(); flow.advance()
    flow.journey.drawSignature = false; flow.journey.signature = "Sam"
    let next = { flow.advance() }
    flow.signThenAdvance(animated: true, then: next)
    flow.signThenAdvance(animated: true, then: next)
    XCTAssertEqual(flow.journey.step, .promise)
    XCTAssertNotNil(flow.signingSince)
    try await Task.sleep(for: .seconds(OnboardingFlow.signingTime + 1))
    XCTAssertEqual(flow.journey.step, .launch, "a second press doesn’t skip a page")
  }

  func testStartingATaskOpensASmallCardUnlessChosen() {
    XCTAssertEqual(AppSettings().focus.atTaskStart, .card)
    let old = try? JSONDecoder().decode(FocusPreferences.self, from: JSONEncoder().encode(FocusPreferences()))
    XCTAssertEqual(old?.atTaskStart, .card)
  }
}
