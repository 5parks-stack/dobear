import DoBearAI
import DoBearCore
import SwiftUI

/// Replan: the bear gives the calendar a shove. The plan is already worked out, and nothing waits for the bear.
@MainActor final class ReplanBear: ObservableObject {
  static let shared = ReplanBear()
  @Published private(set) var run = 0
  private(set) var shrug = false
  private var at = Date.distantPast
  /// Just pressed: moved blocks slide from where they were, when the shove lands.
  var shoving: Bool { !shrug && Date().timeIntervalSince(at) < 0.5 && Self.moves }
  static var moves: Bool { DS.motionEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
  func play(nothing: Bool) {
    shrug = nothing
    at = Date()
    guard Self.moves else { return }
    run += 1
  }
  fileprivate var fresh: Bool { Date().timeIntervalSince(at) < 1 }
}

/// At the bottom right of the calendar.
struct ReplanBearOverlay: View {
  @ObservedObject private var bear = ReplanBear.shared
  @State private var shown: Int?
  var body: some View {
    SceneView(run: shown, length: ReplanScene.length(bear.shrug)) { [shrug = bear.shrug] c, s, t in
      ReplanScene.draw(c, s, t, r: 36, shrug: shrug)
    }
    .frame(width: 224, height: 140).padding(.trailing, 28)
    .allowsHitTesting(false).accessibilityHidden(true)
    // Pressed on another screen earlier: don't replay it here.
    .onChange(of: bear.run) { _, n in shown = bear.fresh ? n : nil }
  }
}

/// The Coach's waiting row in the chat: the bear sorts cards, holds one up when the answer lands, then goes.
struct CoachShuffle: View {
  @ObservedObject var chat: CoachConversation
  @ObservedObject private var runner: CoachRunner
  @ObservedObject var coach: CoachService
  @Environment(\.accessibilityReduceMotion) private var still
  @Environment(\.colorScheme) private var scheme
  @State private var clock = SceneClock()
  @State private var run = 0
  @State private var asked = 0
  @State private var answered: Double?
  @State private var leaving = false
  init(chat: CoachConversation, coach: CoachService) {
    self.chat = chat
    self.coach = coach
    runner = chat.runner
  }
  var body: some View {
    Group {
      if !ReplanBear.moves || still {
        if runner.busy { CoachThinking(coach: coach) }
      } else if runner.busy || leaving {
        HStack(spacing: 4) {
          SceneView(run: run, fps: 30, length: answered.map { $0 + ThinkScene.finale } ?? .infinity, paint: { [answered, scheme] c, s, t in
            ThinkScene.draw(c, s, t, r: 19, answered: answered, dark: scheme == .dark)
          }, clock: clock)
          .frame(width: 84, height: 74).accessibilityHidden(true)
          if runner.busy { CoachPhrase(coach: coach) }
        }
        .padding(.leading, -14)
      }
    }
    .onAppear { if runner.busy { begin() } }
    .onChange(of: runner.busy) { _, busy in if busy { begin() } else { end() } }
  }
  private func begin() { asked = chat.items.count; answered = nil; leaving = false; run += 1 }
  /// Only an answer gets the card. Stopped or failed: the bear just goes.
  private func end() {
    guard chat.items.count > asked else { return }
    answered = clock.now
    leaving = true
    let this = run
    DispatchQueue.main.asyncAfter(deadline: .now() + ThinkScene.finale) {
      if run == this { withAnimation(DS.animation(Theme.Motion.list)) { leaving = false } }
    }
  }
}

private struct CoachPhrase: View {
  @ObservedObject var coach: CoachService
  var body: some View {
    Text(CoachThinking.phrase(coach.thinking)).foregroundStyle(Theme.accent).accessibilityAddTraits(.updatesFrequently)
  }
}
