import DoBearCore
import DoBearPlanner
import Foundation

/// `planWork`: one bigger piece of work as 3 to 5 tasks in order. The Coach chooses the parts and their minutes; DoBear
/// checks them and finds the times (`PartPlacement`). Each part is a normal "new task" edit, so the review, Keep and
/// undo are the ones every other change uses.
enum WorkBreakdown {
  static let parts = 3...5
  static let minutes = 15...240
  private static let partFields: Set<String> = ["title", "minutes", "note", "energy"]

  /// `ops` are the reply's block changes and `claimed` the times its other edits already use.
  static func edits(_ row: [String: Any], preview p: GatewayPreview, ops: [ChangeOp], claimed: [DateInterval], reason: String,
                    date: (Any?) throws -> Date?) throws -> (edits: [EditOp], notes: [String]) {
    let bad = CoachRefusal.malformed
    let cal = AppCalendar.current
    let show = p.displayText
    func text(_ value: Any?) -> String { show((value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)) }
    func has(_ key: String) -> Bool { row[key] != nil && !(row[key] is NSNull) }
    func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }

    guard !OwnerWords.asksForOneTask(p.words) else {
      throw CoachRefusal("the owner asked for one task; use create, and offer to break it down in the message", owner: "you asked for one task")
    }

    // What it is part of.
    var task: TaskItem?
    if has("task") {
      guard let t = (row["task"] as? String).flatMap({ p.editTasks[$0] }) else { throw bad }
      guard !t.isDone else { throw CoachRefusal("that task is done; reopen it first", owner: "it’s already done") }
      guard t.routine == nil, SplitPolicy.canSplitTask(t, blocks: p.blocks, milestones: p.windowMilestones, now: p.now) else {
        throw CoachRefusal("that task can't be split", owner: "it can’t be split")
      }
      guard TaskRules.status(t, now: p.now) != .waiting else {
        throw CoachRefusal("that task is waiting; clear the wait first", owner: "it’s waiting on something")
      }
      task = t
    }
    let title = task?.title ?? text(row["title"])
    guard !title.isEmpty, title.count <= 120 else { throw CoachRefusal("planWork needs a title of at most 120 characters", owner: "its title isn’t clear") }
    var mark: Milestone?, goalId = task?.goalId
    if has("milestone"), task?.milestoneId == nil {
      guard let m = (row["milestone"] as? String).flatMap({ p.editMilestones[$0] }), !m.isDone else { throw bad }
      mark = m
    }
    if goalId == nil {
      if has("goal") {
        guard let ref = row["goal"] as? String, ref.hasPrefix("g"), let id = p.goalIDs[ref] else { throw bad }
        goalId = id
      }
      goalId = goalId ?? mark?.goalId
    }
    if let mark, mark.goalId != goalId { throw CoachRefusal("that milestone belongs to another goal", owner: "its milestone belongs to another goal") }
    let rules = TaskRules.Eligibility(tasks: p.allTasks, blocks: p.blocks, goals: p.windowGoals, milestones: p.windowMilestones, now: p.now, leavePastEventsAlone: p.planner.leavePastEventsAlone)
    guard rules.suggestable(TaskItem(title: title, goalId: goalId, milestoneId: task?.milestoneId ?? mark?.id)) else {
      throw CoachRefusal("that goal is paused or finished", owner: "its goal is paused or finished")
    }
    let due = has("due") ? try date(row["due"]) : task?.dueDate
    if has("due"), let due, due < cal.startOfDay(for: p.now) { throw CoachRefusal.past }
    // One tag, cleaned like a typed one. A private tag would hide the new tasks from the Coach, so it is left out.
    let tag = TaskRules.tags(in: text(row["tag"]).split(whereSeparator: \.isWhitespace).joined(separator: "-")).first
      .map { String($0.prefix(30)) }.flatMap { tag in p.settings.privateTags.contains { same($0, tag) } ? nil : tag }
    let kept = task?.tags ?? []
    let tags = kept + [tag].compactMap { $0 }.filter { new in !kept.contains { same($0, new) } }

