import Charts
import DoBearCore
import SwiftUI

/// Settings › General: Theme, then Accent, then a live preview, each the full width of the page.
struct ColourSettings: View {
  @EnvironmentObject var store: DataStore
  @Environment(\.colorScheme) private var scheme
  /// The system colour window is open for the accent.
  @State private var picking = false
  @State private var pickingWindow: Int?

  private func update(theme: AppTheme? = nil, accent: AppAccent? = nil) {
    store.updateSettings { $0.look = AppLook(theme: theme ?? $0.look.theme, accent: accent ?? $0.look.accent) }
  }

  var body: some View {
    let look = store.settings.look
    VStack(spacing: 0) {
      FormRow("Theme") {
        HStack(spacing: 10) {
          ForEach(AppTheme.allCases, id: \.self) { theme in
            Button { update(theme: theme) } label: { ThemeSwatch(theme: theme, selected: look.theme == theme) }
              .buttonStyle(.plain).pointerStyle(.link)
              .accessibilityLabel(theme.label).accessibilityAddTraits(look.theme == theme ? .isSelected : [])
          }
        }
        .padding(.vertical, 4)
      }
      FormRow("Accent", divider: false) {
        HStack(spacing: 6) {
          ForEach(AppAccent.swatches, id: \.self) { accent in
            let on = look.accent == accent
            Button { update(accent: accent) } label: {
              dot(Color(nsColor: NSColor(AppLook(theme: look.theme, accent: accent).shade(.primaryFill, dark: scheme == .dark))), on: on)
            }
            .buttonStyle(.plain).pointerStyle(.link).help(accent.label)
            .accessibilityLabel(accent.label).accessibilityAddTraits(on ? .isSelected : [])
          }
          Rectangle().fill(Theme.line).frame(width: 1, height: 18).padding(.horizontal, 4)
          customDot(look)
        }
      }
      LookPreview().padding(.top, 4).padding(.bottom, 14)
      Hairline()
    }
    .onReceive(NotificationCenter.default.publisher(for: NSColorPanel.colorDidChangeNotification)) { _ in
      guard picking else { return }
      let hex = Color(nsColor: NSColorPanel.shared.color).hexValue
      if hex != store.settings.look.accent.hex { update(accent: .custom(hex)) }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
      if note.object as? NSColorPanel != nil { picking = false }
    }
    // The colour window is shared with the goal editor, so let go of it once another window is in use.
    .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeMainNotification)) { note in
      if (note.object as? NSWindow)?.windowNumber != pickingWindow { picking = false }
    }
    .onDisappear { picking = false }
  }

  private func dot(_ fill: some ShapeStyle, on: Bool) -> some View {
    Circle().fill(fill).frame(width: 20, height: 20).padding(4)
      .overlay(Circle().strokeBorder(on ? Theme.ink : .clear, lineWidth: 1.5))
      .contentShape(Circle())
  }

  /// Any colour, from the system colour window: a colour wheel until one is chosen, then that colour.
  private func customDot(_ look: AppLook) -> some View {
    let on = isCustom(look.accent)
    return Button {
      let panel = NSColorPanel.shared
      // Closing first releases any other colour well still using it.
      if panel.isVisible { panel.close() }
      pickingWindow = NSApp.mainWindow?.windowNumber
      panel.showsAlpha = false
      panel.color = NSColor(Color(hex: look.accent.hex))
      picking = true
      panel.makeKeyAndOrderFront(nil)
    } label: {
      HStack(spacing: 6) {
        if on {
          dot(Color(nsColor: NSColor(look.shade(.primaryFill, dark: scheme == .dark))), on: true)
        } else {
          dot(AngularGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple, .red], center: .center), on: false)
        }
        Text("Custom").font(on ? Theme.Font.uiStrong : Theme.Font.uiMedium).foregroundStyle(on ? Theme.ink : Theme.muted)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).pointerStyle(.link)
    .accessibilityLabel("Custom colour").accessibilityAddTraits(on ? .isSelected : [])
  }

  private func isCustom(_ accent: AppAccent) -> Bool { if case .custom = accent { true } else { false } }
}

/// A theme in miniature: light on the left, dark on the right, each with its sidebar, page and a card. The tints are
/// drawn stronger than in the app, so the themes can be told apart at this size.
private struct ThemeSwatch: View {
  let theme: AppTheme
  let selected: Bool
  private func color(_ token: LookToken, _ dark: Bool) -> Color {
    let hex = AppLook(theme: theme, accent: .standard).shade(token, dark: dark).hex
    return Color(hex: ColourMath.vivid(hex, strength: dark ? 1.7 : 2.6, lift: dark ? 0.1 : 0))
  }
  private func half(_ dark: Bool) -> some View {
    HStack(spacing: 0) {
      color(.surface3, dark).frame(width: 9)
      ZStack {
        color(.canvas, dark)
        RoundedRectangle(cornerRadius: 2).fill(color(.surface, dark)).padding(4)
      }
    }
  }
  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    VStack(spacing: 4) {
      HStack(spacing: 0) {
        half(false)
        half(true)
      }
      .frame(width: 56, height: 34)
      .clipShape(shape)
      .overlay(shape.strokeBorder(Theme.line2, lineWidth: 1))
      .padding(3)
      .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(selected ? Theme.ink : .clear, lineWidth: 1.5))
      Text(theme.label).font(Theme.Font.caption).foregroundStyle(selected ? Theme.ink : Theme.muted).fixedSize()
    }
    .frame(width: 64)
    .contentShape(Rectangle())
  }
}

/// A calendar block under the today line, a button and a small bar chart, all drawn with the live tokens.
private struct LookPreview: View {
  private static let bars: [Double] = [2, 3.5, 2.6, 4.4, 3.2]
  var body: some View {
    let goal = Theme.goal(0)
    HStack(spacing: 18) {
      VStack(alignment: .leading, spacing: 8) {
        HStack(spacing: 6) {
          RoundedRectangle(cornerRadius: 1.5).fill(goal.solid).frame(width: 3)
          Text("Write chapter 2").font(Theme.Font.uiMedium).foregroundStyle(goal.text).lineLimit(1)
          Spacer(minLength: 0)
        }
        .padding(5).frame(height: 30)
        .background(goal.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        ZStack(alignment: .leading) {
          Rectangle().fill(Theme.today).frame(height: 1)
          Circle().fill(Theme.today).frame(width: 6, height: 6)
        }
      }
      Text("Start").font(Theme.Font.uiMedium).foregroundStyle(Theme.onInk)
        .padding(.horizontal, 14).frame(height: 30)
        .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
      Chart(Array(Self.bars.enumerated()), id: \.offset) { bar in
        BarMark(x: .value("Day", bar.offset), y: .value("Hours", bar.element), width: .fixed(8))
          .foregroundStyle(Theme.progress).cornerRadius(2)
      }
      .chartXAxis(.hidden).chartYAxis(.hidden)
      .chartXScale(range: .plotDimension(padding: 6))
      .frame(width: 96, height: 40)
    }
    .padding(.horizontal, 14).padding(.vertical, 12)
    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Preview")
  }
}
