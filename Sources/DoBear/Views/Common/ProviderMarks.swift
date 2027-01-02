import DoBearCore
import SwiftUI

struct ProviderMark: View {
  let provider: AIProviderKind
  var size: CGFloat = 24
  var body: some View {
    Canvas { ctx, size in
      ctx.scaleBy(x: size.width / 24, y: size.height / 24)
      switch provider {
      case .claudeCode:
        for i in 0..<12 {
          let angle = Double(i) * Double.pi / 6
          let radius: Double = i.isMultiple(of: 2) ? 9 : 7
          var p = Path()
          p.move(to: .init(x: 12, y: 12))
          p.addLine(to: .init(x: 12 + radius * cos(angle), y: 12 + radius * sin(angle)))
          ctx.stroke(
            p, with: .color(Color(hex: 0xD97757)), style: .init(lineWidth: 2.3, lineCap: .round))
        }
      case .codex:
        ctx.translateBy(x: 12, y: 12)
        for _ in 0..<6 {
          ctx.stroke(
            Path(roundedRect: .init(x: -2.8, y: -8.8, width: 5.6, height: 11), cornerRadius: 2.8),
            with: .color(Theme.ink), lineWidth: 1.5)
          ctx.rotate(by: .degrees(60))
        }
      case .lmStudio:
        ctx.fill(
          Path(roundedRect: .init(x: 2, y: 2, width: 20, height: 20), cornerRadius: 6),
          with: .linearGradient(
            Gradient(colors: [Color(hex: 0x6D6AF8), Color(hex: 0xB05CF5)]), startPoint: .zero,
            endPoint: .init(x: 24, y: 24)))
        for (x, y, w) in [(7, 8, 8), (9, 12, 8), (7, 16, 6)] {
          var p = Path()
          p.move(to: .init(x: x, y: y))
          p.addLine(to: .init(x: x + w, y: y))
          ctx.stroke(p, with: .color(.white), style: .init(lineWidth: 2.2, lineCap: .round))
        }
      }
    }.frame(width: size, height: size).accessibilityHidden(true)
  }
}
