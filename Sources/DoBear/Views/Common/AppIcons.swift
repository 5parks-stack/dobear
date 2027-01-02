import AppKit
import DoBearCore
import SwiftUI
import UniformTypeIdentifiers

/// Real app icons for the blocklist, looked up locally from the bundle id (no network). Cached per id.
@MainActor enum AppIcons {
  private static var cache: [String: NSImage] = [:]
  /// The app's icon from its bundle URL, else the generic app icon.
  static func icon(bundleId: String) -> NSImage {
    if let hit = cache[bundleId] { return hit }
    let image: NSImage
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) {
      image = NSWorkspace.shared.icon(forFile: url.path)
    } else {
      image = generic
    }
    cache[bundleId] = image
    return image
  }
  /// The app's name for a chip: its installed name, else a known or readable one from the identifier.
  /// A name the user typed is shown as it is.
  static func name(_ id: String) -> String {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
      return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }
    return AppNames.fallback(id)
  }
  static var generic: NSImage { NSWorkspace.shared.icon(for: .application) }
}

/// An app's icon by bundle id.
struct AppIconView: View {
  let bundleId: String
  var size: CGFloat = 16
  var body: some View {
    Image(nsImage: AppIcons.icon(bundleId: bundleId)).resizable().interpolation(.high)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

/// Websites get a plain globe (no favicons, no network).
struct SiteIconView: View {
  var size: CGFloat = 16
  var body: some View {
    Image(systemName: "globe").font(.system(size: size * 0.72, weight: .medium)).foregroundStyle(Theme.muted)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

/// A blocklist chip: app icon (or globe for a site) and the name.
struct BlockTargetChip: View {
  let id: String
  let name: String
  let isApp: Bool
  var body: some View {
    HStack(spacing: 6) {
      if isApp { AppIconView(bundleId: id, size: 16) } else { SiteIconView(size: 14) }
      Text(name).lineLimit(1)
    }
    .font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink2)
    .padding(.leading, 6).padding(.trailing, 10)
    .frame(height: 24)
    .background(Theme.surface2, in: Capsule())
  }
}

/// A compact row of app icons (and a globe when sites are blocked), e.g. under a block list's name.
struct BlockIconStrip: View {
  let apps: [String]
  var sites = 0
  var max = 6
  var size: CGFloat = 14
  var body: some View {
    HStack(spacing: 3) {
      ForEach(apps.prefix(max), id: \.self) { AppIconView(bundleId: $0, size: size) }
      if apps.count > max {
        Text("+\(apps.count - max)").font(Theme.Font.micro).foregroundStyle(Theme.muted)
      }
      if sites > 0 { SiteIconView(size: size) }
    }
  }
}
