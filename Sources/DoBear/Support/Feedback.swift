import DoBearCore
import DoBearPlanner
import AVFoundation
import AppKit
import Combine
import SwiftUI

/// Completion feedback: a short synthesized chime, a trackpad haptic and a small burst where you clicked.
/// Only for things the user just did (a recent click or key press), so loading, sync, undo and background rules stay
/// silent. Events that land together (a task that also completes its milestone and goal) play once, the biggest one.
/// Settings → General → Sounds / Haptics switch each off; Reduce Motion drops the burst.
@MainActor enum Feedback {
  enum Event: Int, Comparable {
    case move, suggestion, part, habit, task, milestone, review, goal
    static func < (a: Event, b: Event) -> Bool { a.rawValue < b.rawValue }

    var cue: Cue {
      switch self {
      case .move: .move
      case .suggestion: .accept
      default: .complete
      }
    }
    var haptic: NSHapticFeedbackManager.FeedbackPattern { self >= .milestone ? .levelChange : .alignment }
    var burst: Burst.Size? {
      switch self {
      case .part, .habit, .task, .suggestion: .small
      case .milestone: .medium
      case .goal: .large
      case .move, .review: nil   // reviews end with the mascot banner
      }
    }
  }

  static let soundsKey = "feedback.sounds", hapticsKey = "feedback.haptics"
  static var soundsOn: Bool { UserDefaults.standard.object(forKey: soundsKey) as? Bool ?? true }
  static var hapticsOn: Bool { UserDefaults.standard.object(forKey: hapticsKey) as? Bool ?? true }

  /// Bursts for the root overlay: where (window point) and how big.
  static let bursts = PassthroughSubject<Burst, Never>()

  /// A recent click (with its window point) or key press.
  private struct Input { let point: CGPoint? }
  private static var pending: (event: Event, burstAt: CGPoint?, color: Color?)?
  private static var flush: DispatchWorkItem?

  /// Call after a completion the user caused. `color` tints the burst (e.g. the goal's colour).
  static func play(_ event: Event, color: Color? = nil) {
    guard isEnabled, let input = recentInput(event) else { return }
    if let p = pending, p.event >= event { return }
    pending = (event, input.point, color ?? pending?.color)
    flush?.cancel()
    let item = DispatchWorkItem { fire() }
    flush = item
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: item)
  }

  /// Plays the biggest completion in one user change (see `CompletionDiff`). Nothing plays without a recent
  /// click or key press, so background changes stay silent.
  static func react(to before: AppData, _ after: AppData, store: DataStore) {
    guard isEnabled else { return }
    guard let top = CompletionDiff.events(before: before, after: after).first else {
      if soundsOn && moved(before.blocks, after.blocks) { play(.move) }
      return
    }
    let event: Event = switch top.kind {
    case .part: .part
    case .habit: .habit
    case .task: .task
    case .milestone: .milestone
    case .goal: .goal
    }
    let color = top.colorIndex.map { Theme.goal($0).solid } ?? store.goal(top.goalId).map { Theme.goal($0.colorIndex).solid }
    play(event, color: color)
  }

  static func moved(_ before: [Block], _ after: [Block]) -> Bool {
    guard before != after else { return false }
    let starts = Dictionary(before.map { ($0.id, $0.start) }, uniquingKeysWith: { first, _ in first })
    return after.contains { block in
      guard block.completedAt == nil, let start = starts[block.id] else { return false }
      return start != block.start
    }
  }

  /// Called directly by the final setup action, before the window changes.
  static func setupComplete() {
    guard isEnabled else { return }
    flush?.cancel()
    pending = (.goal, nil, nil)
    fire()
  }

  private static func fire() {
    guard let p = pending else { return }
    pending = nil
    if soundsOn { Chime.shared.play(p.event.cue) }
    if hapticsOn && p.event != .move { NSHapticFeedbackManager.defaultPerformer.perform(p.event.haptic, performanceTime: .now) }
    if let size = p.event.burst, let at = p.burstAt, DS.motionEnabled,
       !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      bursts.send(Burst(at: at, size: size, color: p.color ?? Theme.okText))
    }
  }

  /// Off in tests, snapshot renders and other non-app processes.
  private static var isEnabled: Bool {
    Bundle.main.bundleIdentifier != nil && NSClassFromString("XCTestCase") == nil
      && ProcessInfo.processInfo.processName != "DoBearSnapshots"
  }

  /// The click or key press behind this change, if it happened in the last second. A click also gives the burst's
  /// position (window coordinates, top-left origin); a key press plays sound and haptic only.
  private static func recentInput(_ event: Event) -> Input? {
    guard let e = NSApp.currentEvent, ProcessInfo.processInfo.systemUptime - e.timestamp < 1 else { return nil }
    switch e.type {
    case .leftMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp:
      guard let view = e.window?.contentView else { return Input(point: nil) }
      let p = view.convert(e.locationInWindow, from: nil)
      return Input(point: CGPoint(x: p.x, y: view.isFlipped ? p.y : view.bounds.height - p.y))
    case .leftMouseDragged where event == .move:
      return Input(point: nil)
    case .keyDown, .keyUp:
      return Input(point: nil)
    default:
      return nil
    }
  }
}

