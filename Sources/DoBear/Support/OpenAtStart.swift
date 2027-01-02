import AppKit
import Combine
import DoBearCore
import DoBearFocus
import SwiftUI

/// "Open at start": when a block with files or links begins, open them and say it has started
/// (`FocusPreferences.atTaskStart`).
/// The rules (once per occurrence, only while running with time left, never for deleted or done work, never over
/// another running focus session) live in `OpenAtStartPlan` and are unit-tested there. This class only schedules
/// checks (a one-shot timer at the next start, a 20 s fallback poll, wake and clock changes) and does the opening.
@MainActor
final class OpenAtStart {
  static let shared = OpenAtStart()
  private var poll: Timer?
  private var next: Timer?
  private var observers: [NSObjectProtocol] = []
  private weak var env: AppEnvironment?
  private let ledgerKey = "openAtStart.ledger"
  private let legacyKey = "openAtStart.fired"

  func attach(_ env: AppEnvironment) {
    guard self.env == nil else { return }
    self.env = env
    poll = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { _ in
      Task { @MainActor in OpenAtStart.shared.check() }
    }
    poll?.tolerance = 2
    let run: (Notification) -> Void = { _ in Task { @MainActor in OpenAtStart.shared.check() } }
    let ws = NSWorkspace.shared.notificationCenter
    observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: run))
    observers.append(ws.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: run))
    observers.append(NotificationCenter.default.addObserver(forName: .NSSystemClockDidChange, object: nil, queue: .main, using: run))
    // A session ending may release a block that was held back for it.
    env.engine.ended.receive(on: RunLoop.main).sink { _ in OpenAtStart.shared.check() }.store(in: &env.observers)
    check()
  }

  static func items(for block: Block, store: DataStore) -> [LaunchItem] {
    OpenAtStartPlan.items(for: block, task: store.task(block.taskId))
  }

  private var ledger: OpenAtStartPlan.Ledger {
    get {
      let d = UserDefaults.standard
      var out: OpenAtStartPlan.Ledger = [:]
      if let raw = d.dictionary(forKey: ledgerKey) as? [String: Double] {
        for (k, v) in raw { if let id = UUID(uuidString: k) { out[id] = Date(timeIntervalSince1970: v) } }
      }
      if let legacy = d.dictionary(forKey: legacyKey) as? [String: Double] {
        out.merge(OpenAtStartPlan.migrateLegacy(legacy)) { max($0, $1) }
      }
      return out
    }
    set {
      let kept = OpenAtStartPlan.prune(newValue, now: AppClock.now)
      UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: kept.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) }), forKey: ledgerKey)
      UserDefaults.standard.removeObject(forKey: legacyKey)
    }
  }

  private func ongoing(_ env: AppEnvironment) -> OpenAtStartPlan.Ongoing? {
    env.engine.session.map { .init(blockId: $0.blockId, taskId: $0.taskId) }
  }

  func check() {
    guard let env else { return }
    let now = AppClock.now
    let store = env.store
    var book = ledger
    let launches = OpenAtStartPlan.due(blocks: store.blocks, task: { store.task($0) }, ledger: book, ongoing: ongoing(env), now: now)
    for launch in launches {
      guard let b = store.blocks.first(where: { $0.id == launch.blockId }) else { continue }
      OpenAtStartPlan.record(b, in: &book)
      ledger = book
      perform(launch, block: b, env: env)
    }
    schedule(after: now, ledger: book)
  }

  /// One-shot timer at the next launchable start, so files open on time rather than up to 20 s late.
  private func schedule(after now: Date, ledger book: OpenAtStartPlan.Ledger) {
    next?.invalidate()
    next = nil
    guard let env, let at = OpenAtStartPlan.nextStart(blocks: env.store.blocks, task: { env.store.task($0) }, ledger: book, now: now) else { return }
    let delay = at.timeIntervalSince(now) + 0.25
    guard delay < 20 * 60 else { return }  // The poll covers anything further out (and edits made meanwhile).
    let t = Timer(timeInterval: delay, repeats: false) { _ in Task { @MainActor in OpenAtStart.shared.check() } }
    t.tolerance = 0.25
    RunLoop.main.add(t, forMode: .common)
    next = t
  }

  /// Opens the block's files once (used when focus is started by hand). With `startFocus`, also starts its focus
  /// session with the timer paused if none is running.
  func fire(_ b: Block, env: AppEnvironment, startFocus: Bool) {
    var book = ledger
    guard !OpenAtStartPlan.hasFired(b, ledger: book) else { return }
    let task = env.store.task(b.taskId)
    guard OpenAtStartPlan.isLaunchable(b, task: task),
      let launch = OpenAtStartPlan.decide(b, task: task, ongoing: ongoing(env), wantsFocus: startFocus)
    else { return }
    OpenAtStartPlan.record(b, in: &book)
    ledger = book
    perform(launch, block: b, env: env)
  }

  private func perform(_ launch: OpenAtStartPlan.Launch, block b: Block, env: AppEnvironment) {
    var missing: [String] = []
    if !DeskBear.shared.bring(launch.items) {
      for item in launch.items where !Self.open(item) { missing.append(item.name) }
    }
    if launch.startFocus, env.engine.session == nil {
      if let task = env.store.task(b.taskId), task.startAutomatically == true, task.routine != nil || task.habitId != nil {
        startAutomatically(b, env: env)
      } else {
        switch env.store.settings.focus.atTaskStart {
        case .focus: env.startFocus(block: b, cue: .automatic)
        case .card: if !env.panels.waiting { env.panels.reminder(b) }
        case .nothing: break
        }
      }
    }
    if !missing.isEmpty { env.notice = "Couldn’t open \(missing.joined(separator: ", "))" }
  }

  private func startAutomatically(_ b: Block, env: AppEnvironment) {
    guard env.startSession(for: b) != nil else { return }
    env.briefly("\(b.title) · focus started")
  }

  @discardableResult
  static func open(_ item: LaunchItem) -> Bool {
    if let data = item.bookmark {
      var stale = false
      if let url = try? URL(resolvingBookmarkData: data, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale),
        FileManager.default.fileExists(atPath: url.path)
      {
        return NSWorkspace.shared.open(url)
      }
    }
    // Only the kinds the editor creates (web links and files): a custom scheme in a stored item never launches an app.
    guard let url = URL(string: item.url), ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "")
    else { return false }
    if url.isFileURL && !FileManager.default.fileExists(atPath: url.path) { return false }
    return NSWorkspace.shared.open(url)
  }

  static func item(file url: URL) -> LaunchItem {
    LaunchItem(name: url.lastPathComponent, url: url.absoluteString, bookmark: try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
  }

  static func item(link text: String) -> LaunchItem? {
    var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return nil }
    if !t.contains("://") { t = "https://" + t }
    guard let url = URL(string: t), ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return nil }
    return LaunchItem(name: url.host ?? t, url: url.absoluteString)
  }
}

