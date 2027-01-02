import AppKit
import DoBearAI
import SwiftUI

// Local onboarding components. Swap for Views/Common/DesignSystem*.swift equivalents once they land.

enum OB {
  static let spring = Theme.Motion.spring
  static let quick = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.18)
  static let surface = Animation.timingCurve(0.23, 1, 0.32, 1, duration: 0.24)
  static let paper = Color(hex: 0xFFFCF6)
  static let paperLine = Color(hex: 0xEDE3CF)
  static let paperInk = Color(hex: 0x2B2620)
  static let paperMuted = Color(hex: 0x9A8566)
  static let radius: CGFloat = 12
}

/// True while rendering snapshots: reveals and loops rest in their final state.
private struct StaticRenderKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
  var onboardingStatic: Bool {
    get { self[StaticRenderKey.self] }
    set { self[StaticRenderKey.self] = newValue }
  }
}

// MARK: - Buttons

/// Solid ink capsule: the one primary action per screen.
struct OBPrimaryStyle: ButtonStyle {
  var tint = Theme.primaryFill
  func makeBody(configuration: Configuration) -> some View { StyleBody(configuration: configuration, tint: tint) }
  private struct StyleBody: View {
    let configuration: Configuration
    let tint: Color
    @Environment(\.isEnabled) var enabled
    @State var hover = false
    var body: some View {
      configuration.label
        .font(.system(size: 14, weight: .semibold)).foregroundStyle(tint == Theme.ink || tint == Theme.primaryFill ? Theme.surface : .white)
        .padding(.horizontal, 20).frame(height: 40)
        .background(
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(enabled ? (hover ? 0.86 : 1) : 0.28))
        )
        .scaleEffect(configuration.isPressed ? 0.98 : 1)
        .animation(OB.quick, value: hover).animation(OB.quick, value: configuration.isPressed)
        .onHover { hover = $0 }.pointerStyle(.link).contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
  }
}

/// Quiet text button with a soft hover tint.
struct OBQuietStyle: ButtonStyle {
  var color = Theme.ink2
  func makeBody(configuration: Configuration) -> some View { StyleBody(configuration: configuration, color: color) }
  private struct StyleBody: View {
    let configuration: Configuration
    let color: Color
    @Environment(\.isEnabled) var enabled
    @State var hover = false
    var body: some View {
      configuration.label
        .font(.system(size: 13, weight: .medium)).foregroundStyle(color.opacity(enabled ? 1 : 0.4))
        .padding(.horizontal, 12).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.ink.opacity(hover && enabled ? 0.05 : 0)))
        .scaleEffect(configuration.isPressed ? 0.98 : 1)
        .animation(OB.quick, value: hover)
        .onHover { hover = $0 }.pointerStyle(.link).contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
  }
}

/// White with a hairline, for secondary actions and chips.
struct OBChipStyle: ButtonStyle {
  var selected = false
  var accent = false
  func makeBody(configuration: Configuration) -> some View { StyleBody(configuration: configuration, selected: selected, accent: accent) }
  private struct StyleBody: View {
    let configuration: Configuration
    let selected: Bool
    let accent: Bool
    @State var hover = false
    var body: some View {
      configuration.label
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(accent && !selected ? Theme.accentText : Theme.ink)
        .padding(.horizontal, 13).frame(height: 32)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(selected ? Theme.ink.opacity(0.07) : accent ? Theme.accentSurface : Theme.surface))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(selected ? Theme.ink.opacity(0.55) : (hover ? Theme.line2 : Theme.line), lineWidth: selected ? 1.5 : 1))
        .scaleEffect(configuration.isPressed ? 0.98 : 1)
        .animation(OB.quick, value: hover).animation(OB.quick, value: selected)
        .onHover { hover = $0 }.pointerStyle(.link).contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
  }
}

