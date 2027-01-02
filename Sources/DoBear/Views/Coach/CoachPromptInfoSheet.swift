import AppKit
import DoBearAI
import DoBearCore
import SwiftUI

/// Coach ⓘ: the exact system prompt prepended to every provider call. Read-only.
struct CoachPromptInfoSheet: View {
  var close: () -> Void
  @EnvironmentObject var store: DataStore
  @State private var copied = false

  var body: some View {
    let text = CoachSystemPrompt.text(settings: store.settings.ai)
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 10) {
        CoachMark(size: 18)
        Text("What Coach is told").font(Theme.Font.title)
        Text("v\(CoachSystemPrompt.version)").font(Theme.Font.caption).foregroundStyle(Theme.muted)
        Spacer()
        Button(copied ? "Copied" : "Copy") {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
          copied = true
        }.buttonStyle(.ds(.secondary, size: .small))
        IconButton("xmark", label: "Close", size: 24) { close() }
      }
      ScrollView {
        Text(verbatim: text).font(.system(size: 12, design: .monospaced)).foregroundStyle(Theme.ink2)
          .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(14)
      }
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }
    .padding(22)
    .frame(minWidth: 560, idealWidth: 600, minHeight: 480, idealHeight: 560)
    .background(Theme.raised)
    .onExitCommand(perform: close)
  }
}
