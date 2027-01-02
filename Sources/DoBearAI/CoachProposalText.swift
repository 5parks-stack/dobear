import Foundation
import DoBearCore

/// Plain-language text for a coach proposal: what each change does and why, with the changes that most need the
/// owner's judgement first. Pure, so the card and the review sheet read the same and it can be tested.
public enum CoachProposalText {
  public enum Item: Equatable, Sendable {
    case block(ChangeOp)
    case edit(EditOp)
    public var id: UUID {
      switch self {
      case .block(let op): op.id
      case .edit(let e): e.id
      }
    }
  }

  // MARK: Estimates

  /// Minutes in an estimate's display text ("45 min", "1 h 30 min").
  static func minutes(in text: String) -> Int? {
    let t = text.lowercased()
    var total = 0, found = false
    let parts = t.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
    for (i, word) in parts.enumerated() {
      guard let n = Int(word), i + 1 < parts.count else { continue }
      let unit = parts[i + 1]
      if unit.hasPrefix("h") { total += n * 60; found = true } else if unit.hasPrefix("m") { total += n; found = true }
    }
    if !found, let n = Int(t.trimmingCharacters(in: .whitespaces)) { return n }
    return found ? total : nil
  }

  /// Signed change in minutes for an estimate edit: negative when the task gets shorter.
  public static func estimateDelta(_ e: EditOp) -> Int? {
    guard e.kind == .estimate, let before = minutes(in: e.before) else { return nil }
    guard let after = e.minutes ?? minutes(in: e.after) else { return nil }
    return after - before
  }

  public static func isReduction(_ e: EditOp) -> Bool { (estimateDelta(e) ?? 0) < 0 }

  // MARK: Whole plan

  /// The tasks, blocks and milestones a plan touches.
  public static func targets(_ plan: ChangeSet) -> Set<UUID> {
    Set(plan.ops.flatMap { [$0.before?.id, $0.after?.id, $0.before?.taskId, $0.after?.taskId] }.compactMap { $0 }
      + (plan.edits ?? []).flatMap { [$0.taskId, $0.milestoneId, $0.parts?.first?.id] }.compactMap { $0 })
  }

  /// One short line per change: "move Essay to Thu 24 Dec 09:00–10:30".
  public static func lines(_ plan: ChangeSet) -> [String] {
    func when(_ b: Block) -> String { TimeFormat.day(b.start) + " " + TimeFormat.range(b.start, b.end) }
    return plan.ops.map { op -> String in
      if let pin = op.pinsOnly, let b = op.after { return (pin ? "pin " : "unpin ") + b.title + " " + when(b) }
      switch op.kind {
      case .add: return "book " + (op.after.map { $0.title + " " + when($0) + ($0.isPinned ? ", pinned" : "") } ?? "")
      case .remove: return "take " + (op.before.map { $0.title + " " + when($0) } ?? "") + " off the calendar"
      case .move, .edit: return "move " + (op.before.map { $0.title + " from " + when($0) } ?? "") + (op.after.map { " to " + when($0) } ?? "")
      }
    } + (plan.edits ?? []).map { "\($0.kind.label.lowercased()) \($0.subject): \($0.before) → \($0.after)" }
  }

  /// The booking each change makes, by change id.
  public static func bookings(_ plan: ChangeSet) -> [UUID: Block] {
    Dictionary(plan.ops.compactMap { op in op.after.map { (op.id, $0) } }
      + (plan.edits ?? []).compactMap { e in e.block.map { (e.id, $0) } }, uniquingKeysWith: { a, _ in a })
  }

