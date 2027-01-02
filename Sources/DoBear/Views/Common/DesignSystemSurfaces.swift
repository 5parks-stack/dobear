import DoBearCore
import AppKit
import SwiftUI

// MARK: - Cards

/// Mockup `.card` / `.blk`: white, 1 pt hairline, 12 pt continuous radius, a soft two-layer shadow.
struct Card<Content: View>: View {
  @Environment(\.flatSurfaces) private var flat
  var padding: CGFloat = 14
  var radius: CGFloat = Theme.Radius.card
  var fill: Color = Theme.surface
  var border: Color = Theme.line
  var shadow = true
  @ViewBuilder var content: () -> Content
  init(
    padding: CGFloat = 14, radius: CGFloat = Theme.Radius.card, fill: Color = Theme.surface,
    border: Color = Theme.line, shadow: Bool = true, @ViewBuilder content: @escaping () -> Content
  ) {
    self.padding = padding
    self.radius = radius
    self.fill = fill
    self.border = border
    self.shadow = shadow
    self.content = content
  }
  var body: some View {
    content()
      .padding(padding)
      .frame(maxWidth: .infinity, alignment: .leading)
      .modifier(CardChrome(flat: flat, radius: radius, fill: fill, border: border))
  }
}

/// Static panels sit on one pane surface: in a flat context a card draws no fill, border or shadow
/// (tinted fills such as a Coach suggestion keep their tint as a flat wash).
private struct CardChrome: ViewModifier {
  let flat: Bool
  let radius: CGFloat
  let fill: Color
  let border: Color
  func body(content: Content) -> some View {
    if flat {
      if fill == Theme.surface || fill == Theme.raised || fill == Theme.surface2 {
        content
      } else {
        content.background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
      }
    } else {
      content.surface(radius: radius, fill: fill, border: border)
    }
  }
}

private struct FlatSurfacesKey: EnvironmentKey { static let defaultValue = false }
private struct InspectorEmbeddedKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
  /// Static panels and lists draw on the pane's single surface (no card fill, border or shadow).
  var flatSurfaces: Bool {
    get { self[FlatSurfacesKey.self] }
    set { self[FlatSurfacesKey.self] = newValue }
  }
  /// Inside an inspector disclosure row: the row already names the section, so cards hide their own title.
  var inspectorEmbedded: Bool {
    get { self[InspectorEmbeddedKey.self] }
    set { self[InspectorEmbeddedKey.self] = newValue }
  }
}

extension View {
  /// One surface per pane: cards inside become flat.
  func flatSurfaces(_ on: Bool = true) -> some View { environment(\.flatSurfaces, on) }
}

extension View {
  /// A page screen's content column (Goals, Habits, Journal, Insights): shared gutter, top inset and max width,
  /// centred in wide windows.
  func pageColumn(bottom: CGFloat = 40) -> some View {
    self.padding(.horizontal, Theme.Layout.pageGutter).padding(.top, Theme.Layout.pageTop).padding(.bottom, bottom)
      .frame(maxWidth: Theme.Layout.pageMaxWidth).frame(maxWidth: .infinity)
  }

  func surface(
    radius: CGFloat = Theme.Radius.card, fill: Color = Theme.surface, border: Color = Theme.line,
    shadow: Bool = true
  ) -> some View {
    modifier(SurfaceChrome(radius: radius, fill: fill, border: border))
  }
  /// Floating surfaces (popovers, toasts, the coach pill).
  func floating(radius: CGFloat = Theme.Radius.card) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    return self.background {
      shape.fill(Theme.surface.opacity(0.97))
        .shadow(color: .black.opacity(0.06), radius: 2, y: 1)
        .shadow(color: .black.opacity(0.11), radius: 15, y: 10)
    }
    .overlay(shape.strokeBorder(Theme.line, lineWidth: 1))
  }
}

/// A card made of rows: a header strip, hairline-separated content. Mockup `.grp` / `.gh`.
struct GroupCard<Header: View, Content: View>: View {
  var radius: CGFloat = Theme.Radius.xl
  @ViewBuilder var header: () -> Header
  @ViewBuilder var content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) { header() }
        .font(Theme.Font.uiStrong)
        .padding(.horizontal, 16).frame(height: 44)
      Hairline()
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    .modifier(GroupChrome(radius: radius))
  }
}

