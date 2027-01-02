import AppKit
import DoBearCore
import SwiftUI

/// How a `LiveTextEditor` looks. `markdown` styles headings, lists, bold, italic and links in place; the text itself
/// is always the plain Markdown that is stored.
struct LiveTextStyle: Equatable {
  var size: CGFloat = 15
  var lineSpacing: CGFloat = 4
  var ink = NSColor(Theme.ink)
  var markdown = true
}

/// What the floating format bar and the "/" menu need to know about the text view.
@MainActor final class LiveTextController: ObservableObject {
  /// The selected words, in the editor's own coordinates; nil when nothing is selected.
  @Published fileprivate(set) var selection: CGRect?
  struct Slash: Equatable { var rect: CGRect; var query: String }
  @Published fileprivate(set) var slash: Slash?
  @Published var highlighted = 0
  fileprivate(set) weak var view: LiveNSTextView?

  enum Command: String, CaseIterable, Identifiable {
    case heading = "Heading", list = "List", checklist = "Checklist", divider = "Divider", link = "Link"
    var id: Self { self }
    var symbol: String {
      switch self {
      case .heading: "number"
      case .list: "list.bullet"
      case .checklist: "checklist"
      case .divider: "minus"
      case .link: "link"
      }
    }
  }
  var commands: [Command] {
    guard let q = slash?.query, !q.isEmpty else { return Command.allCases }
    return Command.allCases.filter { $0.rawValue.lowercased().hasPrefix(q.lowercased()) }
  }

  func mark(_ marker: String) { view?.edit { MarkdownEdits.toggle(marker, in: $0, selection: $1) } }
  func line(_ kind: MarkdownEdits.Line) { view?.edit { MarkdownEdits.toggle(kind, in: $0, selection: $1) } }
  func link() { view?.edit { MarkdownEdits.link(in: $0, selection: $1) } }

  /// Runs a "/" command: the typed "/…" goes first, then the block is added in its place.
  func run(_ command: Command) {
    guard let view, let typed = MarkdownEdits.slash(in: view.string, caret: view.selectedRange().location) else { return }
    slash = nil
    view.edit { _, _ in MarkdownEdit(range: typed.range, replacement: "", selection: NSRange(location: typed.range.location, length: 0)) }
    switch command {
    case .heading: line(.heading)
    case .list: line(.bullet)
    case .checklist: line(.check)
    case .link: link()
    case .divider:
      view.edit { _, s in MarkdownEdit(range: s, replacement: "---\n", selection: NSRange(location: s.location + 4, length: 0)) }
    }
  }
}

/// A plain-text view that grows with its text, so the page around it does the scrolling.
struct LiveTextEditor: NSViewRepresentable {
  @Binding var text: String
  var style = LiveTextStyle()
  var minHeight: CGFloat = 0
  var label = "Text"
  let controller: LiveTextController

  func makeCoordinator() -> Coordinator { Coordinator() }

  @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
    var text: Binding<String>?
    func textDidChange(_ n: Notification) {
      guard let view = n.object as? LiveNSTextView else { return }
      text?.wrappedValue = view.string
    }
  }

  func makeNSView(context: Context) -> LiveNSTextView {
    let view = LiveNSTextView.make(style: style)
    view.delegate = context.coordinator
    view.controller = controller
    controller.view = view
    view.setAccessibilityLabel(label)
    context.coordinator.text = $text
    view.load(text)
    return view
  }

  func updateNSView(_ view: LiveNSTextView, context: Context) {
    context.coordinator.text = $text
    controller.view = view
    if view.look != style { view.look = style }
    // Only a change from outside replaces the text; typing already holds it.
    if view.string != text { view.load(text) }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: LiveNSTextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width.isFinite, width > 1 else { return CGSize(width: 320, height: minHeight) }
    return CGSize(width: width, height: max(minHeight, nsView.height(for: width)))
  }
}

final class LiveNSTextView: NSTextView {
  weak var controller: LiveTextController?
  var look = LiveTextStyle() { didSet { restyle() } }
  private let styler = LiveStyler()
  /// The line being edited; its Markdown markers show (dimmed). Everywhere else they are hidden.
  private var editing: NSRange?
  /// True while the app itself sets the text or the selection (nothing is published then).
  private var loading = false
  private var revealCaret = false