    // The parts.
    guard let rows = row["parts"] as? [[String: Any]], parts.contains(rows.count) else {
      throw CoachRefusal("planWork needs 3 to 5 parts", owner: "it needs 3 to 5 parts")
    }
    var tasks: [TaskItem] = []
    for part in rows {
      guard Set(part.keys).isSubset(of: partFields) else { throw bad }
      let name = text(part["title"])
      guard !name.isEmpty, name.count <= 60, name.split(separator: " ").count <= 8 else {
        throw CoachRefusal("each part needs a title of at most 8 words", owner: "a part’s name is missing or too long")
      }
      guard name.range(of: #"^(part|step|session|stage|phase|section|block)\s*(\d+|one|two|three|four|five)?$"#, options: [.regularExpression, .caseInsensitive]) == nil,
        !same(name, title), !tasks.contains(where: { same($0.title, name) })
      else { throw CoachRefusal("name each part after its own content, with no repeats", owner: "its parts need clearer names") }
      guard !p.allTasks.contains(where: { !$0.isDeleted && !$0.isDone && $0.id != task?.id && same($0.title, name) }) else {
        throw CoachRefusal("a task called \"\(name)\" is already on the list; give that part another title", owner: "\(name) is already on your list")
      }
      guard let n = (part["minutes"] as? NSNumber)?.doubleValue, n == n.rounded(), minutes.contains(Int(n)) else {
        throw CoachRefusal("each part needs 15 to 240 whole minutes", owner: "each part must be 15 min to 4 h")
      }
      var energy = task?.energy
      if let raw = part["energy"], !(raw is NSNull) {
        guard let e = (raw as? String).flatMap(EnergyTag.init(rawValue:)) else { throw bad }
        energy = e
      }
      let note = text(part["note"]).split(whereSeparator: \.isNewline).joined(separator: " ")
      var new = TaskItem(title: name, goalId: goalId, milestoneId: task?.milestoneId ?? mark?.id, notes: String(note.prefix(300)),
        estimateMinutes: Int(n), dueDate: due, energy: energy, tags: tags)
      new.listId = task?.listId
      new.areaId = task?.areaId
      tasks.append(new)
    }

    // The times.
    let group = UUID()
    var found: [UUID: Block] = [:]
    var notes: [String] = []
    if let task, TaskRules.isLocked(task, byId: rules.byId) {
      let first = TaskRules.blockers(task, byId: rules.byId).map { blocker in
        p.unsaid.contains(blocker.title) ? "An earlier task" : blocker.title
      }.joined(separator: ", ")
      notes.append("No times yet: \(first) comes first.")
    } else {
      var probe = EditOp(kind: .create, subject: "", before: "", after: "", reason: "")
      (probe.group, probe.groupTitle, probe.taskId) = (group, title, task?.id)
      let search = try stretch(row, preview: p, about: goalId, due: due, date: date)
      var input = search.input
      let gone = Set(ops.compactMap { $0.before?.id })
      var blocks = p.blocks.filter { b in
        // A task that is being replaced gives its own time back.
        !gone.contains(b.id) && !(task != nil && b.taskId == task?.id && b.completedAt == nil && b.start >= p.now)
      }
      for set in p.waiting { blocks = set.without(sameWorkAs: probe).applied(to: blocks) }
      input.blocks = blocks + (ops.compactMap(\.after).map { DateInterval(start: $0.start, end: $0.end) } + claimed)
        .map { Block(title: "", kind: .hold, start: $0.start, end: $0.end) }
      found = PartPlacement.book(tasks, input: input, startExactly: search.exact, rush: search.named)
      if search.exact, let first = found[tasks[0].id], first.start != input.interval.start {
        notes.append("\(TimeFormat.time(input.interval.start)) is taken, so \(tasks[0].title) goes to the next free time.")
      }
      let left = tasks.filter { found[$0.id] == nil }.map(\.title)
      if !left.isEmpty {
        let limit = due.map { $0 >= p.now && $0 < input.interval.end } == true ? "before " + TimeFormat.day(due!, now: p.now)
          : search.named ? "in that time" : "in the next two weeks"
        notes.append("No free time \(limit) for \(left.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))). "
          + (left.count == 1 ? "It goes on your list without a time." : "They go on your list without a time."))
      }
    }

    let edits = tasks.enumerated().map { i, new -> EditOp in
      let block = found[new.id]
      let facts = [TimeFormat.duration(minutes: new.estimateMinutes), part(new.energy),
        block.map { TimeFormat.day($0.start, now: p.now) + " " + TimeFormat.range($0.start, $0.end) } ?? "no time yet"]
      var e = EditOp(kind: .create, subject: new.title, before: "New", after: facts.compactMap { $0 }.joined(separator: ", "),
        reason: new.notes.isEmpty ? reason : new.notes)
      e.parts = [new]
      e.block = block
      e.goalId = goalId
      e.taskId = task?.id
      e.group = group
      e.groupTitle = title
      e.follows = tasks[..<i].map(\.id)
      e.requested = true
      return e
    }
    return (edits, notes)
  }

