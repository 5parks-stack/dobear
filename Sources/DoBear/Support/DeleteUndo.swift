import DoBearCore
import SwiftUI

/// "Task deleted · Undo": a short toast after a delete. Undo clears that record's tombstone, so it works even
/// after other edits (⌘Z would undo the latest edit instead).
@MainActor final class DeleteUndo: ObservableObject {
  static let shared = DeleteUndo()
  struct Item: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let restore: () -> Void
    static func == (a: Item, b: Item) -> Bool { a.id == b.id }
  }
  @Published private(set) var item: Item?
  private var hide: DispatchWorkItem?

  func show(_ text: String, restore: @escaping () -> Void) {
    let next = Item(text: text, restore: restore)
    item = next
    hide?.cancel()
    let work = DispatchWorkItem { [weak self] in if self?.item?.id == next.id { self?.item = nil } }
    hide = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
  }
  func undo() {
    item?.restore()
    item = nil
  }
  func dismiss() { item = nil }
}

extension DataStore {
  /// Deletes (tombstones) a record and offers Undo in a toast. `what` names it: "Task", "Note".
  func trash<T: Record>(_ id: UUID, in keyPath: WritableKeyPath<AppData, [T]>, what: String) {
    delete(id, in: keyPath)
    DeleteUndo.shared.show("\(what) deleted") { [weak self] in self?.restore(id, in: keyPath) }
  }
  /// Clears a tombstone (one undo step).
  func restore<T: Record>(_ id: UUID, in keyPath: WritableKeyPath<AppData, [T]>) {
    mutate { d in
      if let i = d[keyPath: keyPath].firstIndex(where: { $0.id == id }), d[keyPath: keyPath][i].deletedAt != nil {
        d[keyPath: keyPath][i].deletedAt = nil
        d[keyPath: keyPath][i].updatedAt = Date()
      }
    }
  }
}

/// The delete toast, bottom right. Apply once per window root.
struct DeleteUndoToast: View {
  @ObservedObject var center = DeleteUndo.shared
  var body: some View {
    Group {
      if let item = center.item {
        Toast(text: item.text, symbol: "trash") {
          Button("Undo") { center.undo() }
          Button("Dismiss") { center.dismiss() }
        }
        .id(item.id)
      }
    }
    .animation(DS.animation(Theme.Motion.surface), value: center.item)
  }
}
