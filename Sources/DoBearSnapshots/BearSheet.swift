import AppKit
import DoBearAI
import SwiftUI

/// `--bear-sheet <png>`: the bear at the sizes the app uses, in both appearances, rendered at 2x.
@MainActor
enum BearSheet {
  static let sizes: [CGFloat] = [11, 12, 13, 15, 16, 18, 24, 28, 44, 64]

  static func panel(_ scheme: ColorScheme) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      ForEach(CoachMood.allCases, id: \.self) { mood in
        row(mood.rawValue) { s in BearMark(mood: mood, size: s) }
      }
      row("thinking") { s in BearMark(mood: .alert, size: s, headphones: true) }
      row("on accent") { s in
        BearMark(mood: .warm, size: s, onAccent: true).padding(3)
          .background(Theme.accent, in: RoundedRectangle(cornerRadius: 5))
      }
      row("tile alert") { s in BearMark(mood: .alert, size: s, tile: true) }
    }
    .padding(20).background(Theme.canvas).environment(\.colorScheme, scheme)
  }

  static func row<V: View>(_ name: String, @ViewBuilder _ mark: @escaping (CGFloat) -> V) -> some View {
    HStack(alignment: .center, spacing: 14) {
      Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted).frame(width: 70, alignment: .leading)
      ForEach(sizes, id: \.self) { s in mark(s) }
    }
  }

  static func write(to url: URL) {
    let view = HStack(spacing: 0) { panel(.light); panel(.dark) }
    let r = ImageRenderer(content: view)
    r.scale = 2
    guard let cg = r.cgImage, let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return }
    try? data.write(to: url)
  }
}
