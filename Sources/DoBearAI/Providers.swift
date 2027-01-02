import Darwin
import Foundation
import DoBearCore

public protocol SealedProvider: Sendable {
  var kind: AIProviderKind { get }
  func status() async -> ProviderStatus
  func complete(_ request: SealedRequest) async throws -> String
}

enum Runner {
  static func directory() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    return dir
  }
  static func binary(_ name: String) async throws -> URL {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let folders = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
      + [".claude/local", ".npm-global/bin", ".volta/bin", ".bun/bin"].map { "\(home)/\($0)" }
    for path in folders {
      let url = URL(fileURLWithPath: path).appendingPathComponent(name)
      if FileManager.default.isExecutableFile(atPath: url.path) { return url }
    }
    // The lookup itself fails when the tool isn't there, so its own error ("zsh stopped") must not reach the owner.
    let output = (try? await run(
      URL(fileURLWithPath: "/bin/zsh"), ["-lc", "command -v \(name)"], timeout: 5)) ?? ""
    try Task.checkCancellation()
    let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
    guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else {
      throw CoachError.invalid("DoBear can’t find \(ProviderFailure.name(name)) on this Mac. Install it, then try again.")
    }
    return URL(fileURLWithPath: path)
  }

  static func run(
    _ binary: URL, _ args: [String], input: Data = Data(), cwd: URL? = nil,
    timeout: TimeInterval = 240
  ) async throws -> String {
    try Task.checkCancellation()
    let files = try directory()
    defer { try? FileManager.default.removeItem(at: files) }
    let work = files.appendingPathComponent("work")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
    let stdin = files.appendingPathComponent("input")
    let stdout = files.appendingPathComponent("output")
    let stderr = files.appendingPathComponent("error")
    try input.write(to: stdin)
    try Data().write(to: stdout)
    try Data().write(to: stderr)
    let reader = try FileHandle(forReadingFrom: stdin)
    let writer = try FileHandle(forWritingTo: stdout)
    let errors = try FileHandle(forWritingTo: stderr)
    defer {
      try? reader.close()
      try? writer.close()
      try? errors.close()
    }
    let process = Process()
    process.executableURL = binary
    process.arguments = args
    process.currentDirectoryURL = cwd ?? work
    process.environment = [
      "HOME": FileManager.default.homeDirectoryForCurrentUser.path, "USER": NSUserName(),
      "PATH":
        "\(binary.deletingLastPathComponent().path):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin",
    ]
    process.standardInput = reader
    process.standardOutput = writer
    process.standardError = errors
    try process.run()
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(timeout))
    do {
      while process.isRunning {
        if clock.now >= deadline {
          throw CoachError.invalid("\(ProviderFailure.name(binary.lastPathComponent)) took too long to reply. Try again.")
        }
        try await Task.sleep(nanoseconds: 50_000_000)
      }
    } catch {
      if process.isRunning {
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
      }
      throw error
    }
    let err = try String(contentsOf: stderr, encoding: .utf8)
    guard process.terminationStatus == 0 else {
      throw CoachError.invalid(ProviderFailure.text(
        tool: binary.lastPathComponent, output: (try? String(contentsOf: stdout, encoding: .utf8)) ?? "", errors: err))
    }
    return try String(contentsOf: stdout, encoding: .utf8)
      + (args == ["login", "status"] ? err : "")
  }
}

