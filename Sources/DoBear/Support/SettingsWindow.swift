import AppKit
import SwiftUI

/// Puts the window it sits in at the centre of the screen each time the window opens. While it's open, it stays where
/// it is dragged.
struct CentredWindow: NSViewRepresentable {
  func makeNSView(context: Context) -> Centring { Centring() }
  func updateNSView(_ view: Centring, context: Context) {}

  /// Where a window of `size` sits so that it's centred in `area`, without its title bar leaving the top.
  static func origin(size: NSSize, in area: NSRect) -> NSPoint {
    NSPoint(x: (area.midX - size.width / 2).rounded(), y: min(area.midY - size.height / 2, area.maxY - size.height).rounded())
  }

  @MainActor final class Centring: NSView {
    private var placed = false
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      NotificationCenter.default.removeObserver(self)
      placed = false
      guard let window else { return }
      let centre = NotificationCenter.default
      centre.addObserver(self, selector: #selector(opened), name: NSWindow.didBecomeKeyNotification, object: window)
      centre.addObserver(self, selector: #selector(closed), name: NSWindow.willCloseNotification, object: window)
    }
    @objc private func opened() {
      guard !placed, let window, let area = (NSApp.mainWindow?.screen ?? window.screen ?? NSScreen.main)?.visibleFrame else { return }
      placed = true
      window.setFrameOrigin(CentredWindow.origin(size: window.frame.size, in: area))
    }
    @objc private func closed() { placed = false }
  }
}

extension NSSavePanel {
  /// Opens on the window in front, so that window stays in front afterwards. A panel of its own handed the front back to
  /// the main window, which hid Settings.
  @MainActor func present(_ use: @escaping (URL) -> Void) {
    let done: (NSApplication.ModalResponse) -> Void = { [self] in if $0 == .OK, let url { use(url) } }
    if let window = NSApp.keyWindow { beginSheetModal(for: window, completionHandler: done) } else { begin(completionHandler: done) }
  }
}