/// Plain hover/press feedback for custom rows and cards.
struct OBPressStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.scaleEffect(configuration.isPressed ? 0.98 : 1).animation(OB.quick, value: configuration.isPressed)
      .pointerStyle(.link)
  }
}

/// A small pill segmented control.
struct OBSegmented<Value: Hashable>: View {
  let values: [Value]
  @Binding var selection: Value
  let label: (Value) -> String
  @Namespace private var ns
  init(values: [Value], selection: Binding<Value>, label: @escaping (Value) -> String) {
    self.values = values; self._selection = selection; self.label = label
  }
  var body: some View {
    HStack(spacing: 2) {
      ForEach(values, id: \.self) { v in
        let on = v == selection
        Button { withAnimation(OB.quick) { selection = v } } label: {
          Text(label(v)).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(on ? Theme.ink : Theme.muted)
            .padding(.horizontal, 10).frame(height: 24)
            .background {
              if on { Capsule().fill(Theme.surface).overlay(Capsule().strokeBorder(Theme.line2)).matchedGeometryEffect(id: "seg", in: ns) }
            }
            .contentShape(Capsule())
        }.buttonStyle(OBPressStyle())
      }
    }
    .padding(2).background(Capsule().fill(Theme.surface2)).fixedSize()
  }
}

/// A labelled switch row.
struct OBToggleRow: View {
  let title: String
  @Binding var isOn: Bool
  var body: some View {
    HStack(spacing: 12) {
      Text(title).font(.system(size: 14, weight: .medium))
      Spacer()
      Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch).tint(Theme.ink).controlSize(.small)
    }
    .padding(.horizontal, 14).frame(height: 44)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.canvas))
  }
}

// MARK: - Surfaces

/// A white card with a hairline border that darkens on hover. `selected` draws an ink ring.
struct OBCard<Content: View>: View {
  var selected = false
  var hoverable = false
  var padding: CGFloat = 16
  @ViewBuilder var content: () -> Content
  @State private var hover = false
  var body: some View {
    content().padding(padding).frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: OB.radius, style: .continuous).fill(Theme.surface))
      .overlay(
        RoundedRectangle(cornerRadius: OB.radius, style: .continuous)
          .strokeBorder(selected ? Theme.ink : (hover ? Theme.line2 : Theme.line), lineWidth: selected ? 1.5 : 1)
      )
      .animation(OB.quick, value: hover).animation(OB.quick, value: selected)
      .onHover { if hoverable { hover = $0 } }
  }
}

/// An inline notice. Replaces alerts for routine errors.
struct OBBanner: View {
  let text: String
  var tone = Theme.warn
  var surface = Theme.warnSurface
  var symbol = "exclamationmark.circle"
  var dismiss: (() -> Void)?
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: symbol).foregroundStyle(tone).font(.system(size: 13, weight: .semibold))
      Text(text).font(.system(size: 13)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      if let dismiss {
        Button(action: dismiss) { Image(systemName: "xmark").font(Theme.Font.inlineClose) }
          .buttonStyle(OBQuietStyle(color: Theme.muted)).accessibilityLabel("Dismiss")
      }
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(surface))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tone.opacity(0.18)))
    .transition(.opacity.combined(with: .move(edge: .top)))
  }
}

/// Small caps label above a field.
struct OBLabel: View {
  let text: String
  var body: some View {
    Text(text).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.ink2)
  }
}

/// A large plain field with a hairline underline that darkens on focus.
struct OBLineField: View {
  let placeholder: String
  @Binding var text: String
  var size: CGFloat = 28
  var weight: Font.Weight = .regular
  @FocusState private var focused: Bool
  var body: some View {
    TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.faint))
      .textFieldStyle(.plain).font(.system(size: size, weight: weight)).tracking(size > 20 ? -0.4 : 0)
      .focused($focused).focusEffectDisabled()
      .padding(.vertical, 10)
      .overlay(alignment: .bottom) {
        ZStack(alignment: .leading) {
          Rectangle().fill(Theme.line).frame(height: 1)
          Rectangle().fill(Theme.ink).frame(height: 1.5).scaleEffect(x: focused ? 1 : 0, anchor: .leading)
        }.animation(OB.surface, value: focused)
      }
  }
}

