import Foundation
import DoBearCore
import DoBearPlanner

/// Validates the optional `edits` array of an edit-capable skill (`CoachSkill.edits`).
/// Every row names only refs the gateway sent. A row that is unknown, private, past or out of bounds is left out with
/// its reason (`Output.refused`); the good rows still count.
/// Labels-only: renames and splits are ignored (the coach can't see the titles).
enum EditValidator {
  static let fields: Set<String> = [
    "op", "task", "milestone", "goal", "list", "title", "minutes", "due", "energy", "waitingOn", "until",
    "into", "parts", "start", "end", "day", "weight", "reason", "block", "note", "percent", "item", "tag",
    "rule", "text", "from", "to", "days", "off", "ref", "fixed", "replaces",
  ]

  struct Output {
    var edits: [EditOp] = []
    /// Protected windows, as block adds reviewed with the other ops.
    var protects: [ChangeOp] = []
    /// Rows that can't be used, with the title to show the owner.
    var refused: [(title: String, why: CoachRefusal)] = []
    /// What DoBear adds to the message, such as a part that found no time.
    var notes: [String] = []
    /// Work a catch-up couldn't place before its due date.
    var notPlaced: [UUID]?
  }

  /// "2026-12-24T18:00", the owner's own time, as the chat's data writes it.
  static func localTime(_ s: String) -> Date? {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = AppCalendar.current.timeZone; f.isLenient = false
    for format in ["yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss"] { f.dateFormat = format; if let d = f.date(from: s) { return d } }
    return nil
  }

  /// Blocks the reply takes off the calendar, so other changes in it may use their time.
  static func removedBlocks(_ rows: [[String: Any]], preview p: GatewayPreview) -> Set<UUID> {
    let removals = rows.filter { $0["op"] as? String == "unschedule" }
    guard !removals.isEmpty, let checked = try? validate(removals, preview: p, ops: []) else { return [] }
    return Set(checked.protects.compactMap { $0.before?.id })
  }

  private static func consistentRefs(_ row: [String: Any], preview p: GatewayPreview) -> Bool {
    guard let task = row["task"] as? String, let block = row["block"] as? String else { return true }
    guard let t = p.editTasks[task] else { return false }
    return p.blockRefs[block]?.taskId == t.id
  }

  private static func blocks(for row: [String: Any], preview p: GatewayPreview) -> [Block] {
    guard consistentRefs(row, preview: p) else { return [] }
    if let ref = row["block"] as? String { return p.blockRefs[ref].map { [$0] } ?? [] }
    guard let task = (row["task"] as? String).flatMap({ p.editTasks[$0] }) else { return [] }
    return p.blocks.filter { !$0.isDeleted && $0.taskId == task.id && $0.completedAt == nil && $0.end > p.now }
  }

