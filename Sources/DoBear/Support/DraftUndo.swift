import AppKit
import SwiftUI

/// Undo for unsaved forms (New task, New event). A form's pickers and toggles register each change on the
/// window's undo manager, the same one text fields use, so ⌘Z steps back through typing and field changes in
/// the order they happened. Nothing here touches saved data; that is `DataStore.undo()`.
@MainActor enum DraftUndo {
  /// Forms currently open. While one is open, ⌘Z never reaches saved data.
  static var openForms = 0

  /// Handles Undo/Redo for text being edited or an open form. Returns false when saved data should be undone instead.
  static func send(undo: Bool) -> Bool {
    let editing = (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true
    guard editing || openForms > 0 else { return false }
    let manager = (NSApp.keyWindow?.firstResponder as? NSResponder)?.undoManager ?? NSApp.keyWindow?.undoManager
    if let m = manager, undo ? m.canUndo : m.canRedo {
      undo ? m.undo() : m.redo()
    } else {
      NSSound.beep()
    }
    return true
  }
}

private final class DraftUndoBox: ObservableObject {
  var restoring = false
  var armed = false
  weak var manager: UndoManager?
}

private struct UndoableDraft<Value: Equatable>: ViewModifier {
  @Binding var value: Value
  let name: String
  @StateObject private var box = DraftUndoBox()

  func body(content: Content) -> some View {
    content
      .onChange(of: value) { old, _ in
        if box.restoring { box.restoring = false; return }
        // Values the form fills in as it opens are its starting point, not edits.
        guard box.armed, let m = NSApp.keyWindow?.undoManager else { return }
        box.manager = m
        register(old, on: m)
      }
      .onAppear {
        DraftUndo.openForms += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { box.armed = true }
      }
      .onDisappear {
        DraftUndo.openForms = max(0, DraftUndo.openForms - 1)
        box.manager?.removeAllActions(withTarget: box)
      }
  }

  /// Registers "put `old` back"; running it registers the reverse, which the undo manager keeps as Redo.
  private func register(_ old: Value, on m: UndoManager) {
    let binding = $value
    let box = box
    m.registerUndo(withTarget: box) { b in
      let current = binding.wrappedValue
      guard current != old else { return }
      b.restoring = true
      binding.wrappedValue = old
      Self.reregister(current, binding: binding, box: b, on: m, name: name)
    }
    m.setActionName(name)
  }

  private static func reregister(_ old: Value, binding: Binding<Value>, box: DraftUndoBox, on m: UndoManager, name: String) {
    m.registerUndo(withTarget: box) { b in
      let current = binding.wrappedValue
      guard current != old else { return }
      b.restoring = true
      binding.wrappedValue = old
      reregister(current, binding: binding, box: b, on: m, name: name)
    }
    m.setActionName(name)
  }
}

private struct DraftForm: ViewModifier {
  let on: Bool
  func body(content: Content) -> some View {
    content
      .onAppear { if on { DraftUndo.openForms += 1 } }
      .onDisappear { if on { DraftUndo.openForms = max(0, DraftUndo.openForms - 1) } }
  }
}

extension View {
  /// A form that saves only at the end: while it is open ⌘Z undoes typing in it, never saved data behind it.
  func draftForm(_ on: Bool = true) -> some View { modifier(DraftForm(on: on)) }
  /// Makes changes to an unsaved form field undoable with ⌘Z. Use for pickers, toggles and steppers;
  /// text fields already have their own undo.
  func undoableDraft<Value: Equatable>(_ value: Binding<Value>, _ name: String) -> some View {
    modifier(UndoableDraft(value: value, name: name))
  }
}
