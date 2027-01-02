import DoBearCore
import DoBearPlanner
import XCTest
@testable import DoBear

/// Many edits of every kind, then Command-Z all the way back and Redo all the way forward: each press is one action,
/// and every state on the way is the one the user saw.
@MainActor final class UndoHistoryTests: XCTestCase {
  private struct Dice {
    var state: UInt64
    mutating func next(_ n: Int) -> Int {
      state ^= state << 13; state ^= state >> 7; state ^= state << 17
      return Int(state % UInt64(max(1, n)))
    }
    mutating func pick<T>(_ a: [T]) -> T? { a.isEmpty ? nil : a[next(a.count)] }
  }
  private var folder: URL!
  private var env: AppEnvironment!
  private var store: DataStore { env.store }
  private let start = AppCalendar.current.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 10))!

  private func open() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    AppClock.override = start
    env = AppEnvironment(store: DataStore(fileURL: folder.appendingPathComponent("store.json"), buildTag: nil))
    env.calendarService = nil
    env.remindersService = nil
    env.sync.notesService = nil
    let day = AppCalendar.current.startOfDay(for: start)
    let season = Season(title: "Winter", start: day, end: day.addingTimeInterval(84 * 86400))
    let goals = (0..<3).map { Goal(seasonId: season.id, title: "Goal \($0)", colorIndex: $0) }
    let marks = goals.flatMap { g in (0..<2).map { Milestone(goalId: g.id, title: "Step \($0) of \(g.title)", order: $0) } }
    let tasks = (0..<14).map { i -> TaskItem in
      var t = TaskItem(title: "Task \(i)", goalId: i % 4 == 3 ? nil : goals[i % 3].id, milestoneId: i % 4 == 3 ? nil : marks[(i % 3) * 2 + i % 2].id,
                       estimateMinutes: 60, now: start)
      if i % 3 == 0 { t.subtasks = (0..<3).map { Subtask(title: "Part \($0)", estimateMinutes: 20) } }
      return t
    }
    let blocks = tasks.prefix(9).enumerated().map { i, t in
      let s = day.addingTimeInterval(Double(9 + i % 3 * 2) * 3600 + Double(i / 3) * 86400)
      return Block(title: t.title, taskId: t.id, goalId: t.goalId, start: s, end: s.addingTimeInterval(3600))
    }
    store.mutate(undoable: false) { d in
      d.seasons = [season]; d.goals = goals; d.milestones = marks; d.tasks = tasks; d.blocks = blocks
      d.habits = [Habit(title: "Read", schedule: .daily, now: start)]
    }
  }

  override func tearDown() async throws {
    AppClock.override = nil
    env?.store.saveNow()
    env = nil
    if let folder { try? FileManager.default.removeItem(at: folder) }
  }

  /// Everything the user can see, by id. Times of the last edit don't count.
  private func picture() throws -> [String: String] {
    let encoder = JSONEncoder()
    let top = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(store.data)) as? [String: Any])
    var out: [String: String] = [:]
    for (name, value) in top where name != "settings" {
      guard let list = value as? [[String: Any]] else { continue }
      for var item in list {
        // A record taken back by undo may be gone or kept as deleted: the user sees the same.
        if item["deletedAt"] != nil && !(item["deletedAt"] is NSNull) { continue }
        item["updatedAt"] = nil
        let text = String(decoding: try JSONSerialization.data(withJSONObject: item, options: .sortedKeys), as: UTF8.self)
        out[name + " " + (item["id"] as? String ?? text)] = text
      }
    }
    return out
  }
  private func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.002)) }

  private func edit(_ r: inout Dice, _ n: Int) -> String {
    let tasks = store.tasks.filter { $0.habitId == nil }, blocks = store.blocks
    switch r.next(28) {
    case 0: if var t = r.pick(tasks) { t.title += " \(n)"; store.upsert(t, in: \.tasks); return "rename" }
    case 1: if var t = r.pick(tasks) { t.tags = ["tag\(n)"]; store.upsert(t, in: \.tasks); return "retag" }
    case 2: if var t = r.pick(tasks) { t.goalId = r.pick(store.goals.filter { $0.id != t.goalId })?.id; t.milestoneId = nil; store.upsert(t, in: \.tasks); return "change goal" }
    case 3: if let t = r.pick(tasks) { Actions.toggle(t, store: store); return "tick task" }
    case 4: if let b = r.pick(blocks) { Actions.setDone(b.completedAt == nil, block: b, env: env); return "tick block" }
    case 5: if let t = r.pick(tasks.filter { !$0.subtasks.isEmpty }), let p = r.pick(t.subtasks) { Actions.setPartDone(!p.isDone, taskId: t.id, partId: p.id, store: store); return "tick part" }
    case 6: if let t = r.pick(tasks.filter { !$0.subtasks.isEmpty }), let p = r.pick(t.subtasks) { TaskFlow.makeTask(fromPart: p.id, taskId: t.id, store: store, env: env); return "part into task" }
    case 7: if let t = r.pick(tasks) { store.delete(t.id, in: \.tasks); return "delete task" }
    case 8, 9: if let b = r.pick(blocks) {
      var m = b; m.start = b.start.addingTimeInterval(Double([-3, -1, 1, 2, 5][r.next(5)]) * 1800); m.end = m.start.addingTimeInterval(b.duration)
      env.apply(.move, before: b, after: m, reason: "Move"); return "drag"
    }
    case 10: if let b = r.pick(blocks) { var m = b; m.end = b.start.addingTimeInterval(Double(1 + r.next(6)) * 900); if m.end != b.end { env.apply(.edit, before: b, after: m, reason: "Resize") }; return "resize" }
    case 11: if let b = r.pick(blocks) { var c = b; c.id = UUID(); c.completedAt = nil; c.start = b.start.addingTimeInterval(7200); c.end = c.start.addingTimeInterval(b.duration); env.apply(.add, before: nil, after: c, reason: "Duplicate"); return "duplicate" }
    case 12: if let m = r.pick(store.milestones) { Actions.setMilestone(m, done: !m.isDone, store: store); return "tick milestone" }
    case 13: if let g = r.pick(store.goals) { Actions.setGoal(g, done: g.completedAt == nil, store: store); return "finish goal" }
    case 14: if let b = r.pick(blocks) { BlockActions.unschedule(b, env: env); return "unschedule" }
    case 15: if let t = r.pick(tasks.filter { TaskParts.allocatedMinutes($0) == nil }) { TaskFlow.setProgress([nil, 0.25, 0.5, 0.75][r.next(4)], task: t, store: store); return "progress" }
    case 16: if var t = r.pick(tasks) { t.subtasks.append(Subtask(title: "New \(n)", estimateMinutes: 15)); store.upsert(t, in: \.tasks); return "add part" }
    case 17: if let h = store.habits.first { Actions.toggleHabitToday(h, env: env); return "tick habit" }
    case 18: if let m = r.pick(store.milestones) { store.delete(m.id, in: \.milestones); return "delete milestone" }
    case 19, 20: env.present(r.next(2) == 0 ? env.planner.plan(.week(start), .pick) : env.replanDayPlan())
      if let p = store.pendingChangeSet { env.accept(p, kept: true); return "keep plan" }
    case 21: if let g = r.pick(store.goals) { store.delete(g.id, in: \.goals); return "delete goal" }
    case 22: if let s = store.data.seasons.last {
      let cal = AppCalendar.current, days = 1 + r.next(9)
      var set = ChangeSet(source: .user, title: "Season", ops: [])
      set.edits = [s.edit(start: cal.date(byAdding: .day, value: days, to: s.start)!, end: cal.date(byAdding: .day, value: days, to: s.end)!, moveWork: true)]
      env.accept(set, kept: true); return "move season"
    }
    case 23: let list = TaskList(name: "List \(n)"); let id = r.pick(tasks)?.id
      store.mutate { d in d.taskLists = (d.taskLists ?? []) + [list]; if let i = d.tasks.firstIndex(where: { $0.id == id }) { d.tasks[i].listId = list.id } }; return "new list"
    case 24: if let l = r.pick(store.data.taskLists ?? []) { TaskLists.delete(l.id, store: store); return "delete list" }
    case 25: store.upsert(Note(text: "Note \(n)", taskId: r.pick(tasks)?.id), in: \.noteList); return "note"
    case 26: env.present(env.planner.rest(day: start.addingTimeInterval(Double(1 + r.next(4)) * 86400)))
      if let p = store.pendingChangeSet { env.accept(p, kept: true); return "rest day" }
    default: store.upsert(TaskItem(title: "New \(n)", estimateMinutes: 30, now: start), in: \.tasks); return "add task"
    }
    return "nothing"
  }

  func testThirtyEditsUndoneAndRedone() throws {
    let runs = Int(ProcessInfo.processInfo.environment["DOBEAR_UNDO_RUNS"] ?? "") ?? 12
    let first = Int(ProcessInfo.processInfo.environment["DOBEAR_UNDO_FIRST"] ?? "") ?? 1
    for seed in first..<(first + runs) {
      try open()
      var dice = Dice(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 | 1)
      var seen = [try picture()], story: [String] = []
      for n in 0..<30 {
        turn()
        var steps = 0
        let watch = store.userChanges.sink { _ in steps += 1 }
        let what = edit(&dice, n)
        turn()
        watch.cancel()
        let now = try picture()
        if now != seen.last { seen.append(now); story.append(what) }
        else if steps > 0 { XCTFail("seed \(seed): \(what) changed nothing, but Undo has a step for it"); return }
      }
      func check(_ i: Int, _ way: String) throws -> Bool {
        let now = try picture()
        guard now != seen[i] else { return true }
        let keys = Set(now.keys).union(seen[i].keys).filter { now[$0] != seen[i][$0] }.sorted()
        XCTFail("seed \(seed) \(way) to \(i) (after \(i == 0 ? "start" : story[i - 1]), next \(i < story.count ? story[i] : "-")): "
          + keys.prefix(2).map { "\($0): now \(now[$0] ?? "gone"), was \(seen[i][$0] ?? "gone")" }.joined(separator: " | "))
        return false
      }
      for i in stride(from: seen.count - 2, through: 0, by: -1) { store.undo(); turn(); guard try check(i, "undo") else { return } }
      for i in 1..<seen.count { store.redo(); turn(); guard try check(i, "redo") else { return } }
      try? FileManager.default.removeItem(at: folder)
    }
  }
}
