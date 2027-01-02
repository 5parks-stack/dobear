import Foundation
import DoBearCore

/// Column packing for overlapping calendar items (deterministic, no learning).
public enum DayLayout {
  public struct Item: Hashable, Sendable {
    public var id: String
    public var start: Date
    public var end: Date
    public init(id: String, start: Date, end: Date) { self.id = id; self.start = start; self.end = end }
  }
  /// Column and column count of the overlap cluster an item belongs to.
  public struct Slot: Hashable, Sendable {
    public var column: Int
    public var columns: Int
    public init(column: Int, columns: Int) { self.column = column; self.columns = columns }
  }

  /// Greedy interval-graph colouring per overlap cluster. Items sorted by start, longest first.
  public static func pack(_ items: [Item]) -> [String: Slot] {
    let sorted = items.sorted { ($0.start, $1.end, $0.id) < ($1.start, $0.end, $1.id) }
    var result: [String: Slot] = [:]
    var cluster: [(String, Int)] = []
    var columnEnds: [Date] = []
    var clusterEnd = Date.distantPast
    func flush() {
      for (id, col) in cluster { result[id] = Slot(column: col, columns: max(1, columnEnds.count)) }
      cluster = []
      columnEnds = []
    }
    for item in sorted {
      if item.start >= clusterEnd { flush(); clusterEnd = .distantPast }
      let col: Int
      if let free = columnEnds.firstIndex(where: { $0 <= item.start }) {
        columnEnds[free] = item.end
        col = free
      } else {
        columnEnds.append(item.end)
        col = columnEnds.count - 1
      }
      cluster.append((item.id, col))
      clusterEnd = max(clusterEnd, item.end)
    }
    flush()
    return result
  }

  /// How many columns fit at `minWidth`; items in later columns go to a "+N" overflow.
  public static func visibleColumns(total: Int, width: Double, minWidth: Double) -> Int {
    guard total > 1, minWidth > 0 else { return max(1, total) }
    return max(1, min(total, Int(width / minWidth)))
  }

  /// Round the change, preserving off-grid durations even when the pointer barely moves.
  public static func resizedEnd(start: Date, end: Date, deltaMinutes: Double, precise: Bool) -> Date {
    let change = snap(minutes: deltaMinutes, step: precise ? 1 : 5)
    return max(min(end, start.addingTimeInterval(300)), end.addingTimeInterval(Double(change) * 60))
  }

  /// Snap a minute offset to 15-minute steps.
  public static func snap(minutes: Double, step: Double = 15) -> Int { Int((minutes / step).rounded() * step) }
}

/// Credits a completed task's planned time as focus when no focus session was recorded for it.
public enum FocusCredit {
  public static func hasSession(taskId: UUID?, blockId: UUID?, sessions: [FocusSession]) -> Bool {
    sessions.contains { s in
      !s.isDeleted && ((blockId != nil && s.blockId == blockId) || (taskId != nil && s.taskId == taskId))
    }
  }

  /// A `credited` session ending at `completedAt` covering `minutes`, or nil if focus was already recorded.
  public static func session(
    title: String, taskId: UUID?, blockId: UUID?, goalId: UUID?, minutes: Int, completedAt: Date,
    sessions: [FocusSession]
  ) -> FocusSession? {
    guard minutes > 0, !hasSession(taskId: taskId, blockId: blockId, sessions: sessions) else { return nil }
    let start = completedAt.addingTimeInterval(-Double(minutes) * 60)
    var s = FocusSession(
      title: title, blockId: blockId, taskId: taskId, goalId: goalId, start: start, plannedMinutes: minutes,
      blocking: .off, now: completedAt)
    s.end = completedAt
    s.credited = true
    return s
  }
}