  static func make(style: LiveTextStyle) -> LiveNSTextView {
    let storage = NSTextStorage(), layout = NSLayoutManager()
    let container = NSTextContainer(size: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = false
    storage.addLayoutManager(layout)
    layout.addTextContainer(container)
    let view = LiveNSTextView(frame: .zero, textContainer: container)
    view.ownedStorage = storage
    storage.delegate = view.styler
    layout.delegate = view.styler
    view.isRichText = false
    view.importsGraphics = false
    view.allowsUndo = true
    view.drawsBackground = false
    view.textContainerInset = .zero
    view.isHorizontallyResizable = false
    view.isVerticallyResizable = false
    view.usesFindBar = false
    view.isAutomaticQuoteSubstitutionEnabled = false
    view.isAutomaticDashSubstitutionEnabled = false
    view.isAutomaticTextReplacementEnabled = false
    view.isAutomaticLinkDetectionEnabled = false
    view.isAutomaticDataDetectionEnabled = false
    view.isContinuousSpellCheckingEnabled = true
    view.look = style
    return view
  }
  private var ownedStorage: NSTextStorage?

  // MARK: Text

  func load(_ text: String) {
    loading = true
    editing = nil
    styler.shown = nil
    string = text
    undoManager?.removeAllActions(withTarget: textStorage as Any)
    loading = false
    invalidateIntrinsicContentSize()
  }

  private func restyle() {
    styler.look = look
    insertionPointColor = look.ink
    typingAttributes = styler.base
    guard let storage = textStorage, storage.length > 0 else { return }
    storage.beginEditing()
    storage.edited(.editedCharacters, range: NSRange(location: 0, length: storage.length), changeInLength: 0)
    storage.endEditing()
    invalidateIntrinsicContentSize()
  }

  /// Applies one Markdown edit through the text view's own path, so it is one undo step.
  func edit(_ make: (String, NSRange) -> MarkdownEdit?) {
    guard let e = make(string, selectedRange()) else { return }
    window?.makeFirstResponder(self)
    breakUndoCoalescing()
    guard shouldChangeText(in: e.range, replacementString: e.replacement) else { return }
    textStorage?.replaceCharacters(in: e.range, with: NSAttributedString(string: e.replacement, attributes: styler.base))
    didChangeText()
    breakUndoCoalescing()
    setSelectedRange(e.selection)
    reportSelection()
  }

  override func didChangeText() {
    super.didChangeText()
    typingAttributes = styler.base
    revealCaret = true
    showMarkers()
    invalidateIntrinsicContentSize()
    guard look.markdown, !loading, let controller else { return }
    let next = MarkdownEdits.slash(in: string, caret: selectedRange().location).map {
      LiveTextController.Slash(rect: rect(of: $0.range), query: $0.query)
    }
    if next != controller.slash {
      if next?.query != controller.slash?.query { controller.highlighted = 0 }
      controller.slash = next
      if controller.commands.isEmpty { controller.slash = nil }
    }
  }

  // MARK: Size

  func height(for width: CGFloat) -> CGFloat {
    guard let container = textContainer, let layout = layoutManager else { return 0 }
    if container.size.width != width { container.size = CGSize(width: width, height: .greatestFiniteMagnitude) }
    layout.ensureLayout(for: container)
    let extra = layout.extraLineFragmentTextContainer == nil ? 0 : layout.extraLineFragmentRect.maxY
    return ceil(max(layout.usedRect(for: container).maxY, extra, look.size * 1.3))
  }

  override func setFrameSize(_ size: NSSize) {
    super.setFrameSize(size)
    if let container = textContainer, size.width > 1, container.size.width != size.width {
      container.size = CGSize(width: size.width, height: .greatestFiniteMagnitude)
    }
    // The page grew under the caret: bring it back into view.
    if revealCaret, window?.firstResponder === self {
      revealCaret = false
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.scrollRangeToVisible(self.selectedRange())
      }
    }
  }

  func rect(of range: NSRange) -> CGRect {
    guard let layout = layoutManager, let container = textContainer else { return .zero }
    let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
    return layout.boundingRect(forGlyphRange: glyphs, in: container)
  }

  // MARK: Selection