struct Hairline: View {
  var vertical = false
  var color: Color = Theme.separator
  var body: some View {
    Rectangle().fill(color)
      .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
  }
}

// MARK: - Labels

/// Sentence-case section label.
struct SectionHeader: View {
  let title: String
  var color: Color = Theme.ink2
  var body: some View {
    Text(title).font(Theme.Font.section).foregroundStyle(color).settingAnchor(title)
  }
}

struct PageHeader<Trailing: View>: View {
  let title: String
  var subtitle: String?
  @ViewBuilder var trailing: () -> Trailing
  init(_ title: String, subtitle: String? = nil, @ViewBuilder trailing: @escaping () -> Trailing) {
    self.title = title
    self.subtitle = subtitle
    self.trailing = trailing
  }
  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(Theme.Font.page).tracking(-0.4).foregroundStyle(Theme.ink)
        if let subtitle {
          Text(subtitle).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted).lineLimit(1)
        }
      }
      // The title block keeps its size; trailing controls give way first (labels never wrap or truncate).
      .fixedSize(horizontal: true, vertical: false)
      .layoutPriority(1)
      Spacer(minLength: 12)
      trailing()
    }
    // Same title row as the pane screens (Tasks, Notes), so titles sit on one line across tabs.
    .frame(minHeight: Theme.Layout.headerHeight)
  }
}

extension PageHeader where Trailing == EmptyView {
  init(_ title: String, subtitle: String? = nil) {
    self.init(title, subtitle: subtitle) { EmptyView() }
  }
}

/// `.chip`: 24 pt capsule.
struct Chip: View {
  let text: String
  var dot: Color?
  var symbol: String?
  var style: Style = .filled
  /// `selected` is the chosen one among `outlined` options.
  enum Style { case filled, outlined, selected, dashed, coach }
  init(text: String, dot: Color? = nil, symbol: String? = nil, style: Style = .filled) {
    self.text = text
    self.dot = dot
    self.symbol = symbol
    self.style = style
  }
  var body: some View {
    HStack(spacing: 6) {
      if let dot { Circle().fill(dot).frame(width: 7, height: 7) }
      if let symbol { Image(systemName: symbol).font(.system(size: 10.5, weight: .semibold)) }
      Text(text).lineLimit(1)
    }
    .font(Theme.Font.bodyMedium)
    .foregroundStyle(
      style == .dashed ? Theme.muted : style == .coach ? Theme.accentText : style == .selected ? Theme.ink : Theme.ink2
    )
    .padding(.horizontal, 10)
    .frame(height: 24)
    .background(
      style == .filled ? Theme.surface2 : style == .coach ? Theme.accentSurface
        : style == .outlined ? Theme.surface : style == .selected ? Theme.surface3 : .clear, in: Capsule(style: .circular)
    )
    .overlay {
      switch style {
      case .outlined: Capsule(style: .circular).strokeBorder(Theme.line, lineWidth: 1)
      case .selected: Capsule(style: .circular).strokeBorder(Theme.ink2, lineWidth: 1.25)
      case .dashed: Capsule().strokeBorder(Theme.line2, style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
      default: EmptyView()
      }
    }
  }
}

/// "Archived" under a list: one chip per archived item; clicking a chip restores it.
struct ArchivedChips: View {
  struct Item: Identifiable {
    let id: UUID
    let title: String
    var dot: Color? = nil
  }
  let items: [Item]
  let restore: (UUID) -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(title: "Archived")
      FlowLayout(spacing: 6) {
        ForEach(items) { item in
          Button { restore(item.id) } label: {
            Chip(text: item.title.isEmpty ? "Untitled" : item.title, dot: item.dot, symbol: "arrow.uturn.backward", style: .outlined)
          }
          .buttonStyle(RowButtonStyle(radius: 12))
          .help("Restore")
        }
      }
    }
  }
}

enum Tone {
  case ok, warn, bad, neutral, coach
  var surface: Color {
    switch self {
    case .ok: Theme.okSurface
    case .warn: Theme.warnSurface
    case .bad: Theme.badSurface
    case .neutral: Theme.surface2
    case .coach: Theme.accentSurface
    }
  }
  var text: Color {
    switch self {
    case .ok: Theme.okText
    case .warn: Theme.warnText
    case .bad: Theme.badText
    case .neutral: Theme.muted
    case .coach: Theme.accentText
    }
  }
  var solid: Color {
    switch self {
    case .ok: Theme.ok
    case .warn: Theme.warn
    case .bad: Theme.bad
    case .neutral: Theme.faint
    case .coach: Theme.accent
    }
  }
}

