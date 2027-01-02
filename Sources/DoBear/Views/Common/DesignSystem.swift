import AppKit
import DoBearCore
import SwiftUI

// MARK: - Runtime switches

/// The app's clock. Views read `AppClock.now` instead of `Date()` so the snapshot harness can pin "now".
enum AppClock {
  static var override: Date? { didSet { TimeFormat.nowOverride = override } }
  static var now: Date { override ?? Date() }
}

/// Motion switch. The snapshot harness turns it off so reveals render in their final state.
enum DS {
  static var motionEnabled = true
  static func animation(_ animation: Animation) -> Animation? { motionEnabled ? animation : nil }
}

// MARK: - Buttons

enum DSButtonKind { case primary, secondary, accent, ghost, destructive, onDark, outlineDark }
/// Every button is one height with one shape and one padding, so they line up and are equally easy to hit. `.small`
/// only tightens the switchers of a narrow toolbar.
enum DSButtonSize {
  case small, regular, large
  var height: CGFloat { self == .large ? 32 : 28 }
  var padding: CGFloat { self == .large ? 16 : 12 }
  var font: Font { self == .large ? Theme.Font.uiStrong : self == .small ? Theme.Font.bodyMedium : Theme.Font.uiMedium }
}

/// Three looks: filled for the main action, outlined for everything else, outlined red for deleting. `.ghost` and `.accent`
/// are older names for the outlined and the filled one: a borderless button read as plain text until the pointer hit it.
struct DSButtonStyle: ButtonStyle {
  var kind: DSButtonKind
  var size: DSButtonSize = .regular
  var fullWidth = false
  init(_ kind: DSButtonKind, size: DSButtonSize = .regular, fullWidth: Bool = false) {
    self.kind = kind
    self.size = size
    self.fullWidth = fullWidth
  }
  func makeBody(configuration: Configuration) -> some View {
    DSButtonBody(configuration: configuration, kind: kind, size: size, fullWidth: fullWidth)
  }
}

private struct DSButtonBody: View {
  let configuration: ButtonStyleConfiguration
  let kind: DSButtonKind
  let size: DSButtonSize
  let fullWidth: Bool
  @State private var hovering = false
  @Environment(\.isEnabled) private var enabled

  private var colors: (fill: Color, hoverFill: Color, text: Color, border: Color) {
    switch kind {
    // Switched off, the bright fill would swallow its own label: a quiet field with readable text instead.
    case .primary where !enabled, .accent where !enabled: (Theme.surface3, Theme.surface3, Theme.ink2, .clear)
    case .primary, .accent: (Theme.primaryFill, Theme.primaryHover, Theme.onInk, Theme.primaryFill)
    case .secondary, .ghost: (Theme.surface, Theme.surface3, Theme.ink, Theme.line2)
    case .destructive: (Theme.surface, Theme.badSurface, Theme.badText, Theme.line2)
    case .onDark: (.white, Color(hex: 0xE9E9EE), Theme.recap, .white)
    case .outlineDark: (.clear, .white.opacity(0.08), Color(hex: 0xE5E5EA), Theme.onDarkLine)
    }
  }

  var body: some View {
    let c = colors
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
    configuration.label
      .font(size.font)
      .lineLimit(1)
      .foregroundStyle(c.text)
      .padding(.horizontal, size.padding)
      .frame(height: size.height)
      .frame(maxWidth: fullWidth ? .infinity : nil)
      .background(hovering && enabled ? c.hoverFill : c.fill, in: shape)
      .overlay(shape.strokeBorder(c.border, lineWidth: 1))
      .contentShape(shape)
      .scaleEffect(configuration.isPressed ? 0.98 : 1)
      .opacity(enabled ? (configuration.isPressed ? 0.9 : 1) : kind == .primary || kind == .accent ? 0.65 : 0.4)
      .animation(DS.animation(Theme.Motion.hover), value: hovering)
      .animation(DS.animation(Theme.Motion.snappy), value: configuration.isPressed)
      .onHover { hovering = $0 }
      .pointerStyle(.link)
  }
}

let PrimaryButton = DSButtonStyle(.primary)
let SecondaryButton = DSButtonStyle(.secondary)
let AccentButton = DSButtonStyle(.accent)
let GhostButton = DSButtonStyle(.ghost)