  override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
    super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
    typingAttributes = styler.base
    if !stillSelecting { showMarkers(); reportSelection() }
  }

  /// Shows the markers on the caret's line and hides them on the line it left. Attributes only: the text never changes.
  func showMarkers(focused: Bool? = nil) {
    guard look.markdown, !loading, let storage = textStorage, storage.editedMask.isEmpty else { return }
    let ns = storage.string as NSString, caret = selectedRange()
    var next: NSRange?
    if focused ?? (window?.firstResponder === self), NSMaxRange(caret) <= ns.length {
      let line = ns.lineRange(for: NSRange(location: caret.location, length: 0))
      if caret.length == 0 || NSMaxRange(caret) <= NSMaxRange(line) { next = line }
    }
    styler.shown = next
    guard next != editing || styler.typed != nil else { return }
    let all = NSRange(location: 0, length: ns.length)
    let stale = [editing, next, styler.typed].compactMap { $0 }.map { NSIntersectionRange($0, all) }.filter { $0.length > 0 }
    editing = next
    styler.typed = nil
    guard !stale.isEmpty else { return }
    storage.beginEditing()
    for range in stale { styler.style(storage, lines: ns.lineRange(for: range)) }
    storage.endEditing()
    for range in stale {
      layoutManager?.invalidateGlyphs(forCharacterRange: range, changeInLength: 0, actualCharacterRange: nil)
      layoutManager?.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
    }
    invalidateIntrinsicContentSize()
    needsDisplay = true
  }

  private func reportSelection() {
    guard look.markdown, !loading, let controller else { return }
    let range = selectedRange()
    let active = window?.firstResponder === self
    let next = range.length > 0 && active ? rect(of: range) : nil
    if controller.selection != next { controller.selection = next }
    if controller.slash != nil, MarkdownEdits.slash(in: string, caret: range.location) == nil { controller.slash = nil }
  }

  override func becomeFirstResponder() -> Bool {
    let ok = super.becomeFirstResponder()
    if ok { DispatchQueue.main.async { [weak self] in self?.showMarkers(); self?.reportSelection() } }
    return ok
  }
  override func resignFirstResponder() -> Bool {
    let ok = super.resignFirstResponder()
    if ok {
      controller?.selection = nil
      controller?.slash = nil
      showMarkers(focused: false)
    }
    return ok
  }

  // MARK: Keys

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
    if look.markdown, flags == .command, window?.firstResponder === self {
      switch event.charactersIgnoringModifiers {
      case "b": controller?.mark("**"); return true
      case "i": controller?.mark("*"); return true
      default: break
      }
    }
    return super.performKeyEquivalent(with: event)
  }

  override func doCommand(by selector: Selector) {
    if let controller, controller.slash != nil {
      let options = controller.commands
      switch selector {
      case #selector(moveDown(_:)): controller.highlighted = (controller.highlighted + 1) % options.count; return
      case #selector(moveUp(_:)): controller.highlighted = (controller.highlighted + options.count - 1) % options.count; return
      case #selector(insertNewline(_:)), #selector(insertTab(_:)): controller.run(options[min(controller.highlighted, options.count - 1)]); return
      case #selector(cancelOperation(_:)): controller.slash = nil; return
      default: break
      }
    }
    if look.markdown, selector == #selector(insertNewline(_:)), MarkdownEdits.newline(in: string, selection: selectedRange()) != nil {
      return edit { MarkdownEdits.newline(in: $0, selection: $1) }
    }
    // Esc closes the sheet or window around the text rather than opening word completion.
    if selector == #selector(cancelOperation(_:)) || selector == #selector(complete(_:)) {
      nextResponder?.doCommand(by: #selector(cancelOperation(_:)))
      return
    }
    super.doCommand(by: selector)
  }

  /// Text from Windows and some web pages breaks lines another way; kept as it came, a whole note counted as one line.
  override func paste(_ sender: Any?) {
    guard let text = NSPasteboard.general.string(forType: .string), text.utf8.contains(13) else { return pasteAsPlainText(sender) }
    insertText(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"), replacementRange: selectedRange())
  }

  // MARK: Mouse

  override func mouseDown(with event: NSEvent) {
    if look.markdown, let layout = layoutManager, let container = textContainer, layout.numberOfGlyphs > 0 {
      let point = convert(event.locationInWindow, from: nil)
      let glyph = layout.glyphIndex(for: point, in: container)
      let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
      let index = layout.characterIndexForGlyph(at: glyph)
      if let storage = textStorage, index < storage.length, line.contains(CGPoint(x: line.midX, y: point.y)) {
        if storage.attribute(.liveMark, at: index, effectiveRange: nil) as? LiveMark == .check(true)
          || storage.attribute(.liveMark, at: index, effectiveRange: nil) as? LiveMark == .check(false),
          let toggled = MarkdownEdits.toggleCheck(in: string, at: index, selection: selectedRange())
        {
          return edit { _, _ in toggled }
        }
        if event.modifierFlags.contains(.command), layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(point),
          let raw = storage.attribute(.liveLink, at: index, effectiveRange: nil) as? String, let url = URL(string: raw),
          ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "")
        {
          NSWorkspace.shared.open(url)
          return
        }
      }
    }
    super.mouseDown(with: event)
  }

  // MARK: Drawn markers

  /// Bullets, boxes and dividers are drawn where their markers stand; the characters stay in the text.
  override func draw(_ dirty: NSRect) {
    super.draw(dirty)
    guard look.markdown, let storage = textStorage, let layout = layoutManager, let container = textContainer, storage.length > 0 else { return }
    let shown = layout.characterRange(forGlyphRange: layout.glyphRange(forBoundingRect: dirty, in: container), actualGlyphRange: nil)
    storage.enumerateAttribute(.liveMark, in: shown) { value, range, _ in
      guard let mark = value as? LiveMark else { return }
      let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: range.location, length: 1), actualCharacterRange: nil)
      guard glyphs.length > 0 else { return }
      let line = layout.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
      let start = layout.boundingRect(forGlyphRange: glyphs, in: container)
      // The middle of a lowercase letter on this line.
      let baseline = line.minY + layout.location(forGlyphAt: glyphs.location).y
      let middle = baseline - look.size * 0.27
      switch mark {
      case .bullet:
        NSColor(Theme.muted).setFill()
        let d = look.size * 0.32
        NSBezierPath(ovalIn: CGRect(x: start.midX - d / 2, y: middle - d / 2, width: d, height: d)).fill()
      case .divider:
        NSColor(Theme.line2).setFill()
        CGRect(x: 0, y: middle.rounded(), width: bounds.width, height: 1).fill()
      case .check(let on):
        let d = look.size * 0.93
        let box = CGRect(x: start.minX + 0.5, y: middle - d / 2, width: d, height: d)
        let path = NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5)
        if on {
          NSColor(Theme.ok).setFill()
          path.fill()
          let tick = NSBezierPath()
          tick.move(to: CGPoint(x: box.minX + d * 0.26, y: box.minY + d * 0.52))
          tick.line(to: CGPoint(x: box.minX + d * 0.43, y: box.minY + d * 0.69))
          tick.line(to: CGPoint(x: box.minX + d * 0.75, y: box.minY + d * 0.33))
          tick.lineWidth = 1.7
          tick.lineCapStyle = .round
          tick.lineJoinStyle = .round
          NSColor(Theme.surface).setStroke()
          tick.stroke()
        } else {
          NSColor(Theme.muted).setStroke()
          path.lineWidth = 1.2
          path.stroke()
        }
      }
    }
  }
}