  static func validate(_ rows: [[String: Any]], preview p: GatewayPreview, ops: [ChangeOp]) throws -> Output {
    // New milestones and areas join as they come, so later rows in the reply can use them.
    var p = p
    let bad = CoachRefusal.malformed
    let cal = AppCalendar.current
    let today = cal.startOfDay(for: p.now)
    let show = p.displayText
    let iso = ISO8601DateFormatter()
    let dayFormat = DateFormatter()
    dayFormat.locale = Locale(identifier: "en_US_POSIX")
    dayFormat.dateFormat = "yyyy-MM-dd"
    func text(_ d: Date?) -> String { d.map { TimeFormat.weekdayDate($0) } ?? "None" }

    var out = Output()
    var reopened = Set<UUID>()
    var touched = Set<String>()
    var waitingNow = Set<UUID>()
    var restDays = p.planner.restDays ?? []
    var claimed = ops.compactMap(\.after).map { DateInterval(start: $0.start, end: $0.end) }
    var vacated = Set(ops.compactMap { $0.before?.id })
    let named = OwnerWords.lengths(in: p.words)
    var weights: [UUID: Double] = [:]
    var catchUp = false
    let eligibility = TaskRules.Eligibility(
      tasks: p.allTasks, blocks: p.blocks, goals: p.windowGoals, milestones: p.windowMilestones, now: p.now, leavePastEventsAlone: p.planner.leavePastEventsAlone)

    func date(_ value: Any?) throws -> Date? {
      guard let value, !(value is NSNull) else { return nil }
      guard let s = value as? String else { throw bad }
      if let d = iso.date(from: s) { return d }
      if let d = dayFormat.date(from: s) ?? localTime(s) { return d }
      throw bad
    }
    func string(_ row: [String: Any], _ key: String) throws -> String {
      guard let s = (row[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { throw bad }
      return s
    }
    func int(_ value: Any?) -> Int? {
      if let n = value as? NSNumber, n.doubleValue == n.doubleValue.rounded() { return n.intValue }
      return nil
    }
    func weight(_ value: Any?) throws -> Double {
      guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
            (0...100).contains(n.doubleValue) else { throw bad }
      return n.doubleValue
    }
    func shortTitle(_ s: String) throws -> String {
      let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !s.isEmpty, s.count <= 60, s.split(separator: " ").count <= 8 else { throw bad }
      return s
    }

    /// Pins or unpins a booking, without moving it.
    func pin(_ row: [String: Any], reason: String) throws -> ChangeOp {
      guard let fixed = row["fixed"] as? Bool, let block = blocks(for: row, preview: p).first, !block.kind.isReservation else { throw bad }
      guard !OwnerWords.refusesPin(fixed, p.words) else { throw CoachRefusal("the owner said not to \(fixed ? "pin" : "unpin") it", owner: "you said not to") }
      guard block.completedAt == nil, block.end > p.now else { throw CoachRefusal("that booking is over", owner: "it’s already over") }
      guard block.isPinned != fixed else {
        throw CoachRefusal("it is already \(fixed ? "pinned" : "unpinned")", owner: "it’s already \(fixed ? "pinned" : "unpinned")")
      }
      guard !ops.contains(where: { $0.before?.id == block.id }), touched.insert("block\(block.id)").inserted else {
        throw CoachRefusal("that booking also moves in this reply; put \"fixed\" on that op instead", owner: "it was changed twice")
      }
      var after = block
      after.isPinned = fixed
      return ChangeOp(kind: .edit, before: block, after: after, reason: reason)
    }

    /// Clear of everything, and inside one offered free window unless the owner named that start time.
    func open(_ start: Date, _ end: Date, title: String = "", fixed: Bool? = nil) throws {
      guard start >= p.now.addingTimeInterval(-300) else { throw CoachRefusal.past }
      let hits: (DateInterval) -> Bool = { $0.start < end && $0.end > start }
      guard !p.occupied.contains(where: hits), !claimed.contains(where: hits),
        !p.blocks.contains(where: { !$0.isDeleted && !vacated.contains($0.id) && $0.start < end && $0.end > start })
      else { throw CoachRefusal.taken }
      if p.foundOnline(start, title: title) { return }
      if fixed == true, p.settled(start, title: title) { return }
      if p.askedForTime(start, title: title), !restDays.contains(cal.startOfDay(for: start)) { return }
      guard !restDays.contains(cal.startOfDay(for: start)) else {
        throw CoachRefusal("that day is a rest day", owner: "that’s a rest day")
      }
      guard p.freeWindows.contains(where: { $0.start <= start && end <= $0.end }) else {
        throw CoachRefusal("it isn't inside one freeWindows entry", owner: "it doesn’t fit your free time")
      }
    }

    /// Protected window for a goal or milestone, in free time.
    func protect(_ row: [String: Any], reason: String) throws -> ChangeOp {
      guard let start = try date(row["start"]), let end = try date(row["end"]), row["task"] == nil, row["list"] == nil
      else { throw CoachRefusal("protect needs start, end and one goal or milestone ref, not a task", owner: "it needs a goal or milestone") }
      let minutes = end.timeIntervalSince(start) / 60
      guard (15...240).contains(minutes) else {
        throw CoachRefusal("protected time must be 15 to 240 minutes", owner: "protected time runs from 15 min to 4 h")
      }
      try open(start, end)
      let span = DateInterval(start: start, end: end)
      var block = Block(title: "Protected", kind: .protected, start: start, end: end)
      if let ref = row["milestone"] as? String {
        guard row["goal"] == nil || row["goal"] is NSNull, let m = p.editMilestones[ref], !m.isDone,
          let g = p.windowGoals.first(where: { $0.id == m.goalId }), !g.isCompleted
        else { throw bad }
        block.protectedMilestoneId = m.id
        block.goalId = m.goalId
      } else if let ref = row["goal"] as? String {
        guard let id = p.goalIDs[ref], ref.hasPrefix("g"), let g = p.windowGoals.first(where: { $0.id == id }),
          !g.isCompleted
        else { throw bad }
        block.protectedGoalId = g.id
        block.goalId = g.id
      } else {
        throw bad
      }
      block.title = ProtectedWindows.label(block, goals: p.windowGoals, milestones: p.windowMilestones, tasks: [])
      claimed.append(span)
      return ChangeOp(kind: .add, before: nil, after: block, reason: reason)
    }

    /// A new task, with its first block when the owner gave a time.
    func create(_ row: [String: Any], reason: String) throws -> EditOp {
      let title = try string(row, "title")
      guard title.count <= 120 else { throw CoachRefusal("the title is too long", owner: "the title is too long") }
      if (p.allTasks + out.edits.flatMap { $0.parts ?? [] }).contains(where: { !$0.isDeleted && !$0.isDone && $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }) {
        throw CoachRefusal("a task with that title is already on the list; use it instead", owner: "it’s already on your list")
      }
      let start = try date(row["start"])
      var minutes = int(row["minutes"])
      if minutes == nil, let start, let end = try date(row["end"]) { minutes = Int(end.timeIntervalSince(start) / 60) }
      let length = minutes ?? 30
      guard (5...600).contains(length) else { throw bad }
      let due = try date(row["due"])
      if let due, due < today { throw CoachRefusal.past }
      var m: Milestone?, g: Goal?
      if let ref = row["milestone"] as? String {
        guard let found = p.editMilestones[ref] else { throw bad }
        m = found
        g = p.windowGoals.first { $0.id == found.goalId }
      } else if let ref = row["goal"] as? String {
        guard ref.hasPrefix("g"), let id = p.goalIDs[ref] else { throw bad }
        g = p.windowGoals.first { $0.id == id }
      }
      var task = TaskItem(title: title, goalId: g?.id, milestoneId: m?.id, notes: String((row["note"] as? String ?? "").prefix(500)),
        estimateMinutes: length, dueDate: due)
      if let ref = row["list"] as? String {
        guard let id = p.editLists[ref] else { throw bad }
        task.listId = id
      }
      var edit = EditOp(kind: .create, subject: title, before: "New", after: TimeFormat.duration(minutes: length), reason: reason)
      if let start {
        let end = start.addingTimeInterval(Double(length) * 60)
        do {
          if try p.checkDeadline(due, start: start, end: end) { edit.reason += ". This will be late." }
        } catch let refusal as CoachRefusal {
          // Keep the new task itself even if its proposed time misses the deadline.
          edit.parts = [task]
          edit.after += ", no time yet"
          edit.reason = "That time is after its due date."
          out.refused.append((title + " booking", refusal))
          return edit
        }
        let fixed = row["fixed"] as? Bool
        try open(start, end, title: title, fixed: fixed)
        claimed.append(DateInterval(start: start, end: end))
        edit.block = Block(title: title, taskId: task.id, goalId: g?.id, start: start, end: end)
        edit.after += ", " + TimeFormat.day(start) + " " + TimeFormat.range(start, end)
        if p.skill == .coachChat, p.pins(fixed, at: start, title: title) {
          edit.block?.isPinned = true
          edit.after += ", pinned"
        }
      } else if let due {
        edit.after += ", due " + text(due)
      }
      edit.parts = [task]
      return edit
    }

    func sameName(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
    func newTitle(_ row: [String: Any]) throws -> String {
      let title = show(try string(row, "title")).split(whereSeparator: \.isNewline).joined(separator: " ")
      guard title.count <= 80 else { throw CoachRefusal("the title is too long", owner: "the title is too long") }
      return title
    }
    func replaced(_ row: [String: Any], by title: String) -> String? {
      (row["replaces"] as? String).map(show).flatMap { sameName($0, title) ? nil : $0 }
    }

    /// A new support area in the season being planned.
    func newArea(_ row: [String: Any], reason: String) throws -> EditOp {
      let title = try newTitle(row)
      guard let season = p.sharedSeason else { throw CoachRefusal("there is no season to add it to", owner: "there’s no season to add it to") }
      let ref = row["ref"] as? String
      if let ref, !ref.hasPrefix("gnew") || p.goalIDs[ref] != nil { throw bad }
      let shared = Set(p.goalIDs.values)
      if let old = p.windowGoals.first(where: { shared.contains($0.id) && !$0.isDeleted && !$0.archived && sameName($0.title, title) }) {
        if let ref { p.goalIDs[ref] = old.id }
        throw CoachRefusal("a goal or support area with that title exists; use its ref", owner: "you already have it")
      }
      let area = Goal(seasonId: season.id, title: title, colorIndex: 7, priority: .worth, isSupportArea: true, now: p.now)
      if let ref { p.goalIDs[ref] = area.id }
      p.windowGoals.append(area)
      var edit = EditOp(kind: .addArea, subject: title, before: "New", after: "In Goals, under Support areas", reason: reason)
      (edit.goalId, edit.area, edit.replaces) = (area.id, area, replaced(row, by: title))
      return edit
    }

    /// A new milestone in a goal or support area.
    func newMilestone(_ row: [String: Any], reason: String) throws -> EditOp {
      let title = try newTitle(row)
      guard let goalRef = row["goal"] as? String, goalRef.hasPrefix("g"), let id = p.goalIDs[goalRef],
        let g = p.windowGoals.first(where: { $0.id == id })
      else { throw CoachRefusal("newMilestone needs the ref of the goal or support area it belongs to", owner: "it needs a goal") }
      guard !g.isCompleted else { throw CoachRefusal("that goal is finished", owner: "that goal is finished") }
      let ref = row["ref"] as? String
      if let ref, !ref.hasPrefix("mnew") || p.editMilestones[ref] != nil { throw bad }
      if let old = p.windowMilestones.first(where: { $0.goalId == id && !$0.isDeleted && sameName($0.title, title) }) {
        if let ref { p.editMilestones[ref] = old }
        throw CoachRefusal("that goal already has this milestone; change it with milestoneDue or milestoneWeight", owner: "\(g.title) already has it")
      }
      let due = try date(row["due"])
      if let due, due < today { throw CoachRefusal.past }
      var new = Milestone(goalId: id, title: title, dueDate: due, isPinned: due != nil && row["fixed"] as? Bool == true, now: p.now)
      if let value = row["weight"], !(value is NSNull) {
        new.weight = try weight(value)
      }
      if let ref { p.editMilestones[ref] = new }
      p.windowMilestones.append(new)
      var edit = EditOp(kind: .addMilestone, subject: title, before: "New", after: "", reason: reason)
      edit.after = "In " + g.title + (due.map { ", " + TimeFormat.weekdayDate($0) } ?? ", no date yet") + (new.weight.map { ", \(Int($0.rounded()))%" } ?? "")
      (edit.milestoneId, edit.goalId, edit.milestone, edit.replaces) = (new.id, id, new, replaced(row, by: title))
      if let due, let end = g.endDate, cal.startOfDay(for: due) > cal.startOfDay(for: end) {
        out.notes.append(title + " falls after " + g.title + " ends on " + TimeFormat.weekdayDate(end) + ".")
      }
      return edit
    }

    /// New milestones in a goal whose set weights leave no room: the open ones shrink in proportion.
    func makeRoom() {
      let new = out.edits.compactMap(\.milestone)
      for goalID in Set(new.map(\.goalId)) {
        let marks = p.windowMilestones.filter { $0.goalId == goalID && !$0.isDeleted }
        let ids = Set(new.map(\.id)), added = marks.filter { ids.contains($0.id) }, others = marks.filter { !ids.contains($0.id) }
        func set(_ m: Milestone) -> Double? { weights[m.id] ?? m.weight }
        let total = marks.reduce(0) { $0 + (set($1) ?? 0) }, open = added.filter { set($0) == nil }
        guard total > 100.5 || !open.isEmpty && total > 99.5, !others.contains(where: { weights[$0.id] != nil }) else { continue }
        let room = 100 - added.reduce(0) { $0 + (set($1) ?? 0) } - Double(open.count) * 100 / Double(marks.count)
        let done = others.filter(\.isDone).reduce(0) { $0 + ($1.weight ?? 0) }
        // Finished milestones keep their share when the open ones can make the room.
        let flexible = others.filter { ($0.weight ?? 0) > 0 && (!$0.isDone || room <= done) }
        let sum = flexible.reduce(0) { $0 + ($1.weight ?? 0) }, target = max(0, room <= done ? room : room - done)
        guard sum > 0, target < sum, let name = added.first?.title else { continue }
        var shares = flexible.map { (($0.weight ?? 0) * target / sum).rounded(.down) }
        for i in flexible.indices.sorted(by: { (flexible[$0].weight ?? 0) > (flexible[$1].weight ?? 0) }).prefix(max(0, Int(target - shares.reduce(0, +)))) { shares[i] += 1 }
        for (m, w) in zip(flexible, shares) where w != m.weight {
          weights[m.id] = w
          var edit = EditOp(kind: .milestoneWeight, subject: m.title, before: "\(Int((m.weight ?? 0).rounded()))%", after: "\(Int(w))%", reason: "Makes room for " + name)
          (edit.milestoneId, edit.weight, edit.needs) = (m.id, w, added.first?.id)
          out.edits.append(edit)
        }
      }
    }

    /// Something lasting to remember or forget. The AI reads the sentence; this checks that the fields make sense.
    func rule(_ row: [String: Any], forget: Bool, reason: String) throws -> EditOp {
      guard p.skill == .coachChat, OwnerWords.mayHoldRule(p.words) || OwnerWords.agrees(p.words) else {
        throw CoachRefusal("the owner didn't state a lasting rule", owner: "you didn’t give a lasting rule")
      }
      let saved = p.planner.savedRules ?? []
      func about(_ r: PlanRule) -> String {
        r.taskId.flatMap { id in p.allTasks.first { $0.id == id }?.title } ?? r.goalId.flatMap { id in p.windowGoals.first { $0.id == id }?.title } ?? "All work"
      }
      let old = (row["rule"] as? String).flatMap { p.ruleRefs[$0] }
      if forget {
        guard let old, touched.insert("rule\(old.id)").inserted else { throw CoachRefusal("name the rule to forget by its ref, such as r1", owner: "there is no such rule") }
        var e = EditOp(kind: .rule, subject: about(old), before: old.text, after: "Forgotten", reason: reason)
        (e.rule, e.forget, e.requested) = (old, true, true)
        return e
      }
      let said = show(try string(row, "text")).split(whereSeparator: \.isNewline).joined(separator: " ")
      guard said.count <= 160 else { throw CoachRefusal("a rule's text is at most 160 characters", owner: "the rule is too long") }
      var new = PlanRule(id: old?.id ?? UUID(), text: said)
      if let ref = row["task"] as? String {
        guard let t = p.editTasks[ref], !t.isDone else { throw bad }
        // A habit's task is one day's; without hours the rule is about the habit, and its words name it.
        if t.habitId == nil || row["from"] is String || row["to"] is String || row["off"] is [String] { new.taskId = t.id }
      } else if let ref = row["goal"] as? String {
        guard ref.hasPrefix("g"), let id = p.goalIDs[ref], p.windowGoals.contains(where: { $0.id == id }) else { throw bad }
        new.goalId = id
      }
      func minute(_ key: String) throws -> Int? {
        guard let value = row[key], !(value is NSNull) else { return nil }
        guard let parts = (value as? String)?.split(separator: ":"), parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
          (0...24).contains(h), (0...59).contains(m), h * 60 + m <= 1440
        else { throw CoachRefusal("from and to are 24-hour times such as \"18:00\"", owner: "its times weren’t clear") }
        return h * 60 + m
      }
      func weekdays(_ key: String) throws -> Set<Int>? {
        guard let value = row[key], !(value is NSNull) else { return nil }
        guard let names = value as? [String] else { throw CoachRefusal("days and off are lists such as [\"mon\",\"fri\"]", owner: "its days weren’t clear") }
        let known = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        let found = names.map { name in known.firstIndex { name.lowercased().hasPrefix($0) }.map { $0 + 1 } }
        guard !found.contains(nil) else { throw CoachRefusal("days and off use mon, tue, wed, thu, fri, sat, sun", owner: "its days weren’t clear") }
        let days = Set(found.compactMap { $0 })
        return days.isEmpty ? nil : days
      }
      (new.from, new.to, new.days, new.offDays) = (try minute("from"), try minute("to"), try weekdays("days"), try weekdays("off"))
      if new.from == 0 { new.from = nil }
      if new.to == 1440 { new.to = nil }
      if new.from != nil, new.from == new.to { throw CoachRefusal("from and to are the same", owner: "its times don’t add up") }
      if new.from == nil, new.to == nil {
        // "Only on Tuesdays" without hours: every other day is off.
        if let days = new.days { new.offDays = (new.offDays ?? []).union(Set(1...7).subtracting(days)) }
        new.days = nil
      }
      // A clock time the owner never said would quietly bend every plan.
      let quoted = p.namedMinutes.union(OwnerWords.ruleMinutes(in: p.words))
      if !OwnerWords.agrees(p.words), OwnerWords.namesNumber(p.words),
        [new.from, new.to].compactMap({ $0 }).allSatisfy({ !quoted.contains($0) }), new.from != nil || new.to != nil, old == nil {
        throw CoachRefusal("from and to must be the times the owner named", owner: "its times weren’t the ones you gave")
      }
      guard new.offDays?.count != 7 else { throw CoachRefusal("that leaves no day at all; ask what they mean", owner: "it leaves no day at all") }
      // Named by its ref but with other hours for only some of its days: those days change, the rest of it stays.
      if let old, old.from != nil || old.to != nil, new.from != nil || new.to != nil, let named = new.days,
        named.isStrictSubset(of: old.days ?? Set(1...7)), (new.from, new.to) != (old.from, old.to) {
        new.id = UUID()
      }
      let changed = saved.filter { $0.remaining(after: new) != $0 }
      let trimmed = changed.compactMap { $0.remaining(after: new)?.text }
      guard saved.compactMap({ $0.remaining(after: new) }).count < PlanRule.limit else {
        throw CoachRefusal("20 rules are already saved; one has to go first", owner: "you already have \(PlanRule.limit) rules")
      }
      guard touched.insert("rule\(new.goalId?.uuidString ?? "")\(new.taskId?.uuidString ?? "")\(said.lowercased())").inserted else { throw bad }
      let times = new.times(calendar: cal)
      let kept = trimmed.isEmpty ? "" : " Still saved: " + trimmed.joined(separator: "; ") + "."
      var e = EditOp(kind: .rule, subject: about(new), before: changed.isEmpty ? "No rule" : changed.map(\.text).joined(separator: "; "),
        after: said, reason: (times.isEmpty ? "Coach follows this when it plans." : "Planned for: " + times.prefix(1).lowercased() + times.dropFirst() + ".") + kept)
      (e.rule, e.requested) = (new, true)
      return e
    }

    /// Takes blocks off the calendar; the task stays on the list.
    func unschedule(_ row: [String: Any], reason: String) throws -> [ChangeOp] {
      guard p.mayRemove || !p.easeable.isEmpty else { throw CoachRefusal("the owner didn't ask to remove anything", owner: "you didn’t ask to remove it") }
      var found = blocks(for: row, preview: p)
      if !found.isEmpty {
        found = found.filter(p.mayUnschedule)
        guard !found.isEmpty else { throw CoachRefusal("that block isn't in easeable, so it stays this week", owner: "it should stay this week") }
      }
      guard !found.isEmpty else { throw CoachRefusal("there is no such upcoming block", owner: "it isn’t booked") }
      return try found.map { b in
        guard b.completedAt == nil else { throw CoachRefusal("that block is already done", owner: "it’s already done") }
        guard !ops.contains(where: { $0.before?.id == b.id }), touched.insert("block\(b.id)").inserted else {
          throw CoachRefusal("the same block is moved or removed twice", owner: "it was changed twice")
        }
        return ChangeOp(kind: .remove, before: b, after: nil, reason: reason)
      }
    }

    func apply(_ row: [String: Any]) throws {
      guard Set(row.keys).isSubset(of: fields), let opName = row["op"] as? String else { throw bad }
      guard consistentRefs(row, preview: p) else { throw bad }
      var reason = show(try string(row, "reason"))
      if reason.count > 80 { reason = String(reason.prefix(80)) }
      if ["create", "planWork", "unschedule", "pin", "complete", "delete", "progress", "catchUp", "newMilestone", "newArea"].contains(opName), p.skill != .coachChat {
        throw CoachRefusal("\(opName) is only for the chat", owner: "only the chat can do that")
      }
      if !p.isLabelsOnly, !["create", "newMilestone", "newArea", "restDay"].contains(opName), opName != "rule", opName != "forgetRule", opName != "catchUp", opName != "planWork" || row["task"] is String, let item = row["item"] as? String {
        let task = (row["task"] as? String).flatMap { p.editTasks[$0] }
        let block = (row["block"] as? String).flatMap { p.blockRefs[$0] }
        let mark = (row["milestone"] as? String).flatMap { p.editMilestones[$0] }
        let goal = (row["goal"] as? String).flatMap { p.goalIDs[$0] }.flatMap { id in p.windowGoals.first { $0.id == id } }
        let titles = task != nil || block != nil ? [task?.title, block?.title].compactMap { $0 } : [mark?.title, goal?.title].compactMap { $0 }
        let id = task?.id ?? block?.taskId
        let others = id != nil ? p.editTasks.values.filter { $0.id != id && !$0.isDone }.map(\.title)
          : p.editMilestones.values.filter { $0.id != mark?.id }.map(\.title)
        guard titles.isEmpty || titles.contains(where: { ItemName.agrees(item, $0, others: others) }) else { throw ItemName.mismatch }
      }
      if opName == "create" {
        guard !p.isLabelsOnly else { return }
        out.edits.append(try create(row, reason: reason))
        return
      }
      if opName == "newArea" || opName == "newMilestone" {
        guard !p.isLabelsOnly else { return }
        out.edits.append(try opName == "newArea" ? newArea(row, reason: reason) : newMilestone(row, reason: reason))
        return
      }
      if opName == "catchUp" {
        guard p.rich else { throw bad }
        // Last, once everything else in the reply has its place.
        catchUp = true
        return
      }
      if opName == "planWork" {
        guard !p.isLabelsOnly else { return }
        if let id = (row["task"] as? String).flatMap({ p.editTasks[$0]?.id }), !touched.insert("split\(id)").inserted { throw bad }
        let gone = out.protects.filter { $0.kind == .remove }
        // A rule in the same reply already counts for the times found here.
        var p = p
        let new = out.edits.filter { $0.kind == .rule }
        for e in new { if let r = e.rule { p.planner.savedRules = e.forget == true ? p.planner.savedRules?.filter { $0.id != r.id } : PlanRule.saving(r, to: p.planner.savedRules ?? []) } }
        let work = try WorkBreakdown.edits(row, preview: p, ops: ops + gone, claimed: claimed, reason: reason, date: date)
        out.edits += work.edits
        out.notes += work.notes
        claimed += work.edits.compactMap(\.block).map { DateInterval(start: $0.start, end: $0.end) }
        return
      }
      if opName == "rule" || opName == "forgetRule" {
        guard !p.isLabelsOnly else { return }
        out.edits.append(try rule(row, forget: opName == "forgetRule", reason: reason))
        return
      }
      if opName == "unschedule" {
        let removed = try unschedule(row, reason: reason)
        vacated.formUnion(removed.compactMap { $0.before?.id })
        out.protects += removed
        return
      }
      if opName == "pin" {
        out.protects.append(try pin(row, reason: reason))
        return
      }
      if opName == "protect" {
        out.protects.append(try protect(row, reason: reason))
        return
      }
      let kindName = opName == "breakDown" ? "split" : opName == "delete" ? "drop" : opName
      guard let kind = EditOpKind(rawValue: kindName) else { throw bad }

      // Labels-only: the coach can't see titles, so renames and splits (new titles) are ignored.
      if p.isLabelsOnly && [.rename, .split, .milestoneRename].contains(kind) { return }

      var task: TaskItem?
      if let ref = row["task"] {
        guard let ref = ref as? String, let t = p.editTasks[ref] else { throw bad }
        task = t
      }
      func needTask() throws -> TaskItem {
        guard let task else { throw bad }
        if kind == .reopen {
          guard task.isDone, !reopened.contains(task.id) else { throw CoachRefusal("that task is already open", owner: "it’s already open") }
        } else if task.isDone && !reopened.contains(task.id) && kind != .drop {
          throw CoachRefusal("that task is done; reopen it first", owner: "it’s already done")
        }
        return task
      }
      func milestone(_ key: String = "milestone") throws -> Milestone? {
        guard let ref = row[key], !(ref is NSNull) else { return nil }
        guard let ref = ref as? String, let m = p.editMilestones[ref] else { throw bad }
        return m
      }
      func goal() throws -> Goal? {
        guard let ref = row["goal"], !(ref is NSNull) else { return nil }
        guard let ref = ref as? String, ref.hasPrefix("g"), let id = p.goalIDs[ref],
          let g = p.windowGoals.first(where: { $0.id == id })
        else { throw bad }
        return g
      }
      func once(_ key: String) throws {
        guard touched.insert(key).inserted else { throw bad }
      }

      var edit = EditOp(kind: kind, subject: "", before: "", after: "", reason: reason)
      switch kind {
      case .rename:
        let t = try needTask()
        try once("rename\(t.id)")
        let title = try shortTitle(show(try string(row, "title")))
        guard title != t.title else { return }
        edit.taskId = t.id; edit.title = title
        edit.subject = t.title; edit.before = t.title; edit.after = title
      case .estimate:
        let t = try needTask()
        try once("estimate\(t.id)")
        guard let minutes = int(row["minutes"]), (5...600).contains(minutes) else { throw bad }
        guard minutes != t.estimateMinutes else { return }
        edit.taskId = t.id; edit.minutes = minutes
        if named.contains(minutes) || named.contains(abs(minutes - t.estimateMinutes)) { edit.requested = true }
        edit.subject = t.title; edit.before = TimeFormat.duration(minutes: t.estimateMinutes); edit.after = TimeFormat.duration(minutes: minutes)
      case .due:
        let t = try needTask()
        try once("due\(t.id)")
        guard row.keys.contains("due") else { throw bad }
        let due = try date(row["due"])
        if let due, due < today { throw bad }
        edit.taskId = t.id; edit.date = due
        edit.subject = t.title; edit.before = text(t.dueDate); edit.after = text(due)
      case .energy:
        let t = try needTask()
        try once("energy\(t.id)")
        guard let raw = row["energy"] as? String, let energy = EnergyTag(rawValue: raw) else { throw bad }
        edit.taskId = t.id; edit.energy = energy
        edit.subject = t.title; edit.before = t.energy?.displayName ?? "None"; edit.after = energy.displayName
      case .list:
        let t = try needTask()
        try once("list\(t.id)")
        guard row.keys.contains("list") else { throw bad }
        var list: UUID?
        if let ref = row["list"], !(ref is NSNull) {
          guard let ref = ref as? String, let id = p.editLists[ref] else { throw bad }
          list = id
        }
        let name: (UUID?) -> String = { id in
          id.flatMap { id in p.editLists.first { $0.value == id }.map { show($0.key) } } ?? "Unsorted"
        }
        edit.taskId = t.id; edit.listId = list
        edit.subject = t.title; edit.before = name(t.listId); edit.after = name(list)
      case .link:
        let t = try needTask()
        try once("link\(t.id)")
        let m = try milestone()
        var g = try goal()
        guard m != nil || g != nil else { throw bad }
        if let m {
          guard !m.isDone else { throw bad }
          if let g, g.id != m.goalId { throw bad }
          g = p.windowGoals.first { $0.id == m.goalId }
        }
        guard let g, !g.isCompleted else { throw bad }
        edit.taskId = t.id; edit.goalId = g.id; edit.milestoneId = m?.id
        let oldGoal = t.goalId.flatMap { id in p.windowGoals.first { $0.id == id }?.title }
        let oldMark = t.milestoneId.flatMap { id in p.windowMilestones.first { $0.id == id }?.title }
        edit.subject = t.title
        edit.before = [oldGoal, oldMark].compactMap { $0 }.joined(separator: " › ").nonEmpty ?? "None"
        edit.after = [g.title, m?.title].compactMap { $0 }.joined(separator: " › ")
      case .waiting:
        let t = try needTask()
        try once("waiting\(t.id)")
        if row["waitingOn"] == nil || row["waitingOn"] is NSNull {
          guard t.status == .waiting else { throw CoachRefusal("that task isn't waiting", owner: "it isn’t waiting on anything") }
          edit.taskId = t.id
          edit.subject = t.title; edit.before = t.waitingOn.map { "Waiting on \($0)" } ?? "Waiting"; edit.after = "Open"
          break
        }
        let on = show(try string(row, "waitingOn"))
        guard on.count <= 80 else { throw bad }
        let until = try date(row["until"])
        if let until, until <= p.now { throw bad }
        edit.taskId = t.id; edit.text = on; edit.date = until
        waitingNow.insert(t.id)
        edit.subject = t.title; edit.before = t.status == .waiting ? "Waiting" : "Open"
        edit.after = "Waiting on \(on)" + (until.map { " until " + TimeFormat.weekdayDate($0) } ?? "")
      case .split:
        let t = try needTask()
        guard SplitPolicy.canSplitTask(t, blocks: p.blocks, milestones: p.windowMilestones, now: p.now) else {
          throw CoachRefusal("that task can't be split", owner: "it can’t be split")
        }
        try once("split\(t.id)")
        let into = opName == "breakDown" ? "tasks" : (row["into"] as? String ?? "")
        guard ["subtasks", "tasks"].contains(into), let parts = row["parts"] as? [[String: Any]],
          (2...4).contains(parts.count),
          parts.allSatisfy({ Set($0.keys).isSubset(of: ["title", "minutes"]) })
        else { throw bad }
        if opName == "breakDown" && TaskRules.remainingMinutes(t) < 120 { throw bad }
        let rows: [(String, Int?)] = try parts.map { part in
          let title = try shortTitle(show(try string(part, "title")))
          let minutes = int(part["minutes"])
          if part["minutes"] != nil && !(part["minutes"] is NSNull) {
            guard let minutes, (5...600).contains(minutes) else { throw bad }
          }
          return (title, minutes)
        }
        edit.taskId = t.id
        edit.subject = t.title
        if into == "subtasks" {
          let timed = rows.allSatisfy { $0.1 != nil }
          edit.subtasks = rows.map { Subtask(title: $0.0, estimateMinutes: timed ? $0.1 : nil) }
          edit.before = t.subtasks.isEmpty ? "No subtasks" : "\(t.subtasks.count) subtasks"
          edit.after = rows.map(\.0).joined(separator: " · ")
        } else {
          guard rows.allSatisfy({ $0.1 != nil }) else { throw bad }
          edit.parts = rows.map { r in
            var n = TaskItem(
              title: r.0, goalId: t.goalId, milestoneId: t.milestoneId, estimateMinutes: r.1!, dueDate: t.dueDate,
              energy: t.energy, tags: t.tags)
            n.listId = t.listId
            n.areaId = t.areaId
            return n
          }
          edit.before = "\(t.title) · " + TimeFormat.duration(minutes: t.estimateMinutes)
          edit.after = rows.map { "\($0.0) · " + TimeFormat.duration(minutes: $0.1!) }.joined(separator: " · ")
        }
      case .reopen:
        let t = try needTask()
        reopened.insert(t.id)
        edit.taskId = t.id
        edit.subject = t.title; edit.before = "Done"; edit.after = "Open"
      case .topThing:
        let t = try needTask()
        try once("topThing")
        guard eligibility.suggestable(t, allowScheduled: true), !waitingNow.contains(t.id) else { throw bad }
        edit.taskId = t.id; edit.date = today
        let current = p.allTasks.first { x in
          !x.isDeleted && x.topThingDay.map { cal.isDate($0, inSameDayAs: today) } ?? false
        }
        guard current?.id != t.id else { return }
        edit.subject = "Top Thing today"; edit.before = current.map { show($0.title) } ?? "None"; edit.after = t.title
      case .milestoneDue:
        guard let m = try milestone(), !m.isDone, row.keys.contains("due") else { throw bad }
        try once("mdue\(m.id)")
        let due = try date(row["due"])
        if let due, due < today { throw bad }
        edit.milestoneId = m.id; edit.date = due
        edit.subject = m.title; edit.before = text(m.dueDate); edit.after = text(due)
      case .milestoneWeight:
        guard let m = try milestone() else { throw bad }
        try once("mweight\(m.id)")
        let w = try weight(row["weight"])
        weights[m.id] = w
        edit.milestoneId = m.id; edit.weight = w
        edit.subject = m.title; edit.before = m.weight.map { "\(Int($0.rounded()))%" } ?? "Auto"; edit.after = "\(Int(w.rounded()))%"
      case .milestoneRename:
        guard let m = try milestone() else { throw bad }
        try once("mrename\(m.id)")
        let title = try newTitle(row)
        guard title != m.title else { return }
        edit.milestoneId = m.id; edit.title = title
        edit.subject = m.title; edit.before = m.title; edit.after = title
      case .restDay:
        try once("restDay")
        guard let day = try date(row["day"]).map({ cal.startOfDay(for: $0) }), day >= today,
          day < cal.date(byAdding: .day, value: 15, to: today)!, !restDays.contains(day)
        else { throw bad }
        // Nothing proposed in this reply may land on the new rest day.
        guard !claimed.contains(where: { cal.isDate($0.start, inSameDayAs: day) }) else { throw bad }
        restDays.insert(day)
        edit.date = day
        edit.subject = "Rest day"; edit.before = TimeFormat.weekdayDate(day) + ", work day"; edit.after = TimeFormat.weekdayDate(day) + ", rest day"
      case .complete:
        let t = try needTask()
        try once("complete\(t.id)")
        edit.taskId = t.id
        edit.subject = t.title; edit.before = "Open"; edit.after = "Done"
      case .progress:
        let t = try needTask()
        try once("progress\(t.id)")
        guard let n = (row["percent"] as? NSNumber)?.doubleValue, (5...95).contains(n) else {
          throw CoachRefusal("percent must be 5 to 95; use complete when it's finished", owner: "that isn’t a share of the task")
        }
        edit.taskId = t.id; edit.weight = n
        edit.subject = t.title; edit.before = "\(Int((TaskRules.progressFraction(t) * 100).rounded()))%"; edit.after = "\(Int(n.rounded()))% done"
      case .drop:
        guard p.mayDelete else { throw CoachRefusal("the owner didn't ask to delete anything", owner: "you didn’t ask to delete it") }
        let t = try needTask()
        // A sweep ("get rid of the old junk") never takes goal work along unless they said all of it or named it.
        if t.goalId != nil, rows.filter({ $0["op"] as? String == "delete" }).count > 3, !OwnerWords.meansAll(p.words), !OwnerWords.agrees(p.words),
          OwnerWords.stems(t.title).isDisjoint(with: OwnerWords.stems(p.words).subtracting(["old", "junk", "stuff"])) {
          throw CoachRefusal("it belongs to a goal and the owner didn't name it; keep it", owner: "it belongs to a goal")
        }
        try once("drop\(t.id)")
        edit.taskId = t.id
        edit.subject = t.title; edit.before = "On your list"; edit.after = "Deleted"
      // Moving goal end dates is a local recovery option only; new tasks are handled above.
      case .seasonDates:
        guard p.skill == .coachChat, !p.answerOnly, p.asksForSeasonMove,
              let season = p.sharedSeason, let day = try date(row["start"]), day >= today,
              let end = cal.date(byAdding: .day, value: season.totalDays, to: cal.startOfDay(for: day)),
              Season.available(start: cal.startOfDay(for: day), end: end, except: season.id, in: p.seasons),
              cal.startOfDay(for: day) != season.start, rows.count == 1, ops.isEmpty else {
          throw CoachRefusal("Only move the season on an explicit request, alone and clear of other seasons", owner: "check the season dates and request")
        }
        let words = p.words.lowercased()
        if words.contains("today") && !cal.isDate(day, inSameDayAs: today) { throw bad }
        let keep = words.range(of: #"\b(dates? only|without moving|leave|keep|don['’]t move)\b"#, options: .regularExpression) != nil
        edit = season.edit(start: cal.startOfDay(for: day), end: end, moveWork: !keep && p.unbooked != nil)
        edit.sharedGoals = p.moveGoals
        edit.sharedTasks = p.moveTasks
        edit.requested = true
        if edit.moveWork == true { edit.reason = "Move shared bookings and flexible due dates. Private work, exams and fixed dates stay." }
      case .goalEnd, .create, .rule, .addMilestone, .addArea:
        throw bad
      }
      out.edits.append(edit)
    }

    // Rules first: work planned in the same reply keeps to them. Then new areas and milestones, which other rows may use.
    let first = [["rule", "forgetRule"], ["newArea"], ["newMilestone"], ["unschedule"]]
    let turn: ([String: Any]) -> Int = { row in first.firstIndex { $0.contains(row["op"] as? String ?? "") } ?? first.count }
    for row in (0...first.count).flatMap({ n in rows.filter { turn($0) == n } }) {
      do { try apply(row) } catch {
        let title = (row["task"] as? String).flatMap { p.editTasks[$0]?.title } ?? (row["block"] as? String).flatMap { p.blockRefs[$0]?.title }
          ?? (row["title"] as? String) ?? (row["milestone"] as? String).flatMap { p.editMilestones[$0]?.title } ?? "One change"
        out.refused.append((title, error as? CoachRefusal ?? .malformed))
      }
    }
    // A proposed rest day stays empty: nothing from this reply may land on it.
    for day in restDays.subtracting(p.planner.restDays ?? []) where claimed.contains(where: { cal.isDate($0.start, inSameDayAs: day) }) {
      out.edits.removeAll { $0.kind == .restDay }
      out.refused.append(("Rest day", CoachRefusal("other changes in the reply land on the rest day", owner: "other changes land on that day")))
    }
    if catchUp {
      var rules = p.planner.savedRules ?? []
      for e in out.edits where e.kind == .rule { if let r = e.rule { rules = e.forget == true ? rules.filter { $0.id != r.id } : PlanRule.saving(r, to: rules) } }
      // Work this reply finishes or deletes isn't caught up.
      let over = Set(out.edits.filter { $0.kind == .complete || $0.kind == .drop }.compactMap(\.taskId))
      var plan = CatchUp.plan(p, ops: ops + out.protects, claimed: claimed, rules: rules, restDays: restDays)
      plan.ops.removeAll { ($0.before ?? $0.after)?.taskId.map(over.contains) ?? false }
      if plan.ops.isEmpty && (plan.notPlaced ?? []).isEmpty { out.notes.append("Nothing was missed that can move.") }
      else { out.notes.append(CatchUp.note(plan, p)) }
      out.protects += plan.ops
      out.notPlaced = plan.notPlaced
    }
    makeRoom()
    // Weights: per goal, set weights after the change must not exceed 100%.
    for goalID in Set(p.windowMilestones.filter { weights[$0.id] != nil }.map(\.goalId) + out.edits.compactMap(\.milestone?.goalId)) {
      let total = p.windowMilestones.filter { $0.goalId == goalID && !$0.isDeleted }
        .reduce(0.0) { $0 + (weights[$1.id] ?? $1.weight ?? 0) }
      guard total > 100.5 else { continue }
      out.edits.removeAll { e in e.kind == .milestoneWeight && p.windowMilestones.contains { $0.id == e.milestoneId && $0.goalId == goalID } }
      for i in out.edits.indices where out.edits[i].milestone?.goalId == goalID && out.edits[i].milestone?.weight != nil {
        out.edits[i].milestone?.weight = nil
        out.edits[i].after = out.edits[i].after.replacingOccurrences(of: #", \d+%$"#, with: "", options: .regularExpression)
      }
      out.refused.append(("Milestone weights", CoachRefusal("the weights add up to more than 100", owner: "they add up to more than 100%")))
    }
    return out

  }
}

extension String {
  fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