/// On track / Behind / Ahead pills (`.pill` in 04-season).
struct StatusPill: View {
  let text: String
  var tone: Tone = .neutral
  init(text: String, tone: Tone) {
    self.text = text
    self.tone = tone
  }
  init(text: String, color: Color) {
    self.text = text
    self.tone = color == Theme.ok ? .ok : color == Theme.warn ? .warn : color == Theme.bad ? .bad : .neutral
  }
  /// Keep the label and dot together at narrow widths.
  var body: some View {
    HStack(spacing: 5) {
      Circle().fill(tone.text).frame(width: 5, height: 5)
      Text(text).font(Theme.Font.caption).foregroundStyle(tone.text)
    }
    .padding(.horizontal, 7).padding(.vertical, 3)
    .background(tone.surface, in: Capsule())
    .fixedSize()
  }
}

/// Neutral grey pill for a plain label or goal priority (Core / Secondary).
struct GreyPill: View {
  let text: String
  var icon: String? = nil
  var body: some View {
    HStack(spacing: 4) {
      if let icon { Image(systemName: icon).font(.system(size: 9.5, weight: .semibold)) }
      Text(text).font(Theme.Font.caption).lineLimit(1)
    }
    .foregroundStyle(Theme.muted)
    .padding(.horizontal, 7).padding(.vertical, 3)
    .background(Theme.surface2, in: Capsule())
    .fixedSize()
  }
}

struct PriorityPill: View {
  let priority: GoalPriority
  var body: some View { GreyPill(text: priority.displayName) }
}

// MARK: - Data marks

/// Goal colour dot (`.gdot`).
struct GoalDot: View {
  let color: Color
  var size: CGFloat = 9
  var body: some View {
    Circle().fill(color).frame(width: size, height: size)
  }
}

/// A rounded track with an optional "should be" tick (`.track` + `.tick`).
struct ProgressTrack: View {
  let value: Double
  var expected: Double? = nil
  var color = Theme.progress
  var height: CGFloat = 4
  var track: Color = Theme.surface2
  var body: some View {
    GeometryReader { geo in
      ZStack(alignment: .leading) {
        Capsule().fill(track).frame(height: height)
        Capsule().fill(color).frame(width: max(height, geo.size.width * min(1, max(0, value))), height: height)
          .opacity(value > 0 ? 1 : 0)
        if let expected {
          RoundedRectangle(cornerRadius: 1).fill(Theme.ink).frame(width: 2, height: height + 8)
            .offset(x: max(0, geo.size.width - 2) * min(1, max(0, expected)))
        }
      }
      .frame(height: height)  // the marker overhangs the bar evenly
    }
    .frame(height: height)
    // Progress changes glide (crossfade only under Reduce Motion, none in snapshots).
    .motion(Theme.Motion.surface, value: value)
    .accessibilityElement()
    .accessibilityValue(Text("\(Percent.whole(value)) percent"))
  }
}

/// Stacked capacity bar. Empty segments take no room, so a single full one reaches the end.
struct StackedBar: View {
  let segments: [(Double, Color)]
  var height: CGFloat = 8
  var gap: CGFloat = 0
  var track: Color = Theme.surface3
  var body: some View {
    GeometryReader { geo in
      let shown = segments.indices.filter { segments[$0].0 > 0 }
      let total = max(1, segments.reduce(0) { $0 + $1.0 })
      HStack(spacing: gap) {
        ForEach(shown, id: \.self) { i in
          segments[i].1.frame(width: max(0, (geo.size.width - gap * CGFloat(shown.count - 1)) * segments[i].0 / total))
        }
      }
    }
    .frame(height: height)
    .background(track)
    .clipShape(Capsule())
    .motion(Theme.Motion.surface, value: segments.map(\.0))
  }
}

struct Ring: View {
  let fraction: Double
  var color = Theme.ok
  var track: Color? = nil
  var lineWidth: CGFloat = 4
  var body: some View {
    ZStack {
      Circle().stroke(track ?? color.opacity(0.18), lineWidth: lineWidth)
      Circle().trim(from: 0, to: min(1, max(0, fraction)))
        .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
        .rotationEffect(.degrees(-90))
    }
    .padding(lineWidth / 2)
    .motion(Theme.Motion.surface, value: fraction)
  }
}

