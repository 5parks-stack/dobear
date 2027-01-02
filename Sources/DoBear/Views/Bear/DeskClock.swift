import DoBearFocus
import SwiftUI

/// The time left, over the bear's bar. It is there for a few seconds after a click on the bear; a click on it opens the
/// timer. Nothing here exists while it is hidden, so the bear still costs nothing at rest.
struct DeskClock: View {
  @ObservedObject var engine: FocusEngine
  let open: () -> Void, hover: (Bool) -> Void
  static let size = CGSize(width: 104, height: 30)
  static let inset: CGFloat = 8
  var body: some View {
    Button(action: open) {
      HStack(spacing: 7) {
        if engine.isPaused { Image(systemName: "pause.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted) }
        Text(engine.clockText).font(Theme.Font.number(15)).foregroundStyle(engine.isPaused ? Theme.muted : Theme.ink).fixedSize()
        Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.muted)
      }
      .frame(width: Self.size.width, height: Self.size.height)
      .background(Theme.surface, in: Capsule())
      .overlay(Capsule().strokeBorder(Theme.line2))
      .contentShape(Capsule())
    }
    .buttonStyle(RowButtonStyle(radius: 15, hoverFill: .clear, pressScale: 0.96))
    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
    .onHover(perform: hover)
    .help("Open timer")
    .accessibilityLabel("Open timer, " + engine.clockText + " left")
    .padding(Self.inset)
  }
}
