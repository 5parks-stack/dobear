import XCTest

@testable import DoBearAI

final class ProviderLookupTests: XCTestCase {
  /// A missing tool used to say "zsh stopped before it replied".
  func testAMissingToolSaysItIsNotInstalled() async {
    do {
      _ = try await Runner.binary("dobear-no-such-tool")
      XCTFail("found a tool that doesn't exist")
    } catch {
      XCTAssertTrue(error.localizedDescription.contains("can’t find"), error.localizedDescription)
      XCTAssertFalse(error.localizedDescription.contains("zsh"), error.localizedDescription)
    }
  }
}
