import DoBearCore
import SwiftUI
import XCTest
@testable import DoBear
@testable import DoBearAI

@MainActor final class CoachWebSwitchTests: XCTestCase {
  private func world() -> AppEnvironment {
    let env = AppEnvironment(store: DataStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json"), buildTag: nil))
    env.store.mutate { $0.settings.ai.enabled = true; $0.settings.ai.provider = .codex }
    return env
  }

  /// The button lasts for one message, words can switch it on, and switching it off in the panel wins over the words.
  func testButtonWordsAndOff() {
    let env = world(), runner = CoachRunner()
    XCTAssertFalse(runner.chosenChatScope(for: "When is the exam?", env: env).web)
    var scope = runner.chosenChatScope(for: "When is the exam?", env: env)
    scope.web = true
    runner.choose(scope, for: "When is the exam?")
    XCTAssertTrue(runner.chosenChatScope(for: "When is the exam?", env: env).web)
    runner.prepare(.coachChat, env: env, words: "When is the exam?") { _ in }
    XCTAssertEqual(runner.preview?.request.web, true)
    runner.chatScope = runner.pendingInput?.scope
    XCTAssertFalse(runner.chosenChatScope(for: "And the next one?", env: env).web, "off again for the next message")

    scope.web = false
    runner.choose(scope, for: "")
    XCTAssertTrue(runner.chosenChatScope(for: "Check online when it is", env: env).web, "another choice in the panel doesn't cancel the words")
    runner.choose(scope, for: "Check online when it is")
    XCTAssertFalse(runner.chosenChatScope(for: "Check online when it is", env: env).web)
    env.store.mutate { $0.settings.ai.provider = .lmStudio }
    runner.nextChatScope = nil; runner.webDeclined = false
    XCTAssertFalse(runner.chosenChatScope(for: "Check online when it is", env: env).web)
  }

  /// Every button in the panel fits without scrolling (it only scrolls past 560 points).
  func testPanelFits() throws {
    let env = world()
    let season = Season(title: "S", start: AppClock.now.addingTimeInterval(-86400), end: AppClock.now.addingTimeInterval(80 * 86400))
    env.store.mutate { d in
      d.seasons = [season]
      d.goals = ["Finish my degree", "Play at the concert", "Run a half marathon in spring", "Launch the shop", "Learn Spanish", "Home and health"].map { Goal(seasonId: season.id, title: $0) }
    }
    let view = CoachScopePicker(scope: CoachScope(shares: [.goals, .tasks, .schedule], web: true), historyCount: 9) { _ in }
      .frame(maxWidth: .infinity, alignment: .leading).padding(14).frame(width: 390).background(.white)
      .environmentObject(env).environmentObject(env.store).environment(\.colorScheme, .light)
    let host = NSHostingView(rootView: view)
    XCTAssertLessThan(host.fittingSize.height, 560)
    if let out = ProcessInfo.processInfo.environment["DOBEAR_PANEL_OUT"] {
      host.appearance = NSAppearance(named: .aqua)
      host.frame = NSRect(origin: .zero, size: host.fittingSize)
      host.layoutSubtreeIfNeeded()
      let r = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: r)
      try r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
    }
  }
}
