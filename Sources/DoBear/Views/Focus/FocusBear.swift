import AppKit
import SwiftUI

/// The DoBear mascot on the focus cards. While a session runs the head tilts slowly from side to side; it rests when
/// the timer is paused and with Reduce Motion, and smiles when the session is done.
struct FocusBear: View {
  enum Pose { case ready, running, paused, done }
  var pose: Pose
  var size: CGFloat
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  /// Degrees each way, and seconds from one side to the other.
  static let tilt = 3.0
  static let sway = 1.75

  var body: some View {
    Group {
      if (pose == .running || pose == .paused) && DS.motionEnabled && !reduceMotion {
        ZStack {
          RoundedRectangle(cornerRadius: size * 0.227, style: .continuous).fill(BearMark.tileColor)
          TiltingHead(size: size, running: pose == .running)
        }
      } else {
        BearMark(mood: pose == .running || pose == .paused ? .focused : .alert, size: size, tile: true, happy: pose == .done)
      }
    }
    .frame(width: size, height: size)
    .accessibilityHidden(true)
  }
}

/// The head as one Core Animation layer. The system moves it, so nothing in the app redraws while it sways.
private struct TiltingHead: NSViewRepresentable {
  let size: CGFloat
  let running: Bool
  @Environment(\.colorScheme) private var scheme
  @Environment(\.displayScale) private var scale

  final class HeadView: NSView {
    let head = CALayer()
    var drawn: String?
    override init(frame: NSRect) {
      super.init(frame: frame)
      wantsLayer = true
      // The chin (0.567 + 0.31 down the tile) stays still.
      head.anchorPoint = CGPoint(x: 0.5, y: 1 - 0.877)
      layer?.addSublayer(head)
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      // A layer drops its animations when it leaves a window.
      if window != nil, swaying { swaying = false; sway(true) }
    }
    private var swaying = false
    func sway(_ on: Bool) {
      guard on != swaying else { return }
      swaying = on
      let key = "transform.rotation.z"
      let limit = FocusBear.tilt * .pi / 180
      if on {
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = -limit
        a.toValue = limit
        a.duration = FocusBear.sway
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.timeOffset = FocusBear.sway / 2  // starts upright
        head.add(a, forKey: "sway")
      } else {
        let from = head.presentation()?.value(forKeyPath: key) ?? 0.0
        head.removeAnimation(forKey: "sway")
        let a = CABasicAnimation(keyPath: key)
        a.fromValue = from
        a.toValue = 0.0
        a.duration = 0.3
        a.timingFunction = CAMediaTimingFunction(name: .easeOut)
        head.add(a, forKey: "rest")
      }
    }
  }

  func makeNSView(context: Context) -> HeadView { HeadView(frame: NSRect(x: 0, y: 0, width: size, height: size)) }

  func updateNSView(_ view: HeadView, context: Context) {
    let key = "\(size) \(scheme) \(scale)"
    if view.drawn != key {
      view.drawn = key
      let renderer = ImageRenderer(content: Canvas { c, sz in
        BearMark.draw(in: &c, size: sz, mood: .focused, headphones: false, tile: true, onAccent: false, paintTile: false)
      }.frame(width: size, height: size).environment(\.colorScheme, scheme))
      renderer.scale = max(2, scale)
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      view.head.bounds = CGRect(x: 0, y: 0, width: size, height: size)
      view.head.position = CGPoint(x: size / 2, y: size * (1 - 0.877))
      view.head.contentsScale = renderer.scale
      view.head.contents = renderer.cgImage
      CATransaction.commit()
    }
    view.sway(running)
  }
}
