import DoBearCore
import DoBearPlanner
import SwiftUI

/// What a new protected window starts with.
struct ProtectedSeed: Identifiable, Hashable {
  let id = UUID()
  var start: Date
  var end: Date
  var goalId: UUID? = nil
  var milestoneId: UUID? = nil
  var taskId: UUID? = nil
  /// Set when "Make protected" converts an existing block.
  var replacing: Block? = nil

  /// Default: the next whole hour on `day` for two hours.
  static func on(_ day: Date, calendar cal: Calendar) -> ProtectedSeed {
    let now = AppClock.now
    let base = cal.isDate(day, inSameDayAs: now) ? now : cal.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
    let hour = cal.dateInterval(of: .hour, for: base)!.end
    let start = cal.isDate(day, inSameDayAs: now) ? hour : base
    return .init(start: start, end: start.addingTimeInterval(2 * 3600))
  }
}

/// "Protected time": a window the planner fills first, optionally scoped to a goal, milestone or task,
/// optionally repeating weekly on chosen weekdays.
struct ProtectedTimeSheet: View {
  let seed: ProtectedSeed
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @Environment(\.dismiss) private var dismiss
  @State private var day = AppClock.now
  @State private var start = AppClock.now
  @State private var end = AppClock.now
  @State private var kind = ScopeKind.any
  @State private var goalId: UUID?
  @State private var milestoneId: UUID?
  @State private var taskId: UUID?
  @State private var query = ""
  @State private var releasesUnusedTime = false
  @State private var blockingPresetID: UUID?
  @State private var weekdays: Set<Int> = []
  @State private var askScope = false

  /// The repeating rule behind the block being edited, if any.
  private var rule: ProtectedRule? { seed.replacing.flatMap { ProtectedWindows.rule(for: $0, in: store.data) } }
  private var editingProtected: Bool { seed.replacing?.kind == .protected }

  enum ScopeKind: String, CaseIterable, Hashable { case any = "Any", goal = "Goal", milestone = "Milestone", task = "Task" }

  private var milestoneOptions: [(id: UUID, label: String)] {
    store.goals.flatMap { g in
      MilestoneRules.ordered(store.milestones, goal: g.id).filter { !$0.isDone }.map { (id: $0.id, label: g.title.menuTitle(18) + " › " + $0.title.menuTitle(24)) }
    }
  }

  /// Open tasks matching the search; the chosen task stays listed first even if it no longer matches.
  private var taskOptions: [TaskItem] {
    var list = ProtectedWindows.taskTargets(store.tasks, query: query)
    if let id = taskId, let t = store.task(id) {
      list.removeAll { $0.id == id }
      list.insert(t, at: 0)
    }
    return list
  }

  /// The scope key saved with the window: "g:", "m:" or "t:" plus an id, or "none".
  private var scope: String {
    switch kind {
    case .any: return "none"
    case .goal: return goalId.map { "g:" + $0.uuidString } ?? "none"
    case .milestone: return milestoneId.map { "m:" + $0.uuidString } ?? "none"
    case .task: return taskId.map { "t:" + $0.uuidString } ?? "none"
    }
  }
  private var scopeIncomplete: Bool { kind != .any && scope == "none" }