extension ButtonStyle where Self == DSButtonStyle {
  static func ds(_ kind: DSButtonKind, size: DSButtonSize = .regular, fullWidth: Bool = false) -> DSButtonStyle {
    DSButtonStyle(kind, size: size, fullWidth: fullWidth)
  }
}

extension View {
  /// The outlined button face for a control that draws its own label (drop-downs, pickers, date buttons).
  func controlFace(padding: CGFloat = 10, on: Bool = false) -> some View { modifier(ControlFace(padding: padding, on: on)) }
  /// An icon that opens a menu ("…"), sized and lit like every other icon button.
  func iconMenu() -> some View {
    menuStyle(.button).buttonStyle(IconButtonStyle(radius: Theme.Radius.control)).menuIndicator(.hidden).fixedSize()
  }
}

private struct ControlFace: ViewModifier {
  let padding: CGFloat
  let on: Bool
  @State private var hovering = false
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
    content
      .padding(.horizontal, padding).frame(minHeight: 28)
      .background(on ? Theme.selection : hovering ? Theme.surface3 : Theme.surface, in: shape)
      .overlay(shape.strokeBorder(Theme.line2, lineWidth: 1))
      .contentShape(shape)
      .onHover { hovering = $0 }
      .pointerStyle(.link)
  }
}

/// The label of an `iconMenu()`.
struct MoreIcon: View {
  var body: some View {
    Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 28).contentShape(Rectangle())
  }
}

/// Square icon button (chevrons, close, row actions). Two sizes: 24 inside rows, 28 everywhere else.
struct IconButton: View {
  let symbol: String
  var label: String
  var size: CGFloat = 26
  var weight: Font.Weight = .medium
  var tint: Color = Theme.muted
  var filled = false
  let action: () -> Void
  init(
    _ symbol: String, label: String, size: CGFloat = 26, weight: Font.Weight = .medium,
    tint: Color = Theme.muted, filled: Bool = false, action: @escaping () -> Void
  ) {
    self.symbol = symbol
    self.label = label
    self.size = size
    self.weight = weight
    self.tint = tint
    self.filled = filled
    self.action = action
  }
  private var side: CGFloat { size <= 24 ? 24 : 28 }
  var body: some View {
    Button(action: action) {
      Image(systemName: symbol).font(.system(size: side == 24 ? 12 : 13, weight: weight))
        .frame(width: side, height: side)
    }
    .buttonStyle(IconButtonStyle(tint: tint, filled: filled, radius: side == 24 ? 6 : Theme.Radius.control))
    .accessibilityLabel(label)
    .help(label)
  }
}

struct IconButtonStyle: ButtonStyle {
  var tint: Color = Theme.muted
  var filled = false
  var radius: CGFloat = 6
  var hoverFill: Color = Theme.hover
  func makeBody(configuration: Configuration) -> some View {
    Styled(configuration: configuration, style: self)
  }
  private struct Styled: View {
    let configuration: ButtonStyleConfiguration
    let style: IconButtonStyle
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled
    var body: some View {
      let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
      configuration.label
        .foregroundStyle(hovering ? Theme.ink : style.tint)
        .background(style.filled ? Theme.surface2 : (hovering ? style.hoverFill : .clear), in: shape)
        .contentShape(shape)
        .scaleEffect(configuration.isPressed ? 0.94 : 1)
        .opacity(enabled ? 1 : 0.35)
        .animation(DS.animation(Theme.Motion.hover), value: hovering)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
    }
  }
}

/// Plain rows and tiles that should still answer the pointer: hover tint, pointer cursor, press 0.98.
struct RowButtonStyle: ButtonStyle {
  var radius: CGFloat = 7
  var hoverFill: Color = Theme.hover
  var selected = false
  var selectedFill: Color = Theme.selection
  var pressScale: CGFloat = 0.98
  func makeBody(configuration: Configuration) -> some View {
    Styled(configuration: configuration, style: self)
  }
  private struct Styled: View {
    let configuration: ButtonStyleConfiguration
    let style: RowButtonStyle
    @State private var hovering = false
    var body: some View {
      let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
      configuration.label
        .background(
          style.selected ? style.selectedFill : (hovering ? style.hoverFill : .clear), in: shape
        )
        .contentShape(shape)
        .scaleEffect(configuration.isPressed ? style.pressScale : 1)
        .animation(DS.animation(Theme.Motion.hover), value: hovering)
        .animation(DS.animation(Theme.Motion.snappy), value: configuration.isPressed)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
    }
  }
}