/// A compact inline field inside cards.
struct OBInlineField: View {
  let placeholder: String
  @Binding var text: String
  var size: CGFloat = 13
  var weight: Font.Weight = .regular
  var color = Theme.ink
  var body: some View {
    // Sized by the text itself: a vertical text field in a row can measure as one line and cut off the rest.
    Text(text.isEmpty ? placeholder : text).font(.system(size: size, weight: weight)).lineLimit(6)
      .fixedSize(horizontal: false, vertical: true).padding(.trailing, 5).frame(maxWidth: .infinity, alignment: .leading).hidden()
      .overlay(alignment: .topLeading) {
        TextField("", text: $text, prompt: Text(placeholder).foregroundStyle(Theme.faint), axis: .vertical)
          .textFieldStyle(.plain).font(.system(size: size, weight: weight)).foregroundStyle(color)
          .focusEffectDisabled().lineLimit(1...6)
      }
  }
}

/// A field where each line is its own item: Return starts a new one. It grows with its text.
struct LinesField: View {
  let placeholder: String
  @Binding var text: String
  var body: some View {
    Text(text.isEmpty ? placeholder : text + " ").font(.system(size: 14)).lineSpacing(3).lineLimit(2...8)
      .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(Theme.faint).opacity(text.isEmpty ? 1 : 0).allowsHitTesting(false).accessibilityHidden(true)
      .padding(.horizontal, 12).padding(.vertical, 9)
      .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.canvas))
      .overlay {
        TextEditor(text: $text).font(.system(size: 14)).lineSpacing(3).foregroundStyle(Theme.ink)
          .scrollContentBackground(.hidden).scrollIndicators(.never).focusEffectDisabled()
          .padding(.horizontal, 7).padding(.vertical, 9)
      }
  }
}

// MARK: - Motion

/// Staggered entrance: fades and rises once, delayed by index.
struct Reveal: ViewModifier {
  let index: Int
  @Environment(\.onboardingStatic) private var isStatic
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shown = false
  func body(content: Content) -> some View {
    let visible = shown || isStatic || reduceMotion
    content.opacity(visible ? 1 : 0).offset(y: visible ? 0 : 10)
      .onAppear {
        guard !shown else { return }
        withAnimation(OB.spring.delay(0.05 + Double(index) * 0.045)) { shown = true }
      }
  }
}
extension View {
  func reveal(_ index: Int) -> some View { modifier(Reveal(index: index)) }
}

// MARK: - Coach thinking

/// First-person reasoning phrases while the coach works (V-02).
struct CoachThinkingView: View {
  let phrases: [String]
  @Environment(\.onboardingStatic) private var isStatic
  var body: some View {
    TimelineView(.periodic(from: .now, by: 2.4)) { context in
      let index = isStatic ? 0 : Int(context.date.timeIntervalSinceReferenceDate / 2.4) % max(1, phrases.count)
      VStack(alignment: .leading, spacing: 18) {
        HStack(spacing: 10) {
          PulsingCoachMark()
          Text(phrases[index]).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink2)
            .id(index).transition(.opacity.combined(with: .offset(y: 4)))
        }.animation(OB.surface, value: index)
        VStack(alignment: .leading, spacing: 10) {
          ForEach(0..<3) { row in ShimmerBar(width: [0.92, 0.74, 0.56][row], delay: Double(row) * 0.15) }
        }
      }
    }
    .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
  }
}

struct PulsingCoachMark: View {
  @Environment(\.onboardingStatic) private var isStatic
  @Environment(\.accessibilityReduceMotion) private var reduced
  var body: some View {
    CoachMark(size: 24, mood: .for(context: .thinking), headphones: true,
              animating: !isStatic && !reduced && DS.motionEnabled)
      .padding(4)
  }
}

