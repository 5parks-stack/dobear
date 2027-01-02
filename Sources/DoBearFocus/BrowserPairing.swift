import Foundation
import DoBearCore
import Security
import CryptoKit
import LocalAuthentication

struct BrowserCredential: Codable {
    let origin: String?
    let token: String

    init(origin: String?) throws {
        self.origin = origin
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CocoaError(.fileWriteUnknown)
        }
        token = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

struct BrowserVault {
    private static var file: URL {
        ProductMigration.directory.appending(path: "browser-pairing")
    }

    // Once a fallback exists it stays authoritative, even if Keychain later recovers.
    // Never revive an older Keychain credential after a rotation.
    static func load() -> BrowserCredential? {
        let data: Data?
        if FileManager.default.fileExists(atPath: file.path) {
            data = try? Data(contentsOf: file)
        } else {
            data = keychain(nil)
        }
        guard let data, let record = try? JSONDecoder().decode(BrowserCredential.self, from: data),
              record.token.utf8.count == 43 else { return nil }
        return record
    }

    static func save(_ record: BrowserCredential) throws {
        let bytes = try JSONEncoder().encode(record)
        if !FileManager.default.fileExists(atPath: file.path), keychain(bytes) != nil { return }
        try writePrivate(bytes, to: file)
    }

    static func writePrivate(_ bytes: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appending(path: UUID().uuidString)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlink(temp.path) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: bytes)
        try handle.close()
        guard rename(temp.path, url.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func keychain(_ value: Data?) -> Data? {
        var allowed = DarwinBoolean(false)
        guard SecKeychainGetUserInteractionAllowed(&allowed) == errSecSuccess,
              SecKeychainSetUserInteractionAllowed(false) == errSecSuccess else { return nil }
        defer { SecKeychainSetUserInteractionAllowed(allowed.boolValue) }
        let context = LAContext()
        context.interactionNotAllowed = true
        var query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: "DoBear extension pairing",
            kSecAttrAccount: "browser", kSecUseAuthenticationContext: context
        ]
        if let value {
            let attributes = [kSecValueData: value]
            var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecItemNotFound {
                query[kSecValueData] = value
                status = SecItemAdd(query as CFDictionary, nil)
            }
            return status == errSecSuccess ? value : nil
        }
        query[kSecReturnData] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecSuccess { return result as? Data }
        guard status == errSecItemNotFound else { return nil }
        query[kSecAttrService] = ProductMigration.previous + " extension pairing"
        return migratePairing(read: {
            guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
            return result as? Data
        }, save: { keychain($0) != nil }, remove: {
            query.removeValue(forKey: kSecReturnData)
            SecItemDelete(query as CFDictionary)
        })
    }

    static func migratePairing(read: () -> Data?, save: (Data) -> Bool, remove: () -> Void) -> Data? {
        guard let bytes = read(), save(bytes) else { return nil }
        remove()
        return bytes
    }
}

@MainActor public final class BrowserPairing: ObservableObject {
    @Published public private(set) var paired = false
    @Published public private(set) var code: String?
    @Published public private(set) var failed = false
    private var expires = ContinuousClock.now
    private var attempts = 0
    private var credential: BrowserCredential?
    private let save: (BrowserCredential) throws -> Void

    init(credential: BrowserCredential?, save: @escaping (BrowserCredential) throws -> Void) {
        self.credential = credential
        self.save = save
        paired = credential?.origin != nil
    }

    func restore() {
        credential = BrowserVault.load()
        paired = credential?.origin != nil
    }

    public func begin() {
        guard !paired else { return }
        failed = false
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let digits = (0..<8).map { _ in alphabet.randomElement()! }
        code = String(digits.prefix(4)) + "-" + String(digits.suffix(4))
        attempts = 5
        expires = .now + .seconds(120)
        Task { [weak self, expires] in
            try? await Task.sleep(until: expires, clock: .continuous)
            if self?.expires == expires { self?.cancel() }
        }
    }

    public func cancel() { code = nil }

    public func unpair() {
        cancel()
        _ = replace(origin: nil)
    }

    private func replace(origin: String?) -> String? {
        do {
            let next = try BrowserCredential(origin: origin)
            try save(next)
            credential = next
            paired = origin != nil
            failed = false
            return next.token
        } catch {
            failed = true
            return nil
        }
    }

    func authorize(_ request: HTTPRequest, now: ContinuousClock.Instant = .now) -> (status: Int, body: Data)? {
        let denied = (401, Data())
        guard let origin = request.headers["origin"],
              origin.range(of: #"\Achrome-extension://[a-p]{32}\z"#, options: .regularExpression) != nil else { return denied }
        if request.method == "POST", request.path == "/v1/pair" {
            guard let code, now < expires else { cancel(); return denied }
            attempts -= 1
            if attempts == 0 { cancel() }
            guard request.headers["content-type"]?.lowercased().components(separatedBy: ";").first == "application/json",
                  let body = try? JSONDecoder().decode([String: String].self, from: request.body),
                  body["code"] == code else { return denied }
            cancel()
            guard let token = replace(origin: origin),
                  let response = try? JSONEncoder().encode(["token": token]) else { return (503, Data()) }
            return (200, response)
        }
        guard let credential, origin == credential.origin,
              let auth = request.headers["authorization"], auth.hasPrefix("Bearer ") else { return denied }
        // CryptoKit digest equality compares fixed-length bytes in constant time.
        guard SHA256.hash(data: Data(auth.utf8)) == SHA256.hash(data: Data("Bearer \(credential.token)".utf8))
        else { return denied }
        return nil
    }
}
