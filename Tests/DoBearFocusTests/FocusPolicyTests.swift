import XCTest
import DoBearCore
@testable import DoBearFocus

final class FocusPolicyTests: XCTestCase {
    func testIncrementalHTTP() throws {
        let prefix = Data("POST /v1/unlock HTTP/1.1\r\nHost: 127.0.0.1:47823\r\nContent-Length: 2\r\n\r\n".utf8)
        XCTAssertNil(try HTTPRequest.parse(prefix))
        let parsed = try XCTUnwrap(HTTPRequest.parse(prefix + Data("{}".utf8)))
        XCTAssertEqual(parsed.path, "/v1/unlock")
        XCTAssertEqual(parsed.body, Data("{}".utf8))
        XCTAssertThrowsError(try HTTPRequest.parse(prefix + Data("{}x".utf8)))
        XCTAssertThrowsError(try HTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: a\r\nHOST: b\r\n\r\n".utf8)))
        XCTAssertThrowsError(try HTTPRequest.parse(Data(repeating: 32, count: 8193)))
    }

    func testPolicyWireDates() throws {
        let date = Date(timeIntervalSince1970: 0)
        let policy = BridgePolicy(active: true, locked: false, mode: "soft", domains: ["example.net"], endsAt: date, unlockedUntil: ["example.net": date])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: policy.json()) as? [String: Any])
        XCTAssertEqual(json["active"] as? Bool, true)
        XCTAssertEqual(json["mode"] as? String, "soft")
        XCTAssertEqual(json["endsAt"] as? String, "1970-01-01T00:00:00Z")
        XCTAssertEqual(json["unlockedUntil"] as? [String: String], ["example.net":"1970-01-01T00:00:00Z"])
    }

    func testTargetAvailabilityForDemoAndRegularApp() {
        var p = BlockPreset(name: "Local")
        XCTAssertFalse(p.hasTargets(excluding: "self", sitesEnabled: true))
        p.apps = ["self"]
        XCTAssertFalse(p.hasTargets(excluding: "self", sitesEnabled: true))
        p.domains = ["example.org"]
        XCTAssertFalse(p.hasTargets(excluding: "self", sitesEnabled: false))
        XCTAssertTrue(p.hasTargets(excluding: "self", sitesEnabled: true))
        p.apps = ["other"]
        XCTAssertTrue(p.hasTargets(excluding: "self", sitesEnabled: false))
    }

    func testBlockingAndExpiry() {
        let now = Date()
        var session = FocusSession(title: "Draft", plannedMinutes: 30, blockedApps: ["app"])
        XCTAssertEqual(decision(session, id: "other", until: nil, now: now), .allow)
        XCTAssertEqual(decision(session, id: "app", until: now, now: now), .shield)
        XCTAssertEqual(decision(session, id: "app", until: now.addingTimeInterval(1), now: now), .allow)
        session.locked = true
        XCTAssertEqual(decision(session, id: "app", until: .distantFuture, now: now), .shield)
        session.blocking = .hard
        XCTAssertEqual(decision(session, id: "app", until: .distantFuture, now: now), .hide)
        session.blocking = .off
        XCTAssertEqual(decision(session, id: "app", until: nil, now: now), .allow)
    }

    @MainActor func testActivityPrecedence() {
        let settings = FocusPreferences(onPlanApps: ["editor"], privateApps: ["vault"])
        let value = FocusSession(title: "", plannedMinutes: 20, blockedApps: ["game"], blockedDomains: ["example.org"])
        func category(_ id: String, _ host: String? = nil, _ idle: Bool = false) -> ActivityCategory {
            ActivityTracker.category(id, domain: host, idle: idle, session: value, preferences: settings)
        }
        XCTAssertEqual(category("vault", "example.org", true), .privateApp)
        XCTAssertEqual(category("game", nil, true), .idle)
        XCTAssertEqual(category("game"), .offPlan)
        XCTAssertEqual(category("browser", "news.example.org"), .offPlan)
        XCTAssertEqual(category("browser", "notexample.org"), .neutral)
        XCTAssertEqual(category("editor"), .onPlan)
        XCTAssertNil(normalDomain("example.org/private?data"))
    }
}
