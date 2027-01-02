import XCTest
@testable import DoBearFocus

@MainActor final class BrowserPairingTests: XCTestCase {
    private let origin = "chrome-extension://" + String(repeating: "a", count: 32)
    private var other: String { "chrome-extension://" + String(repeating: "b", count: 32) }
    private var saved: BrowserCredential?
    private lazy var pairing = BrowserPairing(credential: nil) { [weak self] in self?.saved = $0 }

    private func request(code: String? = nil, token: String? = nil) -> HTTPRequest {
        var headers = ["origin": origin, "content-type": "application/json"]
        if let token { headers["authorization"] = "Bearer " + token }
        return HTTPRequest(method: code == nil ? "GET" : "POST", path: code == nil ? "/v1/policy" : "/v1/pair",
                           headers: headers, body: Data("{\"code\":\"\(code ?? "")\"}".utf8))
    }

    private func connect() throws -> String {
        pairing.begin()
        let exchange = request(code: try XCTUnwrap(pairing.code))
        let response = try XCTUnwrap(pairing.authorize(exchange))
        XCTAssertEqual(response.status, 200)
        let token = try XCTUnwrap(JSONDecoder().decode([String: String].self, from: response.body)["token"])
        XCTAssertTrue(token.range(of: #"^[a-zA-Z0-9_-]{43}$"#, options: .regularExpression) != nil)
        XCTAssertTrue(saved?.token == token)
        XCTAssertEqual(saved?.origin, origin)
        XCTAssertTrue(pairing.paired)
        XCTAssertNil(pairing.code)
        XCTAssertEqual(pairing.authorize(exchange)?.status, 401)
        return token
    }

    func testWrongCodeThenSixthAttemptLockedOut() throws {
        pairing.begin()
        let valid = request(code: try XCTUnwrap(pairing.code))
        for _ in 1...5 { XCTAssertEqual(pairing.authorize(request(code: "wrong"))?.status, 401) }
        XCTAssertNil(pairing.code)
        XCTAssertEqual(pairing.authorize(valid)?.status, 401)
        XCTAssertNil(saved)
    }

    func testExpiredAndCancelled() throws {
        pairing.begin()
        let valid = request(code: try XCTUnwrap(pairing.code))
        XCTAssertEqual(pairing.authorize(valid, now: .now + .seconds(121))?.status, 401)
        pairing.begin()
        let cancelled = request(code: try XCTUnwrap(pairing.code))
        pairing.cancel()
        XCTAssertEqual(pairing.authorize(cancelled)?.status, 401)
    }

    func testPairRequiresExtensionOrigin() throws {
        pairing.begin()
        var exchange = request(code: try XCTUnwrap(pairing.code))
        for value in [nil, "https://example.org", origin + "/", origin + "\n"] {
            exchange.headers["origin"] = value
            XCTAssertEqual(pairing.authorize(exchange)?.status, 401)
        }
        XCTAssertNil(saved)
    }

    func testSingleUseAndAuthenticatedRoutes() throws {
        let token = try connect()
        for path in ["/v1/policy", "/v1/unlock", "/v1/activity"] {
            var valid = request(token: token)
            valid.path = path
            if path != "/v1/policy" { valid.method = "POST" }
            XCTAssertNil(pairing.authorize(valid))
            for (key, value) in [("origin", nil), ("origin", other), ("authorization", nil),
                                 ("authorization", "Bearer " + String(repeating: "!", count: 43))] {
                var invalid = valid
                invalid.headers[key] = value
                let denial = try XCTUnwrap(pairing.authorize(invalid))
                XCTAssertEqual(denial.status, 401)
                XCTAssertTrue(denial.body.isEmpty)
            }
        }
    }

    func testUnpairRotatesAndRejectsOldToken() throws {
        let old = try connect()
        pairing.unpair()
        XCTAssertFalse(pairing.paired)
        XCTAssertNil(saved?.origin)
        XCTAssertTrue(try XCTUnwrap(saved).token != old)
        XCTAssertEqual(pairing.authorize(request(token: old))?.status, 401)
        _ = try connect()
        XCTAssertEqual(pairing.authorize(request(token: old))?.status, 401)
    }

    func testFailedPersistenceDoesNotPair() throws {
        let broken = BrowserPairing(credential: nil) { _ in throw CocoaError(.fileWriteUnknown) }
        broken.begin()
        XCTAssertEqual(broken.authorize(request(code: try XCTUnwrap(broken.code)))?.status, 503)
        XCTAssertTrue(broken.failed)
        XCTAssertFalse(broken.paired)
        XCTAssertNil(broken.code)
    }

    func testFallbackPermissionsAndReplacement() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for value in ["first", "second"] {
            try BrowserVault.writePrivate(Data(value.utf8), to: file)
            XCTAssertEqual(try Data(contentsOf: file), Data(value.utf8))
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        }
    }
}

final class PairingMigrationTests: XCTestCase {
    func testRemoveOnlyAfterSaving() {
        for success in [true, false] {
            var removed = false
            let bytes = Data([123])
            let result = BrowserVault.migratePairing(read: { bytes }, save: { $0 == bytes && success }, remove: { removed = true })
            XCTAssertEqual(removed, success)
            XCTAssertEqual(result, success ? bytes : nil)
        }
    }
}
