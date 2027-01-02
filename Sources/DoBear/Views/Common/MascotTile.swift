import SwiftUI
import Combine
import DoBearCore
import DoBearPlanner

/// The frame distinguishes local feedback from Coach, including with AI disabled.
struct MascotTile: View {
  enum Pose { case ready, proud, resting }
  var pose: Pose = .ready
  var size: CGFloat = 36

  var body: some View {
    BearMark(mood: pose == .ready ? .alert : .warm, size: size, tile: true,
             eyes: pose == .resting ? .closed : .open)
      .overlay {
        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
          .strokeBorder(.white.opacity(0.15), lineWidth: 1)
      }
      .accessibilityHidden(true)
  }
}

/// Sent only from committed actions. A newly mounted window never replays a previous event.
@MainActor enum CompletionMoment {
  struct Event: Identifiable {
    let id = UUID()
    let title: String
    let big: Bool
  }
  static let events = PassthroughSubject<Event, Never>()
  private static var seen = Set<String>()

  static func show(_ title: String, key: String, big: Bool = false, playFeedback: Bool = true) {
    guard seen.insert(key).inserted else { return }
    events.send(Event(title: title, big: big))
    if playFeedback { Feedback.play(big ? .goal : .review) }   // lint:ok review and setup celebrations
  }
}

struct CompletionBanner: View {
  let title: String
  var big = false
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var landed = false

  var body: some View {
    HStack(spacing: 12) {
      MascotTile(pose: .proud, size: big ? 40 : 30)
        .rotationEffect(.degrees(landed || reduced || !DS.motionEnabled || !big ? 0 : -9))
        .overlay(alignment: .bottomTrailing) {
          Image(systemName: "checkmark.circle.fill")
            .symbolRenderingMode(.palette).foregroundStyle(Theme.okText, Theme.surface)
            .font(.system(size: 16, weight: .semibold))
            .scaleEffect(landed || reduced || !DS.motionEnabled ? 1 : 0.4)
            .offset(x: 4, y: 3).accessibilityHidden(true)
        }
      Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))
    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line))
    .shadow(color: .black.opacity(0.09), radius: 8, y: 3)
    .onAppear {
      guard !reduced, DS.motionEnabled else { return }
      withAnimation(.easeInOut(duration: big ? 0.58 : 0.16)) { landed = true }
    }
  }
}

struct CompletionOverlay: ViewModifier {
  @State private var event: CompletionMoment.Event?
  @EnvironmentObject private var store: DataStore
  @EnvironmentObject private var env: AppEnvironment
  func body(content: Content) -> some View {
    content.modifier(BurstOverlay()).overlay(alignment: .top) {
      if let event {
        CompletionBanner(title: event.title, big: event.big)
          .id(event.id).padding(.top, 56).allowsHitTesting(false)
          .task(id: event.id) {
            try? await Task.sleep(for: .seconds(2))
            if self.event?.id == event.id { self.event = nil }
          }
      }
    }
    .onReceive(CompletionMoment.events) { event = $0 }
    .onChange(of: store.data.sessions.count { $0.end != nil }) { before, after in
      // Celebrate only when the session that just ended is the one that earned the tenth day.
      guard after > before, let last = store.data.sessions.filter({ $0.end != nil }).max(by: { $0.end! < $1.end! }) else { return }
      let cal = env.calendar
      func earned(_ data: AppData) -> Bool {
        Achievements.earned(data, through: AppClock.now, calendar: cal).contains { $0.id == .focus }
      }
      var prior = store.data
      prior.sessions.removeAll { $0.id == last.id }
      guard earned(store.data), !earned(prior) else { return }
      CompletionMoment.show(Achievements.Kind.focus.rawValue, key: "mark-focus")
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
      let cal = env.calendar
      let now = AppClock.now
      guard cal.component(.day, from: now) == 1,
            let yesterday = cal.date(byAdding: .day, value: -1, to: now),
            Achievements.earned(store.data, through: now, calendar: cal).contains(where: {
              $0.id == .range && cal.isDate($0.date, inSameDayAs: yesterday)
            }) else { return }
      CompletionMoment.show(Achievements.Kind.range.rawValue, key: "mark-range")
    }
  }
}

struct FocusArrival: ViewModifier {
  let sessionID: UUID
  @Environment(\.accessibilityReduceMotion) private var reduced
  @State private var settled = false
  @MainActor private static var presented = Set<UUID>()
  func body(content: Content) -> some View {
    content.scaleEffect(settled || reduced || !DS.motionEnabled ? 1 : 0.96)
      .onAppear {
        let first = Self.presented.insert(sessionID).inserted
        withAnimation(first && !reduced && DS.motionEnabled ? .easeOut(duration: 0.16) : nil) { settled = true }
      }
  }
}