  /// What came of a proposal the owner kept, whole or in part, and where its bookings are now.
  public static func outcome(lines: [String], changes: [UUID], bookings: [UUID: Block], kept: [UUID]?, blocks: [Block]) -> String {
    guard let kept, changes.count == lines.count else { return "The owner kept this, so it is done." }
    let done = Set(kept), rows = Array(zip(changes, lines))
    let left = rows.filter { !done.contains($0.0) }
    if left.count == rows.count { return "The owner did not keep this, so nothing changed." }
    var out = left.isEmpty ? "The owner kept this, so it is done."
      : "The owner kept only: " + rows.filter { done.contains($0.0) }.map(\.1).joined(separator: "; ")
        + ". Left out: " + left.map(\.1).joined(separator: "; ") + "."
    let live = Dictionary(blocks.filter { !$0.isDeleted }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let moved = changes.compactMap { id -> String? in
      guard done.contains(id), let was = bookings[id] else { return nil }
      guard let now = live[was.id] else { return "\(was.title) has no booking from this" }
      return now.start == was.start && now.end == was.end ? nil
        : "\(was.title) is at \(TimeFormat.day(now.start)) \(TimeFormat.range(now.start, now.end))"
    }
    if !moved.isEmpty { out += " Now: " + moved.joined(separator: "; ") + "." }
    return out
  }

  /// What starts ticked in the review. A new estimate the owner didn't ask for waits for a tick of its own, unless it
  /// is all there is to review.
  public static func defaultSelection(_ plan: ChangeSet) -> Set<UUID> {
    let edits = plan.edits ?? []
    let all = Set(plan.ops.map(\.id) + edits.map(\.id))
    guard plan.source == .ai else { return all }
    let rest = all.subtracting(edits.filter { $0.kind == .estimate && $0.requested != true }.map(\.id))
    return rest.isEmpty ? all : rest
  }

  // MARK: What changes

  /// The before → after line for an edit.
  public static func change(_ e: EditOp) -> String { [.create, .addMilestone, .addArea].contains(e.kind) ? e.after : "\(e.before) → \(e.after)" }

  // MARK: Why

  /// The supplied reason, or nothing: a stock line would fit any change. A shorter estimate still asks for a check.
  public static func reason(_ e: EditOp) -> String? {
    let given = e.reason.trimmingCharacters(in: .whitespacesAndNewlines)
    if !given.isEmpty { return given }
    return isReduction(e) ? "Check that \(e.after) is enough time." : nil
  }

  public static func reason(_ op: ChangeOp) -> String? {
    let given = op.reason.trimmingCharacters(in: .whitespacesAndNewlines)
    return given.isEmpty ? nil : given
  }

  // MARK: Parts of one piece of work

  /// The parts proposed together with `item`, when it is the first of them in the review.
  public static func parts(from item: Item, in plan: ChangeSet) -> [EditOp]? {
    guard case .edit(let e) = item, let group = e.group else { return nil }
    let all = (plan.edits ?? []).filter { $0.group == group }
    return all.first?.id == e.id ? all : nil
  }

  /// "4 parts, 4 h 15 min, #fiscal-policy", then whether a task on the list makes way for them.
  public static func partsLine(_ parts: [EditOp]) -> String {
    let tasks = parts.compactMap(\.parts?.first)
    let line = (["\(parts.count) parts", TimeFormat.duration(minutes: tasks.reduce(0) { $0 + $1.estimateMinutes })]
      + (tasks.first?.tags ?? []).map { "#" + $0 }).joined(separator: ", ")
    return line + (parts.first?.taskId == nil ? "" : ". Replaces the task on your list.")
  }

  // MARK: Order

  /// Rank 0 needs the most judgement: removing or shortening work, then dates and splits, then other edits,
  /// then moves, then new blocks. Stable within a rank, so the coach's own order is kept.
  static func rank(_ item: Item) -> Int {
    switch item {
    case .block(let op):
      switch op.kind {
      case .remove: return 0
      case .edit: return 3
      case .move: return 4
      case .add: return 5
      }
    case .edit(let e):
      if isReduction(e) { return 0 }
      switch e.kind {
      case .drop: return 0
      case .due, .milestoneDue, .split, .restDay, .waiting: return 1
      case .create: return 5
      default: return 2
      }
    }
  }

  public static func ordered(_ plan: ChangeSet) -> [Item] {
    let items = plan.ops.map(Item.block) + (plan.edits ?? []).map(Item.edit)
    return items.enumerated().sorted { a, b in
      let (ra, rb) = (rank(a.element), rank(b.element))
      return ra != rb ? ra < rb : a.offset < b.offset
    }.map(\.element)
  }
}
