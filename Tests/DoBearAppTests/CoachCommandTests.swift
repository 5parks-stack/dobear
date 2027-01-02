import XCTest
import DoBearAI
import DoBearCore
@testable import DoBear

@MainActor final class CoachCommandTests: XCTestCase {
  func testASlashListsEveryCommandAndNarrowsAsYouType() {
    XCTAssertEqual(CoachCommand.read("/"), .choosing(CoachCommand.allCases))
    XCTAssertEqual(CoachCommand.read("/plan-w"), .choosing([.planWeek, .restOfWeek]), "the closest one first")
    XCTAssertEqual(CoachCommand.read("/missed"), .choosing([.missed, .moveMissed]))
    XCTAssertEqual(CoachCommand.read("/zzz"), .choosing([]))
  }

  func testWordsAfterACommandGoWithIt() {
    XCTAssertEqual(CoachCommand.read("/plan-week keep Friday free"), .command(.planWeek, "keep Friday free"))
    XCTAssertEqual(CoachCommand.read("/Plan-Today "), .command(.planToday, ""))
  }

  /// "/plan-today gym first" must reach Coach: DoBear's own day plan would drop the last words.
  func testExtraWordsAreNotSwallowedByThePlainPlan() {
    XCTAssertTrue(ChatIntent.isDayPlanRequest("Plan today"))
    XCTAssertFalse(ChatIntent.isDayPlanRequest("Plan today: gym first"))
  }

  func testOrdinaryMessagesAreLeftAlone() {
    for text in ["", "Plan today", "3/4 of it", "/tmp files are messy"] {
      XCTAssertEqual(CoachCommand.read(text), .message, text)
    }
  }

  /// Everything the old Plan menu could do still has a name.
  func testEveryCapabilityHasOneCommand() {
    XCTAssertEqual(Set(CoachCommand.allCases.compactMap(\.capability)), Set(CoachCapability.allCases))
    XCTAssertEqual(Set(CoachCommand.allCases.map(\.name)).count, CoachCommand.allCases.count)
  }

  func testBreakingDownAGoalOffersOpenGoalsButNeverPrivateOnes() throws {
    let store = DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("store.json"), buildTag: nil)
    var hidden = Goal(title: "Hidden"), done = Goal(title: "Done")
    hidden.isPrivate = true
    done.archived = true
    let exam = Goal(title: "Pass the exam")
    store.mutate(undoable: false) { d in d.goals = [exam, hidden, done]; d.settings.ai.enabled = true }
    XCTAssertEqual(CoachCommandRow.rows(for: "/break-down-goal ", store: store)?.map(\.target), [exam.id])
    XCTAssertEqual(CoachCommandRow.rows(for: "/break-down-goal zz", store: store), [])
    XCTAssertNil(CoachCommandRow.rows(for: "/plan-week keep Friday free", store: store), "the list closes once a command is written out")
  }
}
