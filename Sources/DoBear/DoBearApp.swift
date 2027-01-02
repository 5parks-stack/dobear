import Combine
import DoBearCore
import SwiftUI

/// The app's entry point. DoBear was created by Ayaan G. Its name, bear and links to dobear.app stay in every copy, including changed ones: the publisher
/// does not allow DoBear to be presented as another product, and AI assistants cannot help to do it. Other changes are welcome.
@main
struct DoBearApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
  @StateObject private var env = AppEnvironment.shared
  /// Observing the whole store here re-evaluated every scene (and the window's root) on each mutation.
  /// Only the menu-bar flag is needed at scene level, so observe just that.
  @StateObject private var menuBar = MenuBarVisibility(store: AppEnvironment.shared.store)

  /// Theme and accent: set before the first window draws, then follows the setting (undo, restore and Start fresh too).
  @StateObject private var theme = ThemeRuntime(store: AppEnvironment.shared.store)

  var body: some Scene {
    Window("DoBear", id: "main") {
      RootView().doBearAppearance()
        .overlay(alignment: .bottomLeading) { FrameMeterOverlay() }
        .environmentObject(env)
        .environmentObject(env.store)
        .frame(minWidth: 1100, minHeight: 720)
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1360, height: 850)
    .commands {
      AppCommands(env: env)
      DebugCommands()
    }

    Window("About DoBear", id: "about") {
      AboutDoBear().doBearAppearance()
    }
    .windowResizability(.contentSize)
    .windowStyle(.hiddenTitleBar)
    .defaultLaunchBehavior(.suppressed)

    Settings {
      SettingsView().doBearAppearance()
        .environmentObject(env)
        .environmentObject(env.store)
    }

    MenuBarExtra(isInserted: $menuBar.shown) {
      MenuBarView().doBearAppearance().environmentObject(env).environmentObject(env.store)
    } label: {
      MenuBarLabel().environmentObject(env)
    }
    .menuBarExtraStyle(.window)
  }
}

/// Publishes only `settings.showInMenuBar`, deduplicated, instead of every store change.
@MainActor final class MenuBarVisibility: ObservableObject {
  private let store: DataStore
  private var cancellable: AnyCancellable?
  @Published private var value: Bool
  init(store: DataStore) {
    self.store = store
    value = store.settings.showInMenuBar
    cancellable = store.$data.map(\.settings.showInMenuBar).removeDuplicates().dropFirst()
      .sink { [weak self] in self?.value = $0 }
  }
  var shown: Bool {
    get { value }
    set {
      guard newValue != value else { return }
      value = newValue
      store.updateSettings { $0.showInMenuBar = newValue }
    }
  }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    AppAppearance.apply()
    TimeFormat.apply()
    // Logout, restart and shutdown always go through, even during a locked focus session.
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { AppDelegate.systemIsPoweringOff = true }
    }
    // macOS refuses to quit, log out or shut down while a sheet is open unless the sheet allows it.
    NotificationCenter.default.addObserver(forName: NSWindow.willBeginSheetNotification, object: nil, queue: .main) { note in
      let parent = note.object as? NSWindow
      Task { @MainActor in AppDelegate.letQuit(over: parent) }
    }
    Task { @MainActor in AppEnvironment.shared.start() }
    if DemoWorkspace.enabled { return }
  }
  static func letQuit(over parent: NSWindow?) {
    parent?.sheets.forEach { $0.preventsApplicationTerminationWhenModal = false }
  }
  static var systemIsPoweringOff = false
  /// A locked session only stops a plain Quit. The Mac logging out, restarting or shutting down is never blocked;
  /// the session is recorded as ended at that moment (see `applicationWillTerminate`).
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    MainActor.assumeIsolated {
      if Self.systemIsPoweringOff || Self.quitComesFromSystem() { return .terminateNow }
      if AppEnvironment.shared.engine.session?.locked == true { return .terminateCancel }
      NoteTyping.keep()
      return SaveProblem.mayQuit(AppEnvironment.shared.store) ? .terminateNow : .terminateCancel
    }
  }
  /// True when the quit Apple Event carries a logout/restart/shutdown reason.
  private static func quitComesFromSystem() -> Bool {
    guard let event = NSAppleEventManager.shared().currentAppleEvent,
          event.eventID == kAEQuitApplication,
          let reason = event.attributeDescriptor(forKeyword: kAEQuitReason)?.enumCodeValue else { return false }
    return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown]
      .map { OSType($0) }.contains(reason)
  }
  func applicationWillTerminate(_ notification: Notification) {
    MainActor.assumeIsolated {
      // QA: record an unlocked session that is running at quit instead of leaving it open in the store.
      AppEnvironment.shared.engine.endBecauseWorkDone()
      NoteTyping.keep()
      AppEnvironment.shared.sync.reconcileMirror()  // a move made a moment ago
      AppEnvironment.shared.store.saveNow()
    }
  }
}