/// A one-shot ring and spray of dots at a point in the window.
struct Burst: Identifiable {
  enum Size { case small, medium, large
    var radius: CGFloat { switch self { case .small: 26; case .medium: 38; case .large: 60 } }
    var dots: Int { switch self { case .small: 8; case .medium: 10; case .large: 14 } }
    var duration: Double { switch self { case .small: 0.42; case .medium: 0.5; case .large: 0.6 } }
  }
  let id = UUID()
  let at: CGPoint
  let size: Size
  let color: Color
}

struct BurstView: View {
  let burst: Burst
  /// Snapshot harness only: draw one frame at this progress (0…1) instead of animating.
  var frozen: CGFloat? = nil
  @State private var t: CGFloat = 0
  var body: some View {
    let p = frozen ?? t
    let r = burst.size.radius
    ZStack {
      Circle().strokeBorder(burst.color.opacity(0.55 * (1 - p)), lineWidth: 2 - 1.5 * p)
        .frame(width: 6 + (r * 1.6 - 6) * p, height: 6 + (r * 1.6 - 6) * p)
      ForEach(0..<burst.size.dots, id: \.self) { i in
        let angle = Double(i) / Double(burst.size.dots) * 2 * .pi + (i.isMultiple(of: 2) ? 0 : 0.18)
        let reach = r * (i.isMultiple(of: 2) ? 1 : 0.72) * p
        Circle().fill(i.isMultiple(of: 3) ? burst.color.opacity(0.65) : burst.color)
          .frame(width: i.isMultiple(of: 2) ? 4.5 : 3.5, height: i.isMultiple(of: 2) ? 4.5 : 3.5)
          .scaleEffect(1 - 0.6 * p)
          .offset(x: cos(angle) * reach, y: sin(angle) * reach)
          .opacity(Double(1 - p * p))
      }
    }
    .frame(width: r * 2.4, height: r * 2.4)
    .position(burst.at)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
    .onAppear { if frozen == nil { withAnimation(.easeOut(duration: burst.size.duration)) { t = 1 } } }
  }
}