// MARK: - States

/// Empty states say what will appear here and offer the one next step.
struct EmptyState<Action: View>: View {
  let symbol: String
  let title: String
  var message: String?
  var coach = false
  var mascot = false
  @ViewBuilder var action: () -> Action
  init(
    symbol: String, title: String, message: String? = nil, coach: Bool = false, mascot: Bool = false,
    @ViewBuilder action: @escaping () -> Action
  ) {
    self.symbol = symbol
    self.title = title
    self.message = message
    self.coach = coach
    self.mascot = mascot
    self.action = action
  }
  var body: some View {
    VStack(spacing: 10) {
      ZStack {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .fill(coach ? Theme.accentSurface : Theme.surface2)
          .frame(width: 44, height: 44)
        if mascot {
          MascotTile(size: 44)
        } else if coach {
          CoachMark(size: 20)
        } else {
          Image(systemName: symbol).font(.system(size: 22, weight: .medium)).foregroundStyle(Theme.muted)
        }
      }
      Text(title).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink)
      if let message {
        Text(message).font(Theme.Font.ui).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
          .frame(maxWidth: 300)
      }
      action().padding(.top, 4)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, 28)
  }
}

extension EmptyState where Action == EmptyView {
  init(symbol: String, title: String, message: String? = nil, coach: Bool = false) {
    self.init(symbol: symbol, title: title, message: message, coach: coach) { EmptyView() }
  }
}

struct Toast<Actions: View>: View {
  let text: String
  var symbol: String? = nil
  @ViewBuilder var actions: () -> Actions
  init(text: String, symbol: String? = nil, @ViewBuilder actions: @escaping () -> Actions) {
    self.text = text
    self.symbol = symbol
    self.actions = actions
  }
  var body: some View {
    HStack(spacing: 10) {
      if let symbol {
        Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
      }
      Text(text).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(2)
      HStack(spacing: 6) { actions() }.buttonStyle(.ds(.secondary, size: .small))
    }
    .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
    .frame(minHeight: 42)
    .floating(radius: 12)
    .transition(.rise(y: 12))
  }
}

// MARK: - Form rows (`.field`)

/// The quiet line under a setting's title.
struct SettingCaption: View {
  let text: String
  init(_ text: String) { self.text = text }
  var body: some View {
    Text(text).font(Theme.Font.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
  }
}

extension EnvironmentValues {
  /// The title of the form row a control sits in, so its switch has a name in VoiceOver.
  @Entry var rowTitle = ""
}

struct FormRow<Trailing: View>: View {
  let title: String
  var symbol: String?
  /// One line under the title saying what the setting does.
  var caption: String?
  var divider = true
  @ViewBuilder var trailing: () -> Trailing
  init(_ title: String, symbol: String? = nil, caption: String? = nil, divider: Bool = true, @ViewBuilder trailing: @escaping () -> Trailing) {
    self.title = title
    self.symbol = symbol
    self.caption = caption
    self.divider = divider
    self.trailing = trailing
  }
  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        if let symbol {
          Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.muted).frame(width: 18)
        }
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
          if let caption { SettingCaption(caption) }
        }
        Spacer(minLength: 12)
        trailing().environment(\.rowTitle, title)
      }
      // Tall trailing content (a multi-line field) keeps a margin instead of touching the divider.
      .padding(.vertical, caption == nil ? 6 : 10)
      .frame(minHeight: 44)
      if divider { Hairline() }
    }
    .settingAnchor(title)
  }
}

// MARK: - Layout helpers

/// Wrapping row for chips.
extension View {
  /// The app's look for a drop-down `Picker`: a quiet field instead of the grey system button. It opens the usual menu.
  /// The label is hidden, so name the picker for VoiceOver. `width` keeps a column of them level.
  func dsMenu(width: CGFloat? = nil) -> some View {
    labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).tint(Theme.ink).monospacedDigit()
      .fixedSize(horizontal: width == nil, vertical: true)
      .frame(width: width)
      .controlFace(padding: width == nil ? 6 : 0)
  }
}

extension String {
  /// A user's own name, cut short for a drop-down. A borderless pop-up is as wide as its title and never truncates it.
  func menuTitle(_ limit: Int = 32) -> String {
    count > limit ? prefix(limit - 1).trimmingCharacters(in: .whitespaces) + "…" : self
  }
}

