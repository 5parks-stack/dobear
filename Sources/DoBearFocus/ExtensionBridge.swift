import Network
import Foundation
import DoBearCore

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data
    enum Invalid: Error { case request }
    static func parse(_ bytes: Data) throws -> Self? {
        guard bytes.count <= 8192 else { throw Invalid.request }
        guard let end = bytes.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let header = String(data: bytes[..<end.lowerBound], encoding: .utf8) else { throw Invalid.request }
        let lines = header.components(separatedBy: "\r\n")
        let request = lines[0].components(separatedBy: " ")
        guard request.count == 3, request[2] == "HTTP/1.1" else { throw Invalid.request }
        var fields: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let separator = line.firstIndex(of: ":") else { throw Invalid.request }
            let key = line[..<separator].lowercased()
            guard fields[key] == nil else { throw Invalid.request }
            fields[key] = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }
        guard fields["transfer-encoding"] == nil, let length = Int(fields["content-length"] ?? "0"), (0...2048).contains(length) else { throw Invalid.request }
        let body = bytes[end.upperBound...]
        guard body.count >= length else { return nil }
        guard body.count == length else { throw Invalid.request }
        return Self(method: request[0], path: request[1], headers: fields, body: Data(body))
    }
}

struct BridgePolicy: Encodable {
    var active: Bool
    var locked: Bool
    var mode: String
    var domains: [String]
    var lockedDomains: [String] = []
    var endsAt: Date?
    var unlockedUntil: [String: Date]
    enum CodingKeys: String, CodingKey { case active, locked, mode, domains, lockedDomains, endsAt, unlockedUntil }
    func encode(to encoder: Encoder) throws {
        var json = encoder.container(keyedBy: CodingKeys.self)
        try json.encode(active, forKey: .active)
        try json.encode(locked, forKey: .locked)
        try json.encode(mode, forKey: .mode)
        try json.encode(domains, forKey: .domains)
        try json.encode(lockedDomains, forKey: .lockedDomains)
        try json.encode(endsAt, forKey: .endsAt)
        try json.encode(unlockedUntil, forKey: .unlockedUntil)
    }
    func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }
}

@MainActor public final class ExtensionBridge {
    public let pairing = BrowserPairing(credential: nil, save: BrowserVault.save)
    private weak var engine: FocusEngine?
    private var listener: NWListener?
    public var onFailure: ((Error) -> Void)?
    init(engine: FocusEngine) { self.engine = engine }
    public func start() throws {
        guard listener == nil else { return }
        pairing.restore()
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 47823)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            if case let .failed(error) = state {
                Task { @MainActor in
                    guard let self, self.listener === listener else { return }
                    self.stop()
                    self.onFailure?(error)
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in
                guard let self else { connection.cancel(); return }
                connection.start(queue: .main)
                DispatchQueue.main.asyncAfter(deadline: .now()+5) { connection.cancel() }
                self.read(connection, Data())
            }
        }
        listener.start(queue: .main)
    }
    public func stop() { listener?.cancel(); listener = nil }
    private func read(_ connection: NWConnection, _ prefix: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8193-prefix.count) { [weak self] chunk, _, complete, error in
            Task { @MainActor in
                guard let self, error == nil, let chunk else { connection.cancel(); return }
                let buffer = prefix + chunk
                do {
                    if let request = try HTTPRequest.parse(buffer) { try self.respond(request, connection) }
                    else if complete { connection.cancel() }
                    else { self.read(connection, buffer) }
                } catch { self.send(connection, 400) }
            }
        }
    }
    private func respond(_ request: HTTPRequest, _ connection: NWConnection) throws {
        guard request.headers["host"] == "127.0.0.1:47823" else { send(connection, 403); return }
        if let response = pairing.authorize(request) {
            send(connection, response.status, response.body)
            return
        }
        guard let engine else { send(connection, 503); return }
        if ["GET", "POST"].contains(request.method), request.path == "/v1/policy" {
            let session = engine.blockingSession
            let focusDomains = session?.blocking == BlockingMode.off ? [] : session?.blockedDomains.compactMap(normalDomain) ?? []
            let taskDomains = engine.taskBlockedDomains
            let policy = BridgePolicy(active: session != nil || !taskDomains.isEmpty, locked: session?.locked ?? false,
                                      mode: focusDomains.isEmpty && !taskDomains.isEmpty ? "hard" : session?.blocking.rawValue ?? "off",
                                      domains: taskDomains.union(focusDomains).sorted(), lockedDomains: taskDomains.sorted(),
                                      endsAt: taskDomains.isEmpty ? engine.endsAt : nil,
                                      unlockedUntil: engine.domainUnlocks.filter { $0.value > Date() })
            send(connection, 200, try policy.json())
        } else if request.method == "POST", ["/v1/unlock","/v1/activity","/v1/blocked"].contains(request.path) {
            guard request.headers["content-type"]?.lowercased().components(separatedBy: ";").first == "application/json",
                  let body = try JSONSerialization.jsonObject(with: request.body) as? [String: String], let raw = body["domain"],
                  raw.isEmpty || normalDomain(raw) != nil else { send(connection, 400); return }
            if request.path == "/v1/unlock" {
                send(connection, engine.unlockDomain(normalDomain(raw) ?? "") ? 200 : 403)
            } else if request.path == "/v1/blocked" {
                engine.blockedSite?()
                send(connection, 200)
            } else { engine.tracker.report(normalDomain(raw)); send(connection, 200) }
        } else { send(connection, 404) }
    }
    private func send(_ connection: NWConnection, _ status: Int, _ data: Data = Data("{}".utf8)) {
        let header = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: application/json\r\nCache-Control: no-store\r\nConnection: close\r\nContent-Length: \(data.count)\r\n\r\n"
        connection.send(content: Data(header.utf8) + data, completion: .contentProcessed { _ in connection.cancel() })
    }
}