/// Root overlay that draws bursts. Applied once by `CompletionOverlay`.
struct BurstOverlay: ViewModifier {
  @State private var live: [Burst] = []
  func body(content: Content) -> some View {
    content
      .overlay(alignment: .topLeading) {
        ZStack(alignment: .topLeading) {
          ForEach(live) { BurstView(burst: $0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .ignoresSafeArea()
        .allowsHitTesting(false)
      }
      .onReceive(Feedback.bursts) { b in
        live.append(b)
        DispatchQueue.main.asyncAfter(deadline: .now() + b.size.duration + 0.1) { live.removeAll { $0.id == b.id } }
      }
  }
}

/// One mixed buffer per gesture keeps note timing independent of player scheduling.
enum Cue: CaseIterable {
  case complete, move, accept

  var duration: Double {
    switch self {
    case .complete: 0.54
    case .move: 0.11
    case .accept: 0.29
    }
  }

  func sample(_ t: Double) -> Float {
    func note(_ hz: Double, at delay: Double, decay: Double, bend: Double = 0) -> Double {
      let x = t - delay
      guard x > 0 else { return 0 }
      let phase = 2 * Double.pi * (hz * x + bend * (1 - exp(-70 * x)))
      let envelope = min(1, x / 0.003) * exp(-decay * x)
      return envelope * (sin(phase) + 0.14 * sin(2 * phase) * exp(-30 * x))
    }
    let value: Double
    switch self {
    case .complete: // Bright rising fifth
      value = 0.32 * (note(659.25, at: 0, decay: 10) + note(987.77, at: 0.085, decay: 10))
    case .move: // Dry, descending wooden tap
      value = 0.30 * note(340, at: 0, decay: 48, bend: 3.5)
    case .accept: // Warm major third, struck together
      value = 0.22 * (note(392, at: 0, decay: 16) + note(493.88, at: 0, decay: 16))
    }
    return Float(value * max(0, min(1, (duration - t) / 0.012)))
  }
}

@MainActor final class Chime {
  static let shared = Chime()
  private let engine = AVAudioEngine()
  private let player = AVAudioPlayerNode()
  private let reverb = AVAudioUnitReverb()
  private let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
  private var cache: [Cue: AVAudioPCMBuffer] = [:]
  private var ready = false

  private func start() -> Bool {
    if ready { return engine.isRunning || ((try? engine.start()) != nil) }
    engine.attach(player)
    engine.attach(reverb)
    reverb.loadFactoryPreset(.smallRoom)
    reverb.wetDryMix = 8
    engine.connect(player, to: reverb, format: format)
    engine.connect(reverb, to: engine.mainMixerNode, format: format)
    engine.mainMixerNode.outputVolume = 0.32
    engine.prepare()
    ready = (try? engine.start()) != nil
    return ready
  }

  func play(_ cue: Cue) {
    guard start(), let buffer = buffer(cue) else { return }
    player.scheduleBuffer(buffer, at: nil, options: .interrupts)
    if !player.isPlaying { player.play() }
  }

  private func buffer(_ cue: Cue) -> AVAudioPCMBuffer? {
    if let b = cache[cue] { return b }
    let seconds = cue.duration, rate = format.sampleRate
    let frames = AVAudioFrameCount(seconds * rate)
    guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let ch = b.floatChannelData else { return nil }
    b.frameLength = frames
    for f in 0..<Int(frames) {
      let t = Double(f) / rate
      let v = cue.sample(t)
      ch[0][f] = v; ch[1][f] = v
    }
    cache[cue] = b
    return b
  }
}

/// Settings → General rows.
struct FeedbackSettingsRows: View {
  @AppStorage(Feedback.soundsKey) private var sounds = true
  @AppStorage(Feedback.hapticsKey) private var haptics = true
  var body: some View {
    FormRow("Sounds") { DSSwitch(isOn: $sounds) }
    FormRow("Haptics") { DSSwitch(isOn: $haptics) }
  }
}

/// Blocks a just-kept plan added or moved, so the calendar can glow them once.
@MainActor final class JustApplied: ObservableObject {
  static let shared = JustApplied()
  @Published private(set) var ids: Set<UUID> = []
  func mark(_ new: Set<UUID>) {
    guard !new.isEmpty, DS.motionEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
    ids.formUnion(new)
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { self.ids.subtract(new) }
  }
}

/// A soft ring that fades in and out once on a block a kept plan just placed.
struct JustAppliedGlow: ViewModifier {
  let blockID: UUID?
  let color: Color
  let radius: CGFloat
  @ObservedObject private var applied = JustApplied.shared
  @State private var lit = false
  func body(content: Content) -> some View {
    let on = blockID.map { applied.ids.contains($0) } ?? false
    content
      .overlay {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
          .strokeBorder(color, lineWidth: 2)
          .shadow(color: color.opacity(0.5), radius: 6)
          .opacity(lit ? 1 : 0)
          .allowsHitTesting(false)
      }
      .onChange(of: on) { _, now in
        guard now else { return }
        withAnimation(.easeOut(duration: 0.25)) { lit = true }
        withAnimation(.easeIn(duration: 0.6).delay(0.7)) { lit = false }
      }
  }
}

/// A quick scale pop when a check turns on. Respects Reduce Motion and the app's motion switch.
struct CheckPop: ViewModifier {
  let isOn: Bool
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var scale: CGFloat = 1
  func body(content: Content) -> some View {
    content.scaleEffect(scale)
      .onChange(of: isOn) { was, now in
        guard now, !was, !reduced, DS.motionEnabled else { return }
        withAnimation(.spring(response: 0.14, dampingFraction: 0.5)) { scale = 1.25 }
        withAnimation(.spring(response: 0.26, dampingFraction: 0.6).delay(0.1)) { scale = 1 }
      }
  }
}