  private static func part(_ energy: EnergyTag?) -> String? {
    energy.flatMap { $0 == .neutral ? nil : $0.displayName.lowercased() }
  }

  /// Where the parts may go: the next two weeks, or the day or time the owner named.
  private static func stretch(_ row: [String: Any], preview p: GatewayPreview, about goal: UUID?, due: Date?, date: (Any?) throws -> Date?) throws
    -> (input: PlanningInput, named: Bool, exact: Bool) {
    let cal = AppCalendar.current
    let horizon = cal.date(byAdding: .day, value: PartPlacement.days, to: cal.startOfDay(for: p.now))!
    var input = PlanningInput(interval: DateInterval(start: p.now, end: horizon), now: p.now, calendar: cal, preferences: p.planner,
      tasks: p.allTasks, goals: p.windowGoals, events: p.events.compactMap(p.planner.planningEvent))
    input.milestones = p.windowMilestones
    // "I can only study after 6pm" holds on every day, so it never means one evening.
    let daily = OwnerWords.dailyHours(in: p.words)
    if let daily {
      input.preferences.weekdayHours = nil
      input.preferences.hours = WorkHours(startMinute: daily.lowerBound, endMinute: daily.upperBound)
    }
    var from = try date(row["start"])
    var to = try date(row["end"])
    if daily != nil, let a = from, let b = to, a < b, b.timeIntervalSince(a) < 86_400, a >= cal.startOfDay(for: p.now) {
      from = cal.startOfDay(for: a)
      // Before the due day, unless that is the day they gave.
      to = due.map { cal.startOfDay(for: $0) }.flatMap { $0 > b ? $0.addingTimeInterval(-1) : nil }
      if to == nil, let due, cal.startOfDay(for: due) <= b { to = b }
    }
    // A day without a time means the whole of that day.
    if let day = to, day == cal.startOfDay(for: day) { to = cal.date(byAdding: .day, value: 1, to: day) }
    guard from != nil || to != nil else { return (input, false, false) }
    let start = max(from ?? p.now, p.now), end = min(to ?? horizon, horizon)
    guard to.map({ $0 > p.now }) ?? true else { throw CoachRefusal.past }
    guard start < end else {
      throw from.map { $0 >= horizon } == true
        ? CoachRefusal("DoBear only books the next two weeks; leave start and end out", owner: "it’s more than two weeks away")
        : CoachRefusal("end must be after start", owner: "its times don’t add up")
    }
    input.interval = DateInterval(start: start, end: end)
    // Weekends, evenings and other parts of the day, only because the owner named them.
    input.preferences.workDays.formUnion(OwnerWords.weekendDays(in: p.words))
    let ruled = p.planner.following(goalId: goal) != nil
    let named = daily == nil && !(ruled && OwnerWords.mayHoldRule(p.words)) ? OwnerWords.partOfDay(in: p.words) : nil
    if let part = named {
      let work = p.planner.hours, from = max(part.lowerBound, work.startMinute), to = min(part.upperBound, work.effectiveEndMinute)
      input.preferences.weekdayHours = nil
      input.preferences.hours = to - from >= 60 && part.lowerBound < 17 * 60 ? WorkHours(startMinute: from, endMinute: to)
        : WorkHours(startMinute: part.lowerBound, endMinute: part.upperBound)
    } else if daily == nil, let a = from, let b = to, cal.isDate(a, inSameDayAs: b), b.timeIntervalSince(a) >= 1800,
      [a, b].contains(where: { p.namedMinutes.contains(SkillValidator.minuteOfDay($0)) }) {
      // "Tomorrow after 6pm": the hours they named that day, even outside work hours.
      input.preferences.weekdayHours = nil
      input.preferences.hours = WorkHours(startMinute: SkillValidator.minuteOfDay(a), endMinute: SkillValidator.minuteOfDay(b))
      input.preferences.workDays.insert(cal.component(.weekday, from: a))
      if !(ruled && OwnerWords.mayHoldRule(p.words)) { input.preferences.savedRules = nil }
    }
    // A time they name now wins over a saved rule.
    if named != nil || OwnerWords.makesException(p.words) { input.preferences.savedRules = nil }
    let exact = from.map { $0 >= p.now && p.namedMinutes.contains(SkillValidator.minuteOfDay($0)) } ?? false
    return (input, to != nil, exact)
  }

