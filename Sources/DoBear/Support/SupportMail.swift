import AppKit
import Foundation

/// Feedback goes by email, written and sent by the user. Only the app and macOS versions are filled in.
@MainActor enum SupportMail {
  static let address = "dobearapp@proton.me"
  static var url: URL {
    var c = URLComponents()
    c.scheme = "mailto"; c.path = address
    let os = ProcessInfo.processInfo.operatingSystemVersion
    c.queryItems = [.init(name: "subject", value: "DoBear feedback"),
                    .init(name: "body", value: "\n\n\nDoBear \(ReleaseVersion.label), macOS \(os.majorVersion).\(os.minorVersion)")]
    return c.url!
  }
  static func open() { NSWorkspace.shared.open(url) }
}
