import AppKit
import DoBearCore

/// Changes that can't be saved (a full disk, a folder DoBear may not write to) are never lost quietly.
@MainActor enum SaveProblem {
  /// Everything in the planner as one file, wherever the owner picks: another drive when this one is full.
  @discardableResult static func saveCopy(_ store: DataStore) -> Bool {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "DoBear.json"
    panel.message = "Pick another drive if this Mac is full."
    guard panel.runModal() == .OK, let url = panel.url else { return false }
    do {
      try store.exportJSON().write(to: url, options: .atomic)
      return true
    } catch {
      let alert = NSAlert()
      alert.messageText = "Couldn’t save the copy"
      alert.informativeText = error.localizedDescription
      alert.runModal()
      return false
    }
  }

  /// Saves before quitting. When that fails, asks; true = quit.
  static func mayQuit(_ store: DataStore, ask: (String) -> NSApplication.ModalResponse = question,
                      copy: @MainActor (DataStore) -> Bool = { saveCopy($0) }) -> Bool {
    while true {
      store.saveNow()
      guard let problem = store.saveProblem else { return true }
      switch ask(problem) {
      case .alertFirstButtonReturn: return false
      case .alertSecondButtonReturn: if copy(store) { return true }
      default: return true
      }
    }
  }

  private static func question(_ problem: String) -> NSApplication.ModalResponse {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = .critical
    alert.messageText = problem
    alert.informativeText = "If you quit now, you’ll lose your latest changes. Save a copy somewhere else to keep them."
    alert.addButton(withTitle: "Keep DoBear open")
    alert.addButton(withTitle: "Save a copy…")
    alert.addButton(withTitle: "Quit and lose changes").hasDestructiveAction = true
    return alert.runModal()
  }
}
