import Foundation
import DoBearCore

/// Settings › Data › "Tidy task titles…": deterministic, no AI. Long titles (more than `minWords - 1` words) become a
/// short name (via `TaskText.split`), the original sentence moves into notes, and a stated duration sets the estimate.
public enum TaskTitleTidy {
  public static let maxWords = 8

  public struct Change: Equatable, Identifiable, Sendable {
    public var id: UUID
    public var oldTitle: String, newTitle: String
    public var oldNotes: String, newNotes: String
    public var oldEstimate: Int, newEstimate: Int
  }

  public static func wordCount(_ s: String) -> Int { s.split(whereSeparator: \.isWhitespace).count }

  /// The proposed changes for live tasks whose titles are longer than `maxWords` words.
  public static func changes(_ tasks: [TaskItem]) -> [Change] {
    tasks.compactMap { t in
      guard t.deletedAt == nil, wordCount(t.title) > maxWords else { return nil }
      let notes = t.notes.trimmingCharacters(in: .whitespacesAndNewlines)
      let split = TaskText.split(t.title, note: notes)
      guard split.title != t.title, !split.title.isEmpty else { return nil }
      let est = TaskText.minutes(in: t.title) ?? t.estimateMinutes
      return Change(id: t.id, oldTitle: t.title, newTitle: split.title, oldNotes: t.notes, newNotes: split.note,
                    oldEstimate: t.estimateMinutes, newEstimate: est)
    }
  }

  /// Applies the changes to tasks and to the titles of their linked blocks that still carry the old title.
  public static func apply(_ changes: [Change], to data: inout AppData, now: Date = Date()) {
    swap(changes, in: &data, now: now, forward: true)
  }

  /// Reverts changes, but only on tasks whose title is still the tidied one (later edits are kept).
  public static func revert(_ changes: [Change], in data: inout AppData, now: Date = Date()) {
    swap(changes, in: &data, now: now, forward: false)
  }

  private static func swap(_ changes: [Change], in data: inout AppData, now: Date, forward: Bool) {
    let byId = Dictionary(changes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var renamed: [UUID: (from: String, to: String)] = [:]
    for i in data.tasks.indices {
      guard let c = byId[data.tasks[i].id] else { continue }
      let (fromT, toT) = forward ? (c.oldTitle, c.newTitle) : (c.newTitle, c.oldTitle)
      guard data.tasks[i].title == fromT else { continue }
      data.tasks[i].title = toT
      data.tasks[i].notes = forward ? c.newNotes : c.oldNotes
      data.tasks[i].estimateMinutes = forward ? c.newEstimate : c.oldEstimate
      data.tasks[i].updatedAt = now
      renamed[c.id] = (fromT, toT)
    }
    for i in data.blocks.indices {
      guard let tid = data.blocks[i].taskId, let r = renamed[tid], data.blocks[i].title == r.from else { continue }
      data.blocks[i].title = r.to
      data.blocks[i].updatedAt = now
    }
  }
}