enum LiveMark: Hashable { case bullet, divider, check(Bool) }

extension NSAttributedString.Key {
  /// A marker the text view draws itself.
  static let liveMark = NSAttributedString.Key("dobear.mark")
  /// Markdown markers off the line being edited: kept in the text, given no glyphs.
  static let liveHidden = NSAttributedString.Key("dobear.hidden")
  static let liveLink = NSAttributedString.Key("dobear.link")
}

/// Styles each edited line. It only ever sets attributes; the characters are never touched.
private final class LiveStyler: NSObject, NSTextStorageDelegate, NSLayoutManagerDelegate {
  var look = LiveTextStyle()
  /// The line whose markers show, and the lines typed into since it was last worked out.
  var shown: NSRange?
  var typed: NSRange?

  private func paragraph(indent: CGFloat = 0, before: CGFloat = 0) -> NSParagraphStyle {
    let p = NSMutableParagraphStyle()
    p.lineSpacing = look.lineSpacing
    p.headIndent = indent
    p.paragraphSpacingBefore = before
    return p
  }
  private var font: NSFont { .systemFont(ofSize: look.size) }
  var base: [NSAttributedString.Key: Any] {
    [.font: font, .foregroundColor: look.ink, .paragraphStyle: paragraph()]
  }

  func textStorage(_ storage: NSTextStorage, willProcessEditing actions: NSTextStorageEditActions, range: NSRange, changeInLength: Int) {
    guard actions.contains(.editedCharacters) else { return }
    let ns = storage.string as NSString
    let lines = ns.lineRange(for: range)
    guard lines.length > 0 else { return }
    // Lines being typed into keep their markers until the caret's new line is known.
    if shown != nil { typed = typed.map { NSUnionRange($0, lines) } ?? lines; shown = lines }
    style(storage, lines: lines)
  }

  /// A hidden marker keeps its characters but takes no space.
  func layoutManager(_ layout: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                     properties: UnsafePointer<NSLayoutManager.GlyphProperty>, characterIndexes: UnsafePointer<Int>,
                     font: NSFont, forGlyphRange range: NSRange) -> Int {
    guard look.markdown, let storage = layout.textStorage else { return 0 }
    var out = Array(UnsafeBufferPointer(start: properties, count: range.length)), changed = false
    for i in 0..<range.length where characterIndexes[i] < storage.length
      && storage.attribute(.liveHidden, at: characterIndexes[i], effectiveRange: nil) != nil {
      out[i] = .null
      changed = true
    }
    guard changed else { return 0 }
    layout.setGlyphs(glyphs, properties: out, characterIndexes: characterIndexes, font: font, forGlyphRange: range)
    return range.length
  }

