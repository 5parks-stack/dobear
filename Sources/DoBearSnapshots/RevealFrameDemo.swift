import DoBearCore
import SwiftUI

/// `--reveal`: the real shell with the launch reveal drawn on top at a fixed time.
struct RevealFrameDemo: View {
  let t: Double
  var timeline = LaunchRevealTimeline.short
  var reduced = false
  @ObservedObject var state = LaunchRevealState.shared
  var body: some View {
    RootView().overlay {
      if t < (reduced ? LaunchRevealTimeline.reducedDuration : timeline.overlayEnd) {
        GeometryReader { geo in
          let o = geo.frame(in: .global).origin
          LaunchRevealFrame(t: t, timeline: timeline, reduced: reduced, logo: state.logoFrame.map { $0.offsetBy(dx: -o.x, dy: -o.y) })
        }
      }
    }
  }
}