  var body: some View {
    SheetChrome(title: seed.replacing?.kind == .protected ? "Edit protected time" : "Protected time", width: 420, close: { dismiss() }, draft: true) {
      VStack(alignment: .leading, spacing: 12) {
        row("Date") { JournalDateButton(date: $day, showsTime: false); Spacer(minLength: 0) }
        row("Time") {
          DatePicker("", selection: $start, displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
          Text("–").foregroundStyle(Theme.faint)
          DatePicker("", selection: $end, displayedComponents: .hourAndMinute).labelsHidden().fixedSize()
          Spacer(minLength: 0)
        }
        row("For") {
          SegmentedPills(values: ScopeKind.allCases, selection: $kind, size: .small) { $0.rawValue }.fixedSize()
          Spacer(minLength: 0)
        }
        scopeDetail
        Toggle("Let other tasks use unused time", isOn: $releasesUnusedTime)
        BlockListPicker(label: "Block list during this window", selection: $blockingPresetID,
                        presets: store.settings.focus.presets, labelsHidden: false)
        if !editingProtected || rule != nil { row("Repeat") {
          HStack(spacing: 4) {
            ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { wd in
              let on = weekdays.contains(wd)
              Button(String(env.calendar.veryShortWeekdaySymbols[wd - 1])) {
                if on { weekdays.remove(wd) } else { weekdays.insert(wd) }
              }
              .buttonStyle(.ds(on ? .primary : .secondary, size: .small))
            }
          }
          Spacer(minLength: 0)
        } }
        if rule != nil {
          Text("Repeats every week until you remove it. Changes can apply to this one or to all repeats.")
            .font(Theme.Font.caption).foregroundStyle(Theme.muted)
        } else if !weekdays.isEmpty {
          Text("Repeats every week until you remove it.").font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
    } footer: {
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.buttonStyle(.ds(.ghost))
        Button(editingProtected ? "Save" : "Protect") { if rule != nil { askScope = true } else { save() } }
          .buttonStyle(.ds(.primary)).keyboardShortcut(.return)
          .disabled(minute(end) == minute(start) || scopeIncomplete)
      }
    }
    .confirmationDialog("Change repeating protected time", isPresented: $askScope, titleVisibility: .visible) {
      Button("Only this one") { saveThisOne() }
      Button("All repeats") { saveAll() }.disabled(weekdays.isEmpty)
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("“All repeats” changes every upcoming window from now on. Past ones stay as they were.")
    }
    .onAppear {
      day = seed.start; start = seed.start; end = seed.end
      releasesUnusedTime = seed.replacing?.releasesUnusedTime == true
      blockingPresetID = seed.replacing?.blockingPresetID
      goalId = seed.goalId ?? store.goals.first?.id
      milestoneId = seed.milestoneId ?? milestoneOptions.first?.id
      taskId = seed.taskId
      if let r = rule { weekdays = r.weekdays }
      if seed.taskId != nil { kind = .task }
      else if seed.milestoneId != nil { kind = .milestone }
      else if seed.goalId != nil { kind = .goal }
    }
  }

  @ViewBuilder private var scopeDetail: some View {
    switch kind {
    case .any: EmptyView()
    case .goal:
      row("") {
        Picker("Goal", selection: $goalId) {
          ForEach(store.goals) { Text($0.title.menuTitle()).tag(Optional($0.id)) }
        }
        .dsMenu()
        Spacer(minLength: 0)
      }
    case .milestone:
      row("") {
        Picker("Milestone", selection: $milestoneId) {
          ForEach(milestoneOptions, id: \.id) { Text($0.label).tag(Optional($0.id)) }
        }
        .dsMenu()
        .disabled(milestoneOptions.isEmpty)
        Spacer(minLength: 0)
      }
    case .task:
      row("") {
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.faint)
            TextField("Search tasks", text: $query).textFieldStyle(.plain).font(Theme.Font.ui)
          }
          .padding(.horizontal, 8).frame(height: 26)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          let options = taskOptions
          ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 1) {
              ForEach(options.prefix(60)) { t in taskRow(t) }
              if options.isEmpty {
                Text("No open tasks").font(Theme.Font.ui).foregroundStyle(Theme.faint).padding(8)
              }
            }
          }
          .frame(height: 150)
          .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.line, lineWidth: 1) }
        }
      }
    }
  }

  private func taskRow(_ t: TaskItem) -> some View {
    let on = taskId == t.id
    let goal = store.goal(t.goalId)
    return Button { taskId = t.id } label: {
      HStack(spacing: 7) {
        GoalDot(color: goal.map { Theme.goal($0.colorIndex).solid } ?? Theme.line2, size: 7)
        Text(t.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
        Spacer(minLength: 4)
        if on { Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.ink2) }
      }
      .padding(.horizontal, 8).frame(height: 26)
      .background(on ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(on ? .isSelected : [])
  }

  private func row<C: View>(_ label: String, @ViewBuilder _ content: () -> C) -> some View {
    HStack(spacing: 10) {
      Text(label).font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted).frame(width: 56, alignment: .leading)
      content()
    }
  }

  private var window: DateInterval { Self.window(day: day, start: start, end: end, calendar: env.calendar) }

  /// The chosen times on `day`; an end at or before the start is on the next day, as in repeating windows.
  static func window(day: Date, start: Date, end: Date, calendar cal: Calendar) -> DateInterval {
    func on(_ day: Date, _ time: Date) -> Date {
      let c = cal.dateComponents([.hour, .minute], from: time)
      return cal.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: day) ?? day
    }
    let from = on(day, start), to = on(day, end)
    let next = to > from ? to : on(cal.date(byAdding: .day, value: 1, to: day) ?? day, end)
    return DateInterval(start: from, end: max(from, next))
  }

  private func save() {
    let block = edited(seed.replacing)
    if let old = seed.replacing, old.kind == .protected {
      env.apply(.edit, before: old, after: block, reason: "Edit protected time")
      dismiss()
      return
    }
    saveNew(block)
  }

  /// The block as the sheet describes it (a new one, or `old` with the sheet's time, scope and options).
  private func edited(_ old: Block?) -> Block {
    var block = old.map { b -> Block in
      if b.kind == .protected { return b }
      var p = Block(title: "Protected", kind: .protected, start: b.start, end: b.end)
      p.areaId = b.areaId
      return p
    } ?? Block(title: "Protected", kind: .protected, start: window.start, end: window.end)
    block.start = window.start; block.end = window.end
    block.releasesUnusedTime = releasesUnusedTime ? true : nil
    block.blockingPresetID = blockingPresetID
    block.protectedGoalId = nil
    block.protectedMilestoneId = nil
    block.protectedTaskId = nil
    block.goalId = nil
    let parts = scope.split(separator: ":", maxSplits: 1)
    if parts.count == 2, let id = UUID(uuidString: String(parts[1])) {
      switch parts[0] {
      case "g": block.protectedGoalId = id; block.goalId = id
      case "m":
        block.protectedMilestoneId = id
        block.goalId = store.milestones.first { $0.id == id }?.goalId
      case "t":
        block.protectedTaskId = id
        block.goalId = store.task(id)?.goalId
      default: break
      }
    }
    block.title = ProtectedWindows.label(block, goals: store.goals, milestones: store.milestones, tasks: store.tasks)
    return block
  }

  private func saveNew(_ block: Block) {
    if weekdays.isEmpty {
      var ops = [ChangeOp(kind: .add, before: nil, after: block, reason: "Protected time")]
      if let old = seed.replacing { ops.insert(ChangeOp(kind: .remove, before: old, after: nil, reason: "Made protected"), at: 0) }
      env.applyChangeSet(ChangeSet(source: .user, title: "Protect time", ops: ops))
      dismiss()
      return
    }
    // Repeating: saved as a rule; its blocks are filled in for the weeks ahead and keep rolling forward.
    let now = AppClock.now
    var newRule = ProtectedRule(weekdays: weekdays, startMinute: minute(start), endMinute: minute(end),
                                startDay: env.calendar.startOfDay(for: day), now: now)
    fill(&newRule, from: block)
    let replaced = seed.replacing?.id
    store.mutate { d in
      if let id = replaced, let i = d.blocks.firstIndex(where: { $0.id == id }) { d.blocks[i].deletedAt = now; d.blocks[i].updatedAt = now }
      d.protectedRules = (d.protectedRules ?? []) + [newRule]
      ProtectedWindows.sync(&d, now: now, calendar: env.calendar)
    }
    env.mirror([])
    dismiss()
  }

  /// The edited window as a standalone block; the rule skips its day from now on.
  private func saveThisOne() {
    guard let old = seed.replacing else { return }
    let edited = edited(old)
    store.mutate { d in
      ProtectedWindows.detach(old.id, in: &d, now: AppClock.now, calendar: env.calendar)
      if let i = d.blocks.firstIndex(where: { $0.id == old.id }) {
        var b = edited; b.seriesId = nil; b.seriesDay = nil; b.updatedAt = AppClock.now; d.blocks[i] = b
      }
    }
    env.mirror([])
    dismiss()
  }

  /// Changes the rule: every upcoming window follows; past and in-progress ones stay.
  private func saveAll() {
    guard var r = rule, let old = seed.replacing else { return }
    let now = AppClock.now
    r.weekdays = weekdays
    r.startMinute = minute(start); r.endMinute = minute(end)
    fill(&r, from: edited(old))
    r.updatedAt = now
    let updated = r
    store.mutate { d in
      if let i = d.protectedRules?.firstIndex(where: { $0.id == updated.id }) { d.protectedRules![i] = updated }
      ProtectedWindows.sync(&d, now: now, calendar: env.calendar)
    }
    env.mirror([])
    dismiss()
  }

  private func minute(_ time: Date) -> Int {
    let c = env.calendar.dateComponents([.hour, .minute], from: time)
    return (c.hour ?? 0) * 60 + (c.minute ?? 0)
  }

  private func fill(_ r: inout ProtectedRule, from b: Block) {
    r.protectedGoalId = b.protectedGoalId; r.protectedMilestoneId = b.protectedMilestoneId; r.protectedTaskId = b.protectedTaskId
    r.releasesUnusedTime = b.releasesUnusedTime; r.blockingPresetID = b.blockingPresetID
  }
}

