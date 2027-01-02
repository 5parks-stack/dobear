import DoBearCore
import SwiftUI

/// The live Markdown editor (Notes, the note sheet, the journal): styled as you type, a small format bar over a
/// selection, and "/" at the start of a line for blocks. It grows with its text; the page around it scrolls.
struct MarkdownEditor: View {
  @Binding var text: String
  var placeholder = "Write…"
  var minHeight: CGFloat = 180
  var focusMode = false
  /// A faint word count under the text while the pointer is over it.
  var showsCount = true
  @StateObject private var live = LiveTextController()
  @State private var hovering = false
  @State private var width: CGFloat = 0

  private var style: LiveTextStyle { LiveTextStyle(size: focusMode ? 17 : 15, lineSpacing: focusMode ? 7 : 4) }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      LiveTextEditor(text: $text, style: style, minHeight: minHeight, label: "Note text", controller: live)
        .overlay(alignment: .topLeading) {
          if text.isEmpty {
            Text(placeholder).font(.system(size: style.size)).foregroundStyle(Theme.faint).allowsHitTesting(false)
          }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(alignment: .topLeading) { floating }
        .zIndex(1)
      if showsCount {
        Text(Self.count(text)).font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.faint)
          .frame(maxWidth: .infinity, alignment: .trailing)
          .opacity(hovering ? 1 : 0)
          .accessibilityHidden(!hovering)
      }
    }
    .onHover { hovering = $0 }
  }

  @ViewBuilder private var floating: some View {
    if let slash = live.slash {
      SlashMenu(commands: live.commands, highlighted: live.highlighted, run: live.run)
        .offset(x: slash.rect.minX, y: slash.rect.maxY + 6)
    } else if let r = live.selection {
      FormatBar(live: live).fixedSize()
        .offset(x: min(max(0, r.midX - FormatBar.width / 2), max(0, width - FormatBar.width)), y: r.minY - FormatBar.height - 6)
        .transition(.opacity)
    }
  }

  static func words(_ s: String) -> Int { s.split { $0.isWhitespace || $0.isNewline }.count }
  static func count(_ s: String) -> String { words(s) == 1 ? "1 word" : "\(words(s)) words" }
}

struct FormatBar: View {
  static let width: CGFloat = 6 * 28 + 8, height: CGFloat = 36
  let live: LiveTextController
  var body: some View {
    HStack(spacing: 0) {
      IconButton("bold", label: "Bold", size: 28) { live.mark("**") }
      IconButton("italic", label: "Italic", size: 28) { live.mark("*") }
      IconButton("number", label: "Heading", size: 28) { live.line(.heading) }
      IconButton("list.bullet", label: "List", size: 28) { live.line(.bullet) }
      IconButton("checklist", label: "Checklist", size: 28) { live.line(.check) }
      IconButton("link", label: "Link", size: 28) { live.link() }
    }
    .padding(4).frame(width: Self.width, height: Self.height)
    .floating(radius: 10)
  }
}

struct SlashMenu: View {
  let commands: [LiveTextController.Command]
  let highlighted: Int
  let run: (LiveTextController.Command) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(commands.enumerated()), id: \.element) { i, c in
        Button { run(c) } label: {
          HStack(spacing: 10) {
            Image(systemName: c.symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted).frame(width: 16)
            Text(c.rawValue).font(Theme.Font.ui).foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 10).frame(height: 28)
          .background(i == highlighted ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(radius: 6))
      }
    }
    .padding(4).frame(width: 168)
    .floating(radius: 10)
  }
}