struct ShimmerBar: View {
  let width: CGFloat
  let delay: Double
  @Environment(\.onboardingStatic) private var isStatic
  @State private var phase: CGFloat = -1
  var body: some View {
    GeometryReader { geo in
      RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface2)
        .overlay(
          LinearGradient(colors: [.clear, Theme.ink.opacity(0.07), .clear], startPoint: .leading, endPoint: .trailing)
            .frame(width: geo.size.width * 0.4).offset(x: phase * geo.size.width)
        )
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .frame(width: geo.size.width * width)
    }
    .frame(height: 14)
    .onAppear {
      guard !isStatic else { return }
      withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: false).delay(delay)) { phase = 1.2 }
    }
  }
}

func onboardingSignatureFont(size: CGFloat) -> Font {
  for name in ["SnellRoundhand", "BradleyHandITCTT-Bold"] {
    if let font = NSFont(name: name, size: size) { return Font(font) }
  }
  return .system(size: size, design: .serif).italic()
}

extension CoachSkill {
  var thinkingPhrases: [String] {
    switch self {
    case .seasonInterview: ["Reading your goals…", "Writing your questions…"]
    case .draftSeasonGoals: ["Estimating hours…", "Checking your free time…", "Setting milestones…"]
    case .draftMilestones: ["Setting milestones…", "Adding tasks…"]
    case .draftManifesto: ["Writing your season letter…"]
    default: ["Finding free time…", "Working around your events…"]
    }
  }
}

/// Resolve the hovered control in the window so scroll views never clip its explanation.
private struct SetupHintKey: PreferenceKey {
  struct Hint {
    let anchor: Anchor<CGRect>
    let text: String
  }
  static let defaultValue: Hint? = nil
  static func reduce(value: inout Hint?, nextValue: () -> Hint?) {
    if let next = nextValue() { value = next }
  }
}

private struct SetupHint: ViewModifier {
  let text: String
  @Environment(\.onboardingStatic) private var isStatic
  @State private var hovered = false
  @State private var visible = false
  /// Pressed since the pointer arrived: the user knows what it does, and a menu may be open over the hint.
  @State private var pressed = false
  @State private var monitor: Any?
  private func watch(_ on: Bool) {
    if let monitor { NSEvent.removeMonitor(monitor) }
    monitor = on ? NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
      pressed = true
      visible = false
      return event
    } : nil
  }
  func body(content: Content) -> some View {
    content
      .contentShape(Rectangle())
      .onHover { inside in
        hovered = inside
        pressed = false
        if !inside { visible = false }
        watch(inside)
      }
      .onDisappear { watch(false) }
      .task(id: hovered) {
        guard hovered else { return }
        do { try await Task.sleep(for: .milliseconds(900)) } catch { return }
        if hovered && !pressed && !Task.isCancelled { visible = true }
      }
      .accessibilityHint(text)
      .anchorPreference(key: SetupHintKey.self, value: .bounds) {
        let preview = isStatic && text.hasPrefix("Build or learn") && CommandLine.arguments.contains("--preview-hints")
        return (visible || preview) && !text.isEmpty ? .init(anchor: $0, text: text) : nil
      }
  }
}

extension View {
  func setupHint(_ text: String) -> some View { modifier(SetupHint(text: text)) }

  func setupHintOverlay() -> some View {
    overlayPreferenceValue(SetupHintKey.self) { hint in
      if let hint {
        GeometryReader { geo in
          let target = geo[hint.anchor]
          let x = max(12, min(target.minX, geo.size.width - 308))
          let above = target.maxY > geo.size.height - 124
          Text(hint.text)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: 270, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line2) }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            .alignmentGuide(.top) { above ? $0.height : 0 }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .offset(x: x, y: above ? target.minY - 8 : target.maxY + 8)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transaction { $0.animation = nil }
      }
    }
  }
}