/// Whole cards as buttons: a 1 pt lift and a deeper shadow on hover.
struct CardButtonStyle: ButtonStyle {
  var radius: CGFloat = Theme.Radius.card
  func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration, radius: radius) }
  private struct Styled: View {
    let configuration: ButtonStyleConfiguration
    let radius: CGFloat
    @State private var hovering = false
    var body: some View {
      configuration.label
        .contentShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .shadow(color: .black.opacity(hovering ? 0.07 : 0), radius: 10, y: 4)
        .offset(y: hovering ? -1 : 0)
        .scaleEffect(configuration.isPressed ? 0.985 : 1)
        .animation(DS.animation(Theme.Motion.surface), value: hovering)
        .animation(DS.animation(Theme.Motion.snappy), value: configuration.isPressed)
        .onHover { hovering = $0 }
        .pointerStyle(.link)
    }
  }
}

/// A short extra action beside a heading ("Edit areas"). Looks like every other button.
struct LinkButton: View {
  let title: String
  let action: () -> Void
  var body: some View { Button(title, action: action).buttonStyle(.ds(.secondary)) }
}

// MARK: - Toggle (mockup `.tog`: 34x20, green)

struct GreenToggle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 10) {
      configuration.label
      Spacer(minLength: 0)
      DSSwitch(isOn: configuration.$isOn)
    }
  }
}

struct DSSwitch: View {
  @Binding var isOn: Bool
  @Environment(\.isEnabled) private var enabled
  @Environment(\.rowTitle) private var rowTitle
  var body: some View {
    Button {
      withAnimation(DS.animation(Theme.Motion.snappy)) { isOn.toggle() }
    } label: {
      ZStack(alignment: isOn ? .trailing : .leading) {
        Capsule().fill(isOn ? Theme.ok : Theme.surface3)
        Circle().fill(.white).frame(width: 16, height: 16)
          .shadow(color: .black.opacity(0.2), radius: 1, y: 1)
          .padding(2)
      }
      .frame(width: 34, height: 20)
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .opacity(enabled ? 1 : 0.45)
    .pointerStyle(.link)
    .accessibilityLabel(rowTitle)
    .accessibilityAddTraits(.isToggle)
    .accessibilityValue(isOn ? "On" : "Off")
  }
}

struct CheckToggleStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: 10) {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
          .fill(configuration.isOn ? Theme.ink : Theme.surface)
          .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
              .strokeBorder(configuration.isOn ? Theme.ink : Theme.line2, lineWidth: 1))
          .overlay {
            if configuration.isOn {
              Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.onInk)
            }
          }
          .frame(width: 16, height: 16)
          .progressMotion(configuration.isOn, duration: 0.12)
          .modifier(CheckPop(isOn: configuration.isOn))
        configuration.label.frame(maxWidth: .infinity, alignment: .leading)
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).pointerStyle(.link)
  }
}

// MARK: - Segmented pills (mockup `.seg`)

struct SegmentedPills<Value: Hashable>: View {
  let values: [Value]
  @Binding var selection: Value
  var stretch = false
  var size: DSButtonSize = .regular
  var track: Color = Theme.surface3
  /// A count after the title; 0 shows none.
  var badge: (Value) -> Int
  let label: (Value) -> String
  @Namespace private var pill

  init(
    values: [Value], selection: Binding<Value>, stretch: Bool = false, size: DSButtonSize = .regular,
    track: Color = Theme.surface3, badge: @escaping (Value) -> Int = { _ in 0 }, label: @escaping (Value) -> String
  ) {
    self.values = values
    _selection = selection
    self.stretch = stretch
    self.size = size
    self.track = track
    self.badge = badge
    self.label = label
  }

