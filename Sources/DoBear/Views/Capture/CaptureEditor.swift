import DoBearPlanner
import SwiftUI

struct CaptureEditor: NSViewRepresentable {
  @Binding var words: String
  var tokens: [CaptureToken]
  var submit: (Bool) -> Void

  final class Editor: NSTextView {
    var submit: ((Bool) -> Void)?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let window { DispatchQueue.main.async { window.makeFirstResponder(self) } }
    }
    override func keyDown(with event: NSEvent) {
      if [36, 76].contains(event.keyCode), !hasMarkedText(), !event.modifierFlags.contains(.shift) {
        submit?(event.modifierFlags.contains(.option))
      } else {
        super.keyDown(with: event)
      }
    }
  }
  final class Coordinator: NSObject, NSTextViewDelegate {
    var parent: CaptureEditor
    init(_ parent: CaptureEditor) { self.parent = parent }
    func textDidChange(_ notification: Notification) {
      if let view = notification.object as? Editor { parent.words = view.string }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> Editor {
    let editor = Editor()
    editor.drawsBackground = false
    editor.isRichText = false
    editor.font = .systemFont(ofSize: 17)
    editor.textColor = .labelColor
    editor.delegate = context.coordinator
    editor.isVerticallyResizable = true
    editor.textContainer?.widthTracksTextView = true
    editor.setAccessibilityLabel("Capture a task")
    return editor
  }
  func updateNSView(_ editor: Editor, context: Context) {
    context.coordinator.parent = self
    editor.submit = submit
    if editor.string != words { editor.string = words }
    guard !editor.hasMarkedText(), let manager = editor.layoutManager else { return }
    manager.removeTemporaryAttribute(
      .foregroundColor, forCharacterRange: NSRange(location: 0, length: (words as NSString).length))
    for token in tokens {
      manager.addTemporaryAttribute(
        .foregroundColor, value: NSColor.systemTeal, forCharacterRange: token.range)
    }
  }
}
