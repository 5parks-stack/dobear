import XCTest
@testable import DoBearFocus

final class WebsitePolicyTests: XCTestCase {
    func testBridgeJSONThroughExtensionMessages() throws {
        let node = ["/usr/local/bin/node", "/opt/homebrew/bin/node", "/usr/bin/node"].first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let node else { throw XCTSkip("Node is needed for the Chrome worker harness") }
        let policy = BridgePolicy(active: true, locked: false, mode: "soft", domains: ["news.example"], endsAt: nil, unlockedUntil: [:])
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/test-focus-policy.cjs")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: node)
        process.arguments = [script.path]
        process.standardInput = pipe
        try process.run()
        pipe.fileHandleForWriting.write(try policy.json())
        pipe.fileHandleForWriting.closeFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