/// One plain sentence from a command-line tool's failure. The tools print banners, settings and warnings around the
/// line that matters, and none of that helps the owner.
enum ProviderFailure {
  static func name(_ tool: String) -> String {
    tool == "claude" ? "Claude Code" : tool == "codex" ? "Codex" : tool == "lms" ? "LM Studio" : tool
  }
  static func text(tool: String, output: String, errors: String) -> String {
    let name = name(tool)
    let fix = "Check it in Terminal, then try again."
    var detail = ""
    if let json = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any], let result = json["result"] as? String {
      detail = result
    } else if let line = errors.split(separator: "\n").last(where: { $0.hasPrefix("ERROR:") || $0.hasPrefix("Error:") }) {
      detail = String(line.drop { $0 != ":" }.dropFirst())
    }
    detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
    let low = (detail.isEmpty ? errors : detail).lowercased()
    if low.contains("usage limit") || low.contains("rate limit") || low.contains("hit your limit") || low.contains("out of extra usage") {
      let when = detail.range(of: #"(try again at|resets?( at)?) [^.\n]{1,40}"#, options: [.regularExpression, .caseInsensitive]).map { String(detail[$0]) }
      let time = when.map { $0.replacingOccurrences(of: #"^(try again at|resets?( at)?) "#, with: "", options: [.regularExpression, .caseInsensitive]) }
      return "\(name) has reached its usage limit." + (time.map { " It resets at \($0)." } ?? " Try again later.")
    }
    if low.contains("not logged in") || low.contains("please run /login") || low.contains("login required") || low.contains("401") || low.contains("unauthorized") {
      return "Sign in to \(name) in Terminal, then try again."
    }
    if low.contains("could not resolve") || low.contains("network") || low.contains("offline") || low.contains("connection") {
      return "\(name) couldn’t connect. Check your internet connection and try again."
    }
    guard !detail.isEmpty else { return "\(name) stopped before it replied. \(fix)" }
    return "\(name): " + String(detail.prefix(200))
  }
}

public struct ClaudeCodeProvider: SealedProvider {
  public let kind: AIProviderKind = .claudeCode
  /// Used for chat while the owner hasn't picked a model. Letters and season plans keep the account's own default.
  static let chatModel = "claude-sonnet-5-6"
  let model: String?
  public init(model: String? = nil) { self.model = model }
  static let arguments = [
    "-p", "--output-format", "json", "--no-session-persistence", "--tools", "",
    "--strict-mcp-config", "--setting-sources", "", "--safe-mode", "--disable-slash-commands",
  ]
  /// Web search is the only tool ever allowed, and only for a message the owner switched it on for.
  static func arguments(web: Bool) -> [String] {
    guard web, let tools = arguments.firstIndex(of: "--tools") else { return arguments }
    var list = arguments
    list[tools + 1] = "WebSearch"
    return list + ["--allowedTools", "WebSearch"]
  }
  public func status() async -> ProviderStatus {
    guard let url = try? await Runner.binary("claude") else {
      return .init(available: false, detail: "Claude Code not installed")
    }
    struct Auth: Decodable {
      let loggedIn: Bool
      let authMethod: String?
    }
    guard let text = try? await Runner.run(url, ["auth", "status", "--json"], timeout: 8),
      let auth = try? JSONDecoder().decode(Auth.self, from: Data(text.utf8))
    else { return .init(available: false, detail: "Installed · check sign-in") }
    let signedIn = auth.loggedIn && auth.authMethod?.lowercased() != "api_key"
    return .init(available: signedIn, detail: signedIn ? "Signed in" : "Sign in with Claude Code")
  }
  public func complete(_ request: SealedRequest) async throws -> String {
    guard request.destination == kind else { throw CoachError.invalid("Destination changed.") }
    // DoBear's own rules, which hold nothing of the owner's, go as the system prompt; everything else goes in private.
    let args = Self.arguments(web: request.web) + ["--system-prompt", request.head ?? ""] + ((model ?? (request.isChat ? Self.chatModel : nil)).map { ["--model", $0] } ?? [])
    let text = try await Runner.run(Runner.binary("claude"), args, input: request.rest)
    struct Response: Decodable {
      let result: String
      let is_error: Bool?
    }
    let response = try JSONDecoder().decode(Response.self, from: Data(text.utf8))
    guard response.is_error != true else {
      throw CoachError.invalid(ProviderFailure.text(tool: "claude", output: text, errors: ""))
    }
    return response.result
  }
}

public struct CodexProvider: SealedProvider {
  public let kind: AIProviderKind = .codex
  public init() {}
  /// "indexed" can search and read pages already in the index, but can't open an address made up on the spot. Codex runs
  /// its search through the code mode host, so that is on for those messages; the read-only sandbox and the rest stay.
  static func arguments(output: URL, web: Bool = false) -> [String] {
    let disabled = [
      "shell_tool", "unified_exec", "apps", "plugins", "hooks", "browser_use", "view_image",
      "image_generation", "multi_agent", "multi_agent_v2", "computer_use", "code_mode_host",
      "memories", "in_app_browser", "in_app_local_automation", "skill_search", "shell_snapshot",
    ]
    return [
      "exec", "--skip-git-repo-check", "--sandbox", "read-only", "--ephemeral", "--color", "never",
      "--ignore-user-config", "--ignore-rules", "-c", "web_search=\"\(web ? "indexed" : "disabled")\"", "-c",
      "project_doc_max_bytes=0", "--enable", "skip_host_skill_discovery", "--enable",
      "omit_skill_descriptions", "-c", "forced_login_method=\"chatgpt\"", "-c", "approval_policy=\"never\"",
    ] + disabled.filter { !web || $0 != "code_mode_host" }.flatMap { ["--disable", $0] } + ["-o", output.path, "-"]
  }
  public func status() async -> ProviderStatus {
    do {
      let text = try await Runner.run(Runner.binary("codex"), ["login", "status"], timeout: 8)
      let ok = text.localizedCaseInsensitiveContains("Logged in using ChatGPT")
      return .init(available: ok, detail: ok ? "Signed in with ChatGPT" : "Sign in with ChatGPT")
    } catch { return .init(available: false, detail: "Check Codex installation and sign-in") }
  }
  public func complete(_ request: SealedRequest) async throws -> String {
    guard request.destination == kind else { throw CoachError.invalid("Destination changed.") }
    let dir = try Runner.directory()
    defer { try? FileManager.default.removeItem(at: dir) }
    let output = dir.appendingPathComponent("reply")
    _ = try await Runner.run(
      Runner.binary("codex"), Self.arguments(output: output, web: request.web), input: request.bytes)
    return try String(contentsOf: output, encoding: .utf8)
  }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

public struct LMStudioProvider: SealedProvider {
  public let kind: AIProviderKind = .lmStudio
  let base: String
  var model: String?
  /// 0.2: measured 2026-11-30 (LocalCoachEval) as steadier than LM Studio's default for the coach's JSON.
  var temperature: Double? = 0.2
  var structured = true
  var reasoning = "none"
  public init(settings: AISettings) {
    base = settings.lmStudioBaseURL
    model = settings.lmStudioModel
  }
  struct HTTPRejection: LocalizedError {
    let status: Int
    let detail: String?

    var errorDescription: String? {
      "LM Studio rejected the request" + (detail.map { ": \($0)" } ?? " (HTTP \(status)).")
    }

    /// Only compatibility errors justify relaxing an option. A timeout or model loading error should surface as-is.
    func rejects(_ parameter: String) -> Bool {
      guard status == 400 || status == 422, let text = detail?.lowercased() else { return false }
      return text.contains(parameter) && ["unsupported", "not supported", "does not support", "unknown", "unrecognized", "not allowed"]
        .contains(where: text.contains)
    }
  }

  private func http(_ path: String, body: [String: Any]? = nil) async throws -> Data {
    guard let url = URL(string: base), ["http", "https"].contains(url.scheme?.lowercased()),
      ["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host?.lowercased()),
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
    else { throw CoachError.invalid("Choose a loopback LM Studio address.") }
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    // Local models can be slow on long prompts: allow up to 10 minutes, and don't time out while the model is still working.
    config.timeoutIntervalForRequest = 600
    config.timeoutIntervalForResource = 600
    let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }
    var req = URLRequest(url: url.appendingPathComponent(path))
    if let body {
      req.httpMethod = "POST"
      req.setValue("application/json", forHTTPHeaderField: "Content-Type")
      req.httpBody = try JSONSerialization.data(withJSONObject: body)
    }
    let (data, response) = try await session.data(for: req)
    guard let status = (response as? HTTPURLResponse)?.statusCode else { throw URLError(.badServerResponse) }
    guard (200..<300).contains(status) else {
      let detail = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
        .flatMap { ($0["error"] as? [String: Any])?["message"] as? String ?? $0["error"] as? String }
      throw HTTPRejection(status: status, detail: detail)
    }
    return data
  }
  public func models() async throws -> [String] {
    struct Model: Decodable { let id: String }
    struct List: Decodable { let data: [Model] }
    return try JSONDecoder().decode(List.self, from: await http("models")).data.map(\.id)
  }
  public func status() async -> ProviderStatus {
    do {
      let names = try await models()
      let ready = model.map(names.contains) ?? !names.isEmpty
      return .init(
        available: ready, detail: ready ? "On-device · ready" : "On-device · choose a loaded model")
    } catch { return .init(available: false, detail: "LM Studio server not running") }
  }
  /// Removes a leading <think>…</think> block some models put in the reply text.
  static func stripThinking(_ text: String) -> String {
    text.replacingOccurrences(of: #"(?s)^\s*<think>.*?</think>"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  public static var canStartServer: Bool { FileManager.default.isExecutableFile(atPath: lms.path) }
  private static var lms: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".lmstudio/bin/lms")
  }
  public static func startServer() async throws {
    _ = try await Runner.run(lms, ["server", "start"])
  }

  /// The setup measured best for the coach on a 16 GB Mac.
  public static let recommendedModel = "google/gemma-4-12b"
  public static let recommendedContext = 21026

  /// Starts the server and loads the recommended model alone (other models are unloaded to keep memory free).
  /// Already loaded: nothing is reloaded. Not downloaded: throws with what to do.
  public static func startRecommended() async throws {
    _ = try await Runner.run(lms, ["server", "start"], timeout: 60)
    let loaded = try await Runner.run(lms, ["ps"], timeout: 30)
    if loaded.contains(recommendedModel) { return }
    let downloaded = try await Runner.run(lms, ["ls"], timeout: 30)
    guard downloaded.contains(recommendedModel) else {
      throw CoachError.invalid("Download \(recommendedModel) in LM Studio first (Discover tab), then try again.")
    }
    _ = try await Runner.run(lms, ["unload", "--all"], timeout: 60)
    _ = try await Runner.run(
      lms, ["load", recommendedModel, "--context-length", "\(recommendedContext)", "--parallel", "4", "-y"], timeout: 240)
  }
  public func complete(_ request: SealedRequest) async throws -> String {
    guard request.destination == kind else { throw CoachError.invalid("Destination changed.") }
    let chosen: String
    if let model {
      chosen = model
    } else if let first = try await models().first {
      chosen = first
    } else {
      throw CoachError.invalid("Load a model in LM Studio.")
    }
    var body: [String: Any] = [
      "model": chosen,
      "messages": [["role": "user", "content": String(decoding: request.bytes, as: UTF8.self)]],
      // Thinking models (Qwen 3.x) otherwise reason for minutes before answering; the coach only needs the JSON.
      // Measured 2026-11-30 on qwen3.5-9b with a 22k-character prompt: 195 s with thinking, 14.5 s without.
      "reasoning_effort": reasoning,
    ]
    if let temperature { body["temperature"] = temperature }
    // Structured output: the server constrains generation to the skill's reply shape.
    if structured, let schemaData = request.responseSchema, let schema = try? JSONSerialization.jsonObject(with: schemaData) {
      body["response_format"] = ["type": "json_schema", "json_schema": ["name": "coach_reply", "strict": true, "schema": schema]]
    }
    let bytes: Data
    do {
      bytes = try await http("chat/completions", body: body)
    } catch let rejection as HTTPRejection {
      if rejection.rejects("reasoning_effort") {
        body["reasoning_effort"] = nil
      } else if body["response_format"] != nil && rejection.rejects("response_format") {
        body["response_format"] = nil
      } else {
        throw rejection
      }
      bytes = try await http("chat/completions", body: body)
    }
    struct Message: Decodable { let content: String }
    struct Choice: Decodable { let message: Message }
    struct Reply: Decodable { let choices: [Choice] }
    guard
      let text = try JSONDecoder().decode(Reply.self, from: bytes).choices.first?.message.content
    else { throw CoachError.invalid("Missing LM Studio reply.") }
    return Self.stripThinking(text)
  }
}
