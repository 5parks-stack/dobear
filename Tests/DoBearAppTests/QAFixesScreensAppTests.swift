import DoBearCore
import XCTest

@testable import DoBear

final class QAFixesScreensAppTests: XCTestCase {
  @MainActor func testSidebarCountsFollowStoreAtSameRevision() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for count in [2, 0, 1] {
      let store = DataStore(fileURL: folder.appendingPathComponent("\(count).json"), buildTag: nil)
      let env = AppEnvironment(store: store)
      store.mutate(undoable: false) { data in
        data.tasks = (0..<count).map { TaskItem(title: "Task \($0)", dueDate: .distantPast) }
      }
      XCTAssertEqual(SearchData.count("is:overdue", env: env), count)
      XCTAssertEqual(SearchData.items(env).filter { $0.kind == .task }.count, count)
    }
  }

  /// Item 40: current models are on offer, and an older saved choice is neither lost nor changed.
  func testClaudeModels() {
    XCTAssertEqual(ProviderModels.claude(current: nil).map(\.id), [nil, "claude-opus-5-6", "claude-sonnet-5-6"])
    XCTAssertEqual(ProviderModels.claude(current: "claude-opus-5-6").count, 3)
    XCTAssertEqual(ProviderModels.claude(current: "claude-opus-5-5").last, .init(id: "claude-opus-5-5", name: "Opus 5.5"))
  }

  /// Only the focus widget moves with the mouse. On a card with a menu, the drag took over the click: the card moved and
  /// the menu didn't open.
  @MainActor func testOnlyTheFocusWidgetCanBeDragged() {
    XCTAssertTrue(FocusPanels.draggable("widget"))
    for key in ["start", "block-end", "goal-task", "reminder", "result", "capture", "shield"] {
      XCTAssertFalse(FocusPanels.draggable(key), key)
    }
    let panel = FloatingFocusPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    XCTAssertFalse(panel.draggable)
    XCTAssertTrue(panel.canBecomeKey, "Menus on a card need a panel that can become key")
  }
}