/// A protected window drawn as a background band in a day column: outline and subtle hatch, goal colour when
/// scoped, neutral otherwise (never indigo). Task blocks placed inside lay over it.
struct ProtectedBand: View {
  let block: Block
  let title: String
  let colorIndex: Int?
  let height: CGFloat
  @EnvironmentObject var env: AppEnvironment
  var tint: Color { colorIndex.map { Theme.goal($0).solid } ?? Theme.ink2 }
  var body: some View {
    ZStack(alignment: .bottomLeading) {
      RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.opacity(0.06))
      Hatch().opacity(0.5).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .strokeBorder(tint.opacity(0.55), lineWidth: 1)
      if height >= 16 {
        HStack(spacing: 4) {
          Image(systemName: "lock.shield").font(.system(size: 9, weight: .semibold))
          Text(title + " " + CalendarTileTime.range(block.start, block.end)).lineLimit(1)
        }
        .font(Theme.Font.caption).foregroundStyle(colorIndex.map { Theme.goal($0).text } ?? Theme.muted)
        .padding(.horizontal, 8).padding(.bottom, 3)
      }
    }
    .frame(height: height)
    .contextMenu {
      Button("Edit protected time") {
        Workspace.shared.newProtected = ProtectedSeed(start: block.start, end: block.end,
          goalId: block.protectedGoalId, milestoneId: block.protectedMilestoneId,
          taskId: block.protectedTaskId, replacing: block)
      }
      if ProtectedWindows.rule(for: block, in: env.store.data) != nil {
        Button("Remove this one") {
          env.store.mutate { d in
            ProtectedWindows.detach(block.id, in: &d, now: AppClock.now, calendar: env.calendar)
            if let i = d.blocks.firstIndex(where: { $0.id == block.id }) { d.blocks[i].deletedAt = AppClock.now; d.blocks[i].updatedAt = AppClock.now }
          }
          env.mirror([])
        }
        Button("Remove all repeats") { ProtectedActions.removeRule(of: block, env: env) }
      } else {
        Button("Remove protection") { env.apply(.remove, before: block, after: nil, reason: "Remove protection") }
      }
    }
    .accessibilityElement(children: .combine)
    .accessibilityLabel(title)
  }
}

/// Removing a repeating window: the rule ends, every upcoming window goes, past ones stay as a record. One undo step.
@MainActor enum ProtectedActions {
  static func removeRule(of block: Block, env: AppEnvironment) {
    guard let id = block.seriesId else { return }
    let now = AppClock.now
    env.store.mutate { d in
      if let i = d.protectedRules?.firstIndex(where: { $0.id == id }) {
        d.protectedRules![i].deletedAt = now; d.protectedRules![i].updatedAt = now
      }
      ProtectedWindows.sync(&d, now: now, calendar: env.calendar)
      // The window right-clicked goes too, even if it has already started.
      if let i = d.blocks.firstIndex(where: { $0.id == block.id && $0.deletedAt == nil }) { d.blocks[i].deletedAt = now; d.blocks[i].updatedAt = now }
    }
    env.mirror([])
  }
}