  /// A message that quotes other times than the ones DoBear found would mislead, so the facts replace it.
  static func message(_ message: String, _ edits: [EditOp]) -> String {
    guard let title = edits.first?.groupTitle, !SkillValidator.timesMatch(message, edits.compactMap(\.block)) else { return message }
    return "I’d do “\(title)” in \(edits.count) parts: \(edits.map(\.subject).joined(separator: ", "))."
  }
}

extension OwnerWords {
  private static func says(_ pattern: String, _ words: String) -> Bool {
    words.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// Weekend days the owner named, as calendar weekdays.
  static func weekendDays(in words: String) -> Set<Int> {
    if says(#"\bweekends?\b"#, words) { return [1, 7] }
    return Set([(#"\bsaturdays?\b"#, 7), (#"\bsundays?\b"#, 1)].filter { says($0.0, words) }.map(\.1))
  }

  /// "Saturday morning", "in the evenings": minutes from midnight. A greeting doesn't count.
  static func partOfDay(in words: String) -> Range<Int>? {
    let t = words.replacingOccurrences(of: #"\bgood (morning|afternoon|evening)\b"#, with: "", options: [.regularExpression, .caseInsensitive])
    if says(#"\bafternoons?\b"#, t) { return 12 * 60..<18 * 60 }
    if says(#"\b(evenings?|tonight|at night|after work)\b"#, t) { return 17 * 60..<23 * 60 }
    if says(#"\b(mornings?|before work)\b"#, t) { return 7 * 60..<12 * 60 }
    return nil
  }

  /// "I can only study after 6pm", "I'm free before 9": the hours that hold every day, as minutes from midnight.
  /// Nothing when the same words name a day ("tomorrow I'm only free after 6"), which is about that day alone.
  static func dailyHours(in words: String) -> Range<Int>? {
    let pattern = #"\b(only|free|available|can['’]?t|cannot|can not|never)\b[^.,;!?\n]{0,30}?\b(after|from|before|until|till)\s+(\d{1,2})(?::(\d{2}))?\s*(am|pm)?\b(?!\s*(to|until|till|and|-|–)\s*\d)"#
    let days = #"\b(today|tonight|tomorrow|(mon|tues|wednes|thurs|fri|satur|sun)days?|weekends?)\b"#
    guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return nil }
    for clause in words.split(whereSeparator: { ".,;!?\n".contains($0) }).map(String.init) where !says(days, clause) {
      let ns = clause as NSString
      guard let m = regex.firstMatch(in: clause, range: NSRange(location: 0, length: ns.length)) else { continue }
      func group(_ i: Int) -> String { m.range(at: i).location == NSNotFound ? "" : ns.substring(with: m.range(at: i)).lowercased() }
      guard let hour = Int(group(3)), hour <= 23, let minute = Int(group(4).isEmpty ? "0" : group(4)), minute < 60 else { continue }
      let not = ["can", "never"].contains { group(1).hasPrefix($0) }
      let later = ["after", "from"].contains(group(2)) != not
      var h = hour
      switch group(5) {
      case "pm": h = hour % 12 + 12
      case "am": h = hour % 12
      // "after 6" and "never after 9" are the evening; "before 9" is the morning.
      default: if hour > 0, hour <= (["after", "from"].contains(group(2)) ? (not ? 11 : 8) : 4) { h += 12 }
      }
      guard h <= 23 else { continue }
      let at = h * 60 + minute
      let range = later ? (at, max(23 * 60, min(at + 60, 24 * 60))) : (not ? 9 * 60 : at > 7 * 60 ? 7 * 60 : 5 * 60, at)
      if range.1 - range.0 >= 30 { return range.0..<range.1 }
    }
    return nil
  }

  /// "Add a task: understand fiscal policy": one task, however big it sounds.
  static func asksForOneTask(_ words: String) -> Bool {
    says(#"^\W*((please|can you|could you|just)\s+)*(add|create|make|new)\b[^.?!:]{0,24}\b(task|to-?do|reminder)\b"#, words)
      && !says(#"\b(break|split|parts?|pieces?|steps?|plan|schedule|book|calendar|smaller|sections?|chunks?|stages?|sessions?|tasks)\b"#, words)
  }
}

extension CoachSkill {
  /// How to follow saved rules and, in the chat, how to save one. The same words go to every provider.
  static func ruleInstructions(saved: Bool, chat: Bool) -> String {
    let follow = saved ? #"""


    Following the owner's rules
    - "rules" are lasting rules the owner gave. Keep to every one as they meant it, also those without times. "onlyIn" on a candidates row lists the only stretches that item may go in, even outside work hours.
    - What they ask for in this message beats a rule, for this once. Say which rule you are setting aside.
    """# : ""
    guard chat else { return follow }
    return follow + #"""


    Rules: remembering something lasting
    - When they state how things should always go ("I can only study after 6pm", "no gym on Fridays", "never put two hard things back to back"), add an edit so DoBear remembers it: {"op":"rule","text":their rule in one short plain sentence,"goal" or "task":the ref it is about,"from":"18:00","to":"22:00","days":["mon"],"off":["fri"],"reason"}. Do it next to whatever else they asked for.
    - from and to: 24-hour times they gave, either alone is fine; days: the weekdays those hours count on, only if they named some; off: weekdays to keep free of it. Leave out all four when the rule isn't about times. "Only on Tuesdays" is days ["tue"] with no times.
    - "Study" or "uni" means the goal it clearly fits. Leave goal and task out only when they mean all their work. If you can't tell which goal, ask.
    - Only for lasting things. "Today", "this week" or "just this once" is not a rule. Never invent one, and don't repeat one already in "rules".
    - To change a rule, add "rule":"r1" with the new values. To drop one: {"op":"forgetRule","rule":"r1","reason"}.
    - Say in the message what you'd remember. Blocks already booked stay where they are unless you also move them.
    """#
  }

  static let workInstructions = #"""


    Breaking down bigger work: planWork
    - When they want a broad piece of work broken down, learnt or planned in stages ("break down understand fiscal policy", "help me get ready for a 10k and put it on my calendar"), propose one edit and no ops for it: {"op":"planWork","title","task":its ref if it is already a task,"goal":ref or null,"milestone":ref or null,"due":date or null,"tag":one short word or null,"parts":[{"title","minutes","note","energy"}],"start","end","reason"}.
    - parts: 3 to 5, in the order to do them, under the goal that clearly fits. title is the real content in at most 6 words ("Taxes and spending"), never "Part 1". minutes is realistic, 15 to 240. note is one line: what to do, or what done looks like. energy (energizing, neutral, draining) only when clear.
    - The last part uses or checks the work when that suits the goal, such as practice questions, a timed run-through or a test with a user. Otherwise leave it out.
    - start and end: only when they named a day or time; the stretch to stay inside ("Saturday morning", "this week"). For something at a set time, such as an exam, end is when it starts. Leave both out otherwise.
    - "I can only study after 6pm" holds every day and is not a stretch: save it as a rule, and DoBear spreads the parts over the days within it.
    - DoBear books the parts in order and shows the times under your message, so don't give days or times. Say in one or two sentences what the parts cover. If the whole can't fit before the due date or in the goal's remaining hours, say that in one more.
    - Keep to season.notDoing. Ask one short question only when you can't tell what the work is for.
    - "Add a task: …" is one create, however big; you may offer to break it down. Parts they name themselves are split.
    """#
}
