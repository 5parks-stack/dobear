import SwiftUI

// Quick, quiet transitions (150-220 ms, opacity plus small offsets, no overshoot). Every helper here honours
// Reduce Motion (offsets drop out, leaving a short opacity crossfade) and the snapshot harness's `DS.motionEnabled`.

extension Theme.Motion {
  /// Page and pane changes: 180 ms ease-out.
  static let fade = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)
  /// Reduce Motion fallback: a plain, very short crossfade.
  static let fadeReduced = Animation.easeOut(duration: 0.12)
}

extension View {
  func progressMotion<Value: Equatable>(_ value: Value, duration: Double = 0.16) -> some View {
    modifier(ProgressMotion(value: value, duration: duration))
  }
}

private struct ProgressMotion<Value: Equatable>: ViewModifier {
  let value: Value
  let duration: Double
  @Environment(\.accessibilityReduceMotion) private var reduced
  func body(content: Content) -> some View {
    content.animation(reduced || !DS.motionEnabled ? nil : .easeOut(duration: duration), value: value)
  }
}

/// `.animation(_:value:)` that picks the short crossfade curve under Reduce Motion and none in snapshots.
private struct MotionAnimation<V: Equatable>: ViewModifier {
  let animation: Animation
  let value: V
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func body(content: Content) -> some View {
    content.animation(DS.animation(reduceMotion ? Theme.Motion.fadeReduced : animation), value: value)
  }
}

/// Opacity plus a small offset. The offset is dropped under Reduce Motion.
private struct RiseModifier: ViewModifier {
  var x: CGFloat
  var y: CGFloat
  var active: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  func body(content: Content) -> some View {
    content
      .opacity(active ? 0 : 1)
      .offset(x: active && !reduceMotion ? x : 0, y: active && !reduceMotion ? y : 0)
  }
}

extension AnyTransition {
  /// Fade with a small offset (default: 5 pt rise).
  static func rise(x: CGFloat = 0, y: CGFloat = 5) -> AnyTransition {
    .modifier(active: RiseModifier(x: x, y: y, active: true), identity: RiseModifier(x: x, y: y, active: false))
  }
  /// The incoming view fades and rises in; the outgoing one leaves at once, so only one heavy view animates.
  static func pageIn(x: CGFloat = 0, y: CGFloat = 5) -> AnyTransition {
    .asymmetric(insertion: .rise(x: x, y: y), removal: .identity)
  }
  /// Short opacity plus height collapse for list rows.
  static var row: AnyTransition {
    .opacity.combined(with: .modifier(active: RowCollapse(active: true), identity: RowCollapse(active: false)))
  }
}

/// Collapses a row's height towards the top while it fades.
private struct RowCollapse: ViewModifier {
  var active: Bool
  func body(content: Content) -> some View {
    content.frame(maxHeight: active ? 0 : nil, alignment: .top).clipped()
  }
}

/// A brief fade-and-slide when a paged value changes (calendar arrows). It never re-creates the content:
/// it only animates opacity and offset on top of it.
private struct PagingFade: ViewModifier {
  let key: Double
  var skipNegative = false
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var dx: CGFloat = 0
  @State private var opacity: Double = 1
  func body(content: Content) -> some View {
    content
      .offset(x: dx)
      .opacity(opacity)
      .onChange(of: key) { old, new in
        guard DS.motionEnabled, old != new, !(skipNegative && (old < 0 || new < 0)) else { return }
        var t = Transaction(animation: nil)
        t.disablesAnimations = true
        withTransaction(t) {
          dx = reduceMotion ? 0 : (new > old ? 14 : -14)
          opacity = 0.35
        }
        DispatchQueue.main.async {
          withAnimation(reduceMotion ? Theme.Motion.fadeReduced : Theme.Motion.fade) { dx = 0; opacity = 1 }
        }
      }
  }
}

extension View {
  /// Animates with the shared short curve, keyed on a cheap `value`.
  func motion<V: Equatable>(_ animation: Animation = Theme.Motion.fade, value: V) -> some View {
    modifier(MotionAnimation(animation: animation, value: value))
  }
  /// Same dip-and-slide when the calendar mode changes (ordinal order gives the direction).
  func modeFade(_ period: CalendarPeriod) -> some View {
    let grid: [CalendarPeriod] = [.day, .three, .week]
    return modifier(PagingFade(key: Double(grid.firstIndex(of: period) ?? -1), skipNegative: true))
  }
  /// Fade-and-slide in the paging direction when `key` changes.
  func pagingFade(key: Double) -> some View { modifier(PagingFade(key: key)) }
}