  func style(_ storage: NSTextStorage, lines: NSRange) {
    let ns = storage.string as NSString
    storage.setAttributes(base, range: lines)
    guard look.markdown else { return }
    let faint = NSColor(Theme.faint), muted = NSColor(Theme.muted)
    for span in MarkdownSpans.parse(ns, in: lines) {
      for m in span.markers where m.length > 0 { storage.addAttribute(.foregroundColor, value: faint, range: m) }
      let c = span.content
      switch span.kind {
      case .heading, .bold, .italic, .code, .link:
        if c.length > 0, shown.map({ NSIntersectionRange($0, ns.lineRange(for: c)).length == 0 }) ?? true {
          for m in span.markers where m.length > 0 { storage.addAttribute(.liveHidden, value: true, range: m) }
        }
      default: break
      }
      switch span.kind {
      case .heading(let level):
        let size = look.size + (level == 1 ? 6 : level == 2 ? 3 : 0.5)
        let line = ns.lineRange(for: c)
        storage.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: .semibold),
                               .paragraphStyle: paragraph(before: line.location == 0 ? 0 : 6)], range: line)
      case .bullet, .number, .check:
        let marker = span.markers[0], line = ns.lineRange(for: marker)
        let text = ns.substring(with: marker)
        func measure(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
        var width = measure(text)
        if case .check(false) = span.kind {
          // "[ ]" is narrower than "[x]": the space after it makes up the difference, so ticking never moves the words.
          let ticked = measure(text.replacingOccurrences(of: "[ ]", with: "[x]"))
          storage.addAttribute(.kern, value: ticked - width, range: NSRange(location: NSMaxRange(marker) - 1, length: 1))
          width = ticked
        }
        storage.addAttribute(.paragraphStyle, value: paragraph(indent: width), range: line)
        // From the dash (after any indent) to the space before the words.
        let lead = ns.substring(with: marker).prefix { $0 == " " || $0 == "\t" }.count
        let drawn = NSRange(location: marker.location + lead, length: marker.length - lead)
        if span.kind == .bullet {
          storage.addAttributes([.liveMark: LiveMark.bullet, .foregroundColor: NSColor.clear], range: drawn)
        } else if case .check(let on) = span.kind {
          storage.addAttributes([.liveMark: LiveMark.check(on), .foregroundColor: NSColor.clear], range: drawn)
          if on, c.length > 0 {
            storage.addAttributes([.foregroundColor: muted, .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: muted], range: c)
          }
        }
      case .divider:
        storage.addAttributes([.liveMark: LiveMark.divider, .foregroundColor: NSColor.clear], range: c)
      case .bold: add(.boldFontMask, storage, c)
      case .italic: add(.italicFontMask, storage, c)
      case .code:
        storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: look.size - 1.5, weight: .regular),
                               .backgroundColor: NSColor(Theme.surface2)], range: c)
      case .link(let url):
        storage.addAttributes([.liveLink: url, .underlineStyle: NSUnderlineStyle.single.rawValue,
                               .underlineColor: faint, .toolTip: "⌘-click to open " + url], range: c)
      }
    }
  }

  private func add(_ trait: NSFontTraitMask, _ storage: NSTextStorage, _ range: NSRange) {
    storage.enumerateAttribute(.font, in: range) { value, r, _ in
      guard let f = value as? NSFont else { return }
      storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: trait), range: r)
    }
  }
}

/// Puts the system overlay scroller on the scroll view around it, so no grey track shows with a mouse plugged in.
struct OverlayScroller: NSViewRepresentable {
  final class Probe: NSView {
    private var observer: NSObjectProtocol?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      apply()
      guard observer == nil else { return }
      observer = NotificationCenter.default.addObserver(forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.apply() }
      }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    func apply() {
      enclosingScrollView?.scrollerStyle = .overlay
      DispatchQueue.main.async { [weak self] in self?.enclosingScrollView?.scrollerStyle = .overlay }
    }
  }
  func makeNSView(context: Context) -> Probe { Probe() }
  func updateNSView(_ view: Probe, context: Context) { view.apply() }
}

extension View {
  /// Use on the content of a `ScrollView`.
  func overlayScroller() -> some View { background(OverlayScroller()) }
}
