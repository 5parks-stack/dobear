import AppKit
import DoBearCore
import ImageIO
import QuartzCore
import SwiftUI
import os

/// Round 6 performance instrumentation.
/// - `Perf.measure` wraps body-heavy computations in `os_signpost` intervals (Instruments ▸ Points of Interest,
///   subsystem `app.dobear.mac`, category `PointsOfInterest`). Cost when not recording is a branch on `isEnabled`.
/// - `FrameMeter` is the debug-only frame-time overlay (Debug ▸ Show Frame Meter).
enum Perf {
  static let signposter = OSSignposter(subsystem: Log.subsystem, category: .pointsOfInterest)

  @inline(__always)
  static func measure<T>(_ name: StaticString, _ work: () throws -> T) rethrows -> T {
    guard signposter.isEnabled else { return try work() }
    let state = signposter.beginInterval(name)
    defer { signposter.endInterval(name, state) }
    return try work()
  }
}

// MARK: - Image cache

/// Decoded, downsampled thumbnails keyed by file URL. Journal attachments were re-decoded at full size from
/// disk on every body pass of the editor.
enum ImageCache {
  private static let cache: NSCache<NSURL, NSImage> = { let c = NSCache<NSURL, NSImage>(); c.countLimit = 200; return c }()
  static func thumbnail(_ url: URL, maxPixel: Int) -> NSImage? {
    if let hit = cache.object(forKey: url as NSURL) { return hit }
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
      let cg = CGImageSourceCreateThumbnailAtIndex(
        src, 0,
        [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
         kCGImageSourceThumbnailMaxPixelSize: maxPixel] as CFDictionary)
    else { return nil }
    let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    cache.setObject(img, forKey: url as NSURL)
    return img
  }
}

// MARK: - Frame meter (debug)

/// Measures display-link frame intervals. Uses `NSView.displayLink(target:selector:)` (macOS 14+), so it
/// follows the window's screen and ProMotion refresh rate.
@MainActor final class FrameMeter: ObservableObject {
  static let shared = FrameMeter()
  @AppStorage("debug.frameMeter") var enabled = false { willSet { objectWillChange.send() } }
  @Published private(set) var lastMs: Double = 0
  @Published private(set) var worstMs: Double = 0
  @Published private(set) var dropped = 0
  @Published private(set) var targetHz: Double = 60
  private var previous: CFTimeInterval?
  private var windowWorst: Double = 0
  private var windowStart: CFTimeInterval = 0

  func tick(_ link: CADisplayLink) {
    let now = link.timestamp
    let budget = max(1 / 240, link.targetTimestamp - link.timestamp)
    defer { previous = now }
    guard let previous else { windowStart = now; return }
    let dt = now - previous
    // A frame "drops" when the interval spans more than ~1.5 refresh periods.
    if dt > budget * 1.5 { dropped += Int((dt / budget).rounded()) - 1 }
    windowWorst = max(windowWorst, dt)
    // Publish twice a second so the meter itself doesn't cost frames.
    if now - windowStart >= 0.5 {
      lastMs = dt * 1000
      worstMs = windowWorst * 1000
      targetHz = (1 / budget).rounded()
      windowWorst = 0
      windowStart = now
    }
  }
  func reset() { dropped = 0; worstMs = 0; previous = nil }
}

/// Hosts the display link; lives only while the overlay is shown.
private struct DisplayLinkHost: NSViewRepresentable {
  final class LinkView: NSView {
    private var link: CADisplayLink?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      link?.invalidate()
      link = nil
      guard window != nil else { return }
      let l = displayLink(target: self, selector: #selector(step(_:)))
      l.add(to: .main, forMode: .common)
      link = l
    }
    @objc private func step(_ link: CADisplayLink) { MainActor.assumeIsolated { FrameMeter.shared.tick(link) } }
    override func removeFromSuperview() { link?.invalidate(); link = nil; super.removeFromSuperview() }
  }
  func makeNSView(context: Context) -> LinkView { LinkView() }
  func updateNSView(_ nsView: LinkView, context: Context) {}
}

struct FrameMeterOverlay: View {
  @ObservedObject var meter = FrameMeter.shared
  var body: some View {
    if meter.enabled {
      VStack(alignment: .trailing, spacing: 1) {
        Text(String(format: "%.1f ms · %.0f Hz", meter.lastMs, meter.targetHz))
        Text(String(format: "worst %.1f ms", meter.worstMs))
        Text("dropped \(meter.dropped)").foregroundStyle(meter.dropped > 0 ? .orange : .green)
      }
      .font(.system(size: 10, weight: .medium).monospacedDigit())
      .foregroundStyle(.white)
      .padding(6)
      .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
      .background(DisplayLinkHost().frame(width: 1, height: 1))
      .onTapGesture { meter.reset() }
      .padding(8)
      .allowsHitTesting(true)
    }
  }
}

/// Debug menu (debug builds only).
struct DebugCommands: Commands {
  @ObservedObject var meter = FrameMeter.shared
  var body: some Commands {
    #if DEBUG
      CommandMenu("Debug") {
        Toggle("Show Frame Meter", isOn: $meter.enabled).keyboardShortcut("f", modifiers: [.command, .option, .control])
        Button("Reset Frame Meter") { meter.reset() }
      }
    #endif
  }
}
