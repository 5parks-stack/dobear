import AppKit

/// Settings › General › Appearance: System (default), Light or Dark.
@MainActor enum AppAppearance {
  static let key = "appearance"
  enum Mode: Int, CaseIterable { case system = 0, light = 1, dark = 2
    var label: String { self == .system ? "System" : self == .light ? "Light" : "Dark" }
  }
  static var mode: Mode { Mode(rawValue: UserDefaults.standard.integer(forKey: key)) ?? .system }
  static func apply() {
    switch mode {
    case .system: NSApp.appearance = nil
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    }
  }
}