struct FlowLayout: Layout {
  var spacing: CGFloat = 6
  var lineSpacing: CGFloat = 6
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let width = proposal.width ?? .infinity
    var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
    for view in subviews {
      let size = view.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width {
        y += line + lineSpacing
        x = 0
        line = 0
      }
      x += size.width + spacing
      widest = max(widest, x - spacing)
      line = max(line, size.height)
    }
    return CGSize(width: proposal.width ?? widest, height: y + line)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
    for view in subviews {
      let size = view.sizeThatFits(.unspecified)
      if x > bounds.minX && x + size.width > bounds.maxX {
        y += line + lineSpacing
        x = bounds.minX
        line = 0
      }
      view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      line = max(line, size.height)
    }
  }
}

/// Staggered reveal: rows rise 6 pt and fade in, 40 ms apart.
/// Under Reduce Motion the rows only fade, all at once.
struct DSReveal: ViewModifier {
  let index: Int
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var shown = !DS.motionEnabled
  func body(content: Content) -> some View {
    content
      .opacity(shown ? 1 : 0)
      .offset(y: shown || reduceMotion ? 0 : 6)
      .onAppear {
        guard !shown else { return }
        let curve = reduceMotion ? Theme.Motion.fadeReduced : Theme.Motion.surface.delay(Double(min(index, 10)) * 0.04)
        withAnimation(curve) { shown = true }
      }
  }
}

extension View {
  func dsReveal(_ index: Int) -> some View { modifier(DSReveal(index: index)) }
}

/// A native behind-window material (the sidebar's vibrancy).
struct VisualEffect: NSViewRepresentable {
  var material: NSVisualEffectView.Material = .sidebar
  var blending: NSVisualEffectView.BlendingMode = .behindWindow
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = material
    view.blendingMode = blending
    view.state = .followsWindowActiveState
    return view
  }
  func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

/// Sheet chrome: title, close, content, a footer bar. No default Form chrome.
struct SheetChrome<Content: View, Footer: View>: View {
  let title: String
  var eyebrow: String?
  var width: CGFloat = 520
  var close: (() -> Void)?
  /// Nothing here is saved until its button is pressed, so ⌘Z stays inside the form.
  var draft = false
  @ViewBuilder var content: () -> Content
  @ViewBuilder var footer: () -> Footer
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 4) {
          if let eyebrow { SectionHeader(title: eyebrow) }
          Text(title).font(Theme.Font.title).tracking(-0.2).foregroundStyle(Theme.ink)
        }
        Spacer()
        if let close {
          IconButton("xmark", label: "Close", size: 24, action: close).keyboardShortcut(.cancelAction)
        }
      }
      .padding(.horizontal, 22).padding(.top, 20).padding(.bottom, 14)
      content().padding(.horizontal, 22)
      HStack(spacing: 8) { footer() }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .background(Theme.canvas.opacity(0.6))
        .overlay(alignment: .top) { Hairline() }
        .padding(.top, 18)
    }
    .frame(width: width)
    .background(Theme.surface)
    .draftForm(draft)
    .doBearAppearance()
  }
}


private struct GroupChrome: ViewModifier {
  @Environment(\.flatSurfaces) private var flat
  let radius: CGFloat
  func body(content: Content) -> some View {
    if flat { content.overlay(alignment: .bottom) { Hairline() } } else { content.surface(radius: radius) }
  }
}

/// Static surface. In a flat pane it draws only a hairline outline on the pane's single surface (no raised fill);
/// tinted fills keep their wash. Never casts a shadow: only `.floating()` surfaces do.
private struct SurfaceChrome: ViewModifier {
  @Environment(\.flatSurfaces) private var flat
  let radius: CGFloat
  let fill: Color
  let border: Color
  func body(content: Content) -> some View {
    let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
    let neutral = fill == Theme.surface || fill == Theme.raised || fill == Theme.surface2
    content
      .background { if !(flat && neutral) { shape.fill(fill) } }
      .overlay { if !flat { shape.strokeBorder(border, lineWidth: 1) } }
  }
}

extension GoalDot {
  /// The goal's colour dot, used wherever a goal is named in a list. The icon chip is for the goal page and Goals rows.
  init(goal: Goal, size: CGFloat = 8) { self.init(color: Theme.goal(goal.colorIndex).solid, size: size) }
}