/// The "Open at start" editor used in the task and block inspectors.
struct OpenAtStartEditor: View {
  @Binding var items: [LaunchItem]
  @State private var link = ""
  @State private var addingLink = false
  @State private var problem: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(items) { item in
        HStack(spacing: 6) {
          Image(systemName: item.bookmark == nil ? "link" : "doc").font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 16)
          Button(item.name) { problem = OpenAtStart.open(item) ? nil : "Couldn’t open \(item.name). It may have been moved or deleted." }.buttonStyle(.plain).font(Theme.Font.ui).foregroundStyle(Theme.ink2)
            .lineLimit(1).truncationMode(.middle).help("Open now")
          Spacer(minLength: 4)
          IconButton("xmark", label: "Remove", size: 20) { items.removeAll { $0.id == item.id } }
        }
      }
      if addingLink {
        HStack(spacing: 6) {
          TextField("Link", text: $link).textFieldStyle(.plain).font(Theme.Font.ui)
            .padding(.horizontal, 8).frame(height: 26)
            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onSubmit(addLink)
          Button("Add", action: addLink).buttonStyle(.ds(.secondary, size: .small))
            .disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
      if let problem { Text(problem).font(Theme.Font.caption).foregroundStyle(Theme.badText).fixedSize(horizontal: false, vertical: true) }
      HStack(spacing: 6) {
        Button("File…") { pickFiles() }.buttonStyle(.ds(.secondary, size: .small))
        Button("Link…") { addingLink.toggle() }.buttonStyle(.ds(.secondary, size: .small))
      }
    }
  }

  private func pickFiles() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.canChooseDirectories = true
    guard panel.runModal() == .OK else { return }
    items += panel.urls.map(OpenAtStart.item(file:))
  }

  private func addLink() {
    guard !link.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    guard let item = OpenAtStart.item(link: link) else { problem = "That isn’t a web address."; return }
    items.append(item)
    problem = nil
    link = ""
    addingLink = false
  }
}
