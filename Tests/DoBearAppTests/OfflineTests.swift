import DoBearCore
import XCTest

@testable import DoBear

@MainActor final class OfflineTests: XCTestCase {
  /// DoBear makes no web requests. The only network code is Coach's local LM Studio client and the Chrome blocker's listener.
  func testNothingElseUsesTheNetwork() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let sources = root.appendingPathComponent("Sources")
    let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var found: Set<String> = [], read = 0
    for case let file as URL in files where file.pathExtension == "swift" {
      read += 1
      let text = try String(contentsOf: file, encoding: .utf8)
      if ["URLSession", "URLRequest", "NWConnection", "NWListener", "WKWebView", "AsyncImage"].contains(where: text.contains) {
        found.insert(file.lastPathComponent)
      }
    }
    XCTAssertGreaterThan(read, 50)
    XCTAssertEqual(found, ["Providers.swift", "ExtensionBridge.swift"])
  }
  func testEveryLinkIsOurs() {
    for link in DoBearLink.allCases {
      XCTAssertEqual(link.url.scheme, "https", link.address)
      let ours = ["https://dobear.app", "https://github.com/5parks-stack/dobear", "https://www.youtube.com/channel/UCj6_ETSflc4pkYG0qPyegQw", "https://www.facebook.com/DoBearApp"]
      XCTAssertTrue(ours.contains(where: link.address.hasPrefix), link.address)
      XCTAssertNil(link.url.query, "a link carries nothing about the person")
    }
  }
  func testHelpIsFoundInSettingsSearch() {
    for (typed, title) in [("update", "Latest version"), ("contact", "Email support"), ("bug", "Report a problem")] {
      XCTAssertTrue(SettingsSearch.matches(typed).contains { $0.title == title && $0.pane == "Help & support" }, typed)
    }
    XCTAssertTrue(SettingsView().panes.contains("Help & support"))
  }
  func testFeedbackMail() {
    let url = SupportMail.url.absoluteString
    XCTAssertTrue(url.hasPrefix("mailto:dobearapp@proton.me?subject=DoBear%20feedback&body="), url)
    XCTAssertFalse(url.contains(NSUserName()))
  }
}