  var body: some View {
    HStack(spacing: 0) {
      ForEach(values, id: \.self) { value in
        Segment(
          title: label(value), badge: badge(value), selected: selection == value, stretch: stretch, size: size,
          namespace: pill
        ) {
          withAnimation(DS.animation(Theme.Motion.snappy)) { selection = value }
        }
      }
    }
    .padding(2)
    .background(track, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }

  private struct Segment: View {
    let title: String
    let badge: Int
    let selected: Bool
    let stretch: Bool
    let size: DSButtonSize
    let namespace: Namespace.ID
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
      Button(action: action) {
        HStack(spacing: 5) {
          Text(title)
          if badge > 0 {
            Text("\(badge)").font(Theme.Font.number(11, .semibold)).foregroundStyle(Theme.ink2)
              .padding(.horizontal, 5).frame(minWidth: 17, minHeight: 15).background(Theme.surface3, in: Capsule())
          }
        }
          .font(Theme.Font.bodyMedium)
          .foregroundStyle(selected ? Theme.ink : (hovering ? Theme.ink2 : (stretch ? Theme.muted : Theme.ink2)))
          .lineLimit(1)
          .fixedSize(horizontal: !stretch, vertical: false)
          .padding(.horizontal, stretch ? 6 : size == .small ? 9 : 12)
          .frame(height: 24)
          .frame(maxWidth: stretch ? .infinity : nil)
          .background {
            if selected {
              RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.surface)
                .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                .matchedGeometryEffect(id: "selection", in: namespace)
            }
          }
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovering = $0 }
      .pointerStyle(.link)
      .accessibilityAddTraits(selected ? .isSelected : [])
    }
  }
}

// MARK: - Fields

/// A text field well: white, hairline border, 8 pt radius, focus ring in ink.
struct FieldWell: ViewModifier {
  var height: CGFloat? = 28
  var focused = false
  func body(content: Content) -> some View {
    content
      .textFieldStyle(.plain)
      .font(Theme.Font.ui)
      .padding(.horizontal, 10)
      .frame(minHeight: height)
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(focused ? Theme.ink.opacity(0.55) : Theme.line2, lineWidth: 1))
  }
}

extension View {
  func fieldWell(height: CGFloat? = 28, focused: Bool = false) -> some View {
    modifier(FieldWell(height: height, focused: focused))
  }
}

/// A − value + stepper drawn in the system style of the mockups.
struct ValueStepper: View {
  let text: String
  /// At the smallest or the largest value, that side is off.
  var atMin = false, atMax = false
  let decrement: () -> Void
  let increment: () -> Void
  var body: some View {
    HStack(spacing: 0) {
      IconButton("minus", label: "Less", size: 24, action: decrement).disabled(atMin)
      Text(text).font(Theme.Font.number(12, .medium)).foregroundStyle(Theme.ink).frame(minWidth: 64)
      IconButton("plus", label: "More", size: 24, action: increment).disabled(atMax)
    }
    .padding(2)
    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

// MARK: - App appearance

extension View {
  /// House defaults for text and controls. Follows the system appearance (dark first).
  func doBearAppearance() -> some View {
    self.font(Theme.Font.ui)
      .foregroundStyle(Theme.ink)
      .tint(Theme.ink)
      .buttonStyle(SecondaryButton)
      .toggleStyle(GreenToggle())
      .presentationBackground(Theme.surface)
      .background { InitialWindowFocus().frame(width: 0, height: 0).accessibilityHidden(true) }
      .modifier(FollowsLook())
      // Date pickers count like the rest of DoBear on a Mac set to another calendar.
      .transformEnvironment(\.calendar) { if $0.identifier != .gregorian { $0 = AppCalendar.current } }
  }
}

/// Give AppKit a non-editing initial responder during attachment, before it can select a field.
/// Only the first host in a window installs it. Tab and explicit clicks move focus normally.
private struct InitialWindowFocus: NSViewRepresentable {
  final class Anchor: NSView {
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      guard let window, !(window.initialFirstResponder is Anchor),
            !(window.firstResponder is CaptureEditor.Editor) else { return }
      window.initialFirstResponder = self
      if !window.isKeyWindow || window.firstResponder === window || window.firstResponder == nil {
        window.makeFirstResponder(self)
      }
    }

    override func keyDown(with event: NSEvent) {
      if event.keyCode == 48 {
        if event.modifierFlags.contains(.shift) { window?.selectPreviousKeyView(nil) }
        else { window?.selectNextKeyView(nil) }
      } else { super.keyDown(with: event) }
    }
  }

  func makeNSView(context: Context) -> Anchor { Anchor() }
  func updateNSView(_ view: Anchor, context: Context) {}
}
