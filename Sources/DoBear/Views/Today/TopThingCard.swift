import DoBearCore
import DoBearPlanner
import SwiftUI

/// Rule-based Top Thing helpers shared by the card, goal detail and reviews (round 7a).
@MainActor enum TopThingLogic {
  static func today(_ env: AppEnvironment) -> DateInterval { env.todaySpan }

  static func current(_ env: AppEnvironment) -> TaskItem? {
    let day = today(env)
    return env.store.tasks.first { $0.topThingDay.map(day.includes) == true }
  }

  /// Q3: the most urgent item to offer next to the goal pick (oldest overdue, else nearest deadline), excluding `current`.
  static func urgentPick(_ env: AppEnvironment, excluding current: UUID?) -> TopThingSuggester.Suggestion? {
    let store = env.store
    let removed = Set(store.data.goals.filter(\.isDeleted).map(\.id))
    let tasks = removed.isEmpty ? store.tasks : store.tasks.filter { $0.goalId.map { !removed.contains($0) } ?? true }
    return TopThingSuggester.urgent(goals: store.goals, milestones: store.data.milestones, tasks: tasks, today: AppClock.now,
                                    calendar: env.calendar, exclude: current.map { [$0] } ?? [], blocks: store.blocks, leavePastEventsAlone: store.settings.planner.leavePastEventsAlone)
  }

  static func suggest(_ env: AppEnvironment, exclude: Set<UUID> = [], onlyGoal: UUID? = nil, on day: Date = AppClock.now) -> TopThingSuggester.Suggestion? {
    let store = env.store
    // Work from a season that hasn’t started is never suggested for the day. A goal’s own page still shows its next step.
    let goals = store.goals.filter { (onlyGoal == nil ? !isEarly($0, on: day, env: env) : $0.id == onlyGoal) && (env.displayedSeason == nil || $0.seasonId == env.displayedSeason?.id) }
    var progress = [UUID: (progress: Double, expected: Double)]()
    for g in goals { let t = GoalMetrics.trajectory(g, env: env); progress[g.id] = (t.progressFraction, t.isBehind ? t.expectedFraction : min(t.expectedFraction, t.progressFraction)) }
    var candidates = goals
    if let onlyGoal, var g = candidates.first(where: { $0.id == onlyGoal }) { g.priority = .must; candidates = [g] }
    // Tasks under a deleted goal never surface (the store's goal list hides tombstones).
    let removed = Set(store.data.goals.filter(\.isDeleted).map(\.id))
    let tasks = removed.isEmpty ? store.tasks : store.tasks.filter { $0.goalId.map { !removed.contains($0) } ?? true }
    return TopThingSuggester.suggest(goals: candidates, milestones: store.data.milestones, tasks: tasks, progress: progress,
                                     today: AppClock.now, freeMinutes: DayLoad(day: env.todayWorkDay, env: env).roomForWork,
                                     calendar: env.calendar, exclude: exclude, blocks: store.blocks, leavePastEventsAlone: store.settings.planner.leavePastEventsAlone)
  }

  /// The goal belongs to a season that starts after `day`, and none of its work was brought forward to `day` or before.
  static func isEarly(_ goal: Goal, on day: Date, env: AppEnvironment) -> Bool {
    env.store.data.seasons.contains { season in
      !season.isDeleted && season.id == goal.seasonId && season.start > day
        && !env.store.blocks.contains { $0.goalId == goal.id && $0.start < min(season.start, today(env).end) }
    }
  }

  static func reason(for task: TaskItem, env: AppEnvironment) -> String? {
    // A prerequisite picked for a locked task explains itself.
    if let locked = env.store.tasks.first(where: { ($0.dependsOn ?? []).contains(task.id) && !$0.isDone }) {
      return "Unblocks " + locked.title
    }
    if let goal = env.store.goal(task.goalId), !goal.isDeleted {
      let t = GoalMetrics.trajectory(goal, env: env)
      return TopThingSuggester.goalReason(goal, t.isBehind ? (t.progressFraction, t.expectedFraction) : nil)
    }
    if let due = task.dueDate, due < today(env).start { return "Overdue since " + TimeFormat.weekday(due) }
    return nil
  }

  /// The task the morning auto-pick chose today, if it is still the Top Thing. A manual choice clears it.
  static let autoTaskKey = "topThing.autoTask"
  static func isAutoPicked(_ task: TaskItem?) -> Bool {
    guard let task else { return false }
    return UserDefaults.standard.string(forKey: autoTaskKey) == task.id.uuidString
  }

  /// Makes `taskId` today's Top Thing (one undo step). `auto` marks it as the morning suggestion.
  static func set(_ taskId: UUID?, env: AppEnvironment, auto: Bool = false) {
    UserDefaults.standard.set(auto ? taskId?.uuidString : nil, forKey: autoTaskKey)
    let day = today(env)
    env.store.mutate { d in
      for i in d.tasks.indices where d.tasks[i].topThingDay.map(day.includes) == true || d.tasks[i].id == taskId {
        d.tasks[i].topThingDay = d.tasks[i].id == taskId ? day.start : nil
        d.tasks[i].updatedAt = AppClock.now
      }
    }
  }

  static let autoKey = "topThing.autoDay"
  /// Each morning, if none is set, the suggestion becomes the Top Thing. Runs once per day, so clearing it sticks.
  @discardableResult static func autoPick(_ env: AppEnvironment) -> Bool {
    let day = today(env).start
    let stamp = ISO8601DateFormatter().string(from: day)
    // An earlier automatic pick from a season that hasn’t started makes way for a better one.
    if let task = current(env), isAutoPicked(task), let goal = env.store.goal(task.goalId), isEarly(goal, on: AppClock.now, env: env) {
      UserDefaults.standard.set(stamp, forKey: autoKey)
      set(suggest(env)?.taskId, env: env, auto: true)
      return true
    }
    guard UserDefaults.standard.string(forKey: autoKey) != stamp else { return false }
    UserDefaults.standard.set(stamp, forKey: autoKey)
    // A new day: one already set for it was chosen in a review, even when yesterday's suggestion was the same task.
    UserDefaults.standard.removeObject(forKey: autoTaskKey)
    guard current(env) == nil, let s = suggest(env) else { return false }
    set(s.taskId, env: env, auto: true)
    return true
  }

  /// Open tasks for the picker: today's (scheduled or due) first, then the rest by due date. Filtered by `query`.
  static func choices(_ env: AppEnvironment, query: String = "") -> [TaskItem] {
    let day = today(env)
    let ids = Set(env.store.blocks(in: day).compactMap(\.taskId))
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    let open = env.store.tasks.filter { !$0.isDone && TaskRules.status($0, now: AppClock.now) != .waiting }
      .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.notes.lowercased().contains(q) }
    func rank(_ t: TaskItem) -> Int {
      if t.topThingDay.map(day.includes) == true { return 0 }
      if ids.contains(t.id) || t.dueDate.map({ $0 < day.end }) == true { return 1 }
      return 2
    }
    return open.sorted {
      let (a, b) = (rank($0), rank($1))
      if a != b { return a < b }
      return ($0.dueDate ?? .distantFuture, $0.createdAt) < ($1.dueDate ?? .distantFuture, $1.createdAt)
    }
  }

  /// Next free slot today or later this week, as a reviewed-free user ChangeSet (undoable).
  static func schedule(_ task: TaskItem, env: AppEnvironment) -> Bool {
    let start = AppClock.now
    let range = DateInterval(start: start, end: env.calendar.date(byAdding: .day, value: 7, to: start)!)
    guard let candidate = FindTime.candidates(for: task, input: env.liveInput(range), limit: 1).first else { return false }
    let ops = candidate.chunks.map { w in
      var block = Block(title: task.title, taskId: task.id, goalId: task.goalId, start: w.start, end: w.end)
      if let part = TaskParts.remaining(task) { TaskParts.link(&block, to: part, of: task) }
      return ChangeOp(kind: .add, before: nil, after: block, reason: candidate.reason)
    }
    env.applyChangeSet(.init(source: .user, title: "Schedule " + task.title, ops: ops))
    return true
  }
}

/// Today's Top Thing: prominent and gold, with a reason line, drag handle and Schedule. Completion is a calm check-state transition.
struct TopThingCard: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var choosing = false
  @State private var skipped: Set<UUID> = []
  @Environment(\.flatSurfaces) private var flat
  @State private var note: String?

  var body: some View {
    let current = TopThingLogic.current(env)
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        Image(systemName: "star.fill").font(Theme.Font.topThingStar)
        SectionHeader(title: "Top Thing", color: Theme.topThingText)
        Spacer(minLength: 6)
        if TopThingLogic.isAutoPicked(current), !(current?.isDone ?? false) {
          Text("Suggested").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.topThingText.opacity(0.8))
            .fixedSize()
        }
        if current != nil {
          Button { choosing = true } label: {
            Text("Change")
          }
          .buttonStyle(.ds(.secondary)).fixedSize()
          .help("Change today’s Top Thing").accessibilityLabel("Change Top Thing")
        }
      }
      .foregroundStyle(Theme.topThingText)
      if let task = current { filled(task) } else { empty }
    }
    .padding(16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      if !flat {
        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).fill(Theme.topThing)
        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.topThingLine, lineWidth: 1)
      }
    }
    .popover(isPresented: $choosing, arrowEdge: .leading) { TopThingPicker { choosing = false } }
    .onAppear { TopThingLogic.autoPick(env) }
    .animation(DS.animation(Theme.Motion.snappy), value: store.revision)
  }

  @ViewBuilder private func filled(_ task: TaskItem) -> some View {
    HStack(alignment: .top, spacing: 10) {
      Button { toggle(task) } label: {
        ZStack {
          Circle().strokeBorder(Theme.topThingRing, lineWidth: 1.75)
          if task.isDone {
            Circle().fill(Theme.topThingRing).transition(.opacity)
            Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(.white)
              .transition(reduceMotion ? .identity : .scale(scale: 0.6).combined(with: .opacity))
          }
        }
        .animation(reduceMotion ? nil : Theme.Motion.snappy, value: task.isDone)
        .frame(width: 20, height: 20)
        // The ring is only an outline: without this, only the stroke took clicks, not the middle.
        .padding(4)
        .contentShape(Circle())
      }
      .buttonStyle(.plain).padding(-4).pointerStyle(.link).accessibilityLabel(task.isDone ? "Mark not done" : "Mark done")
      VStack(alignment: .leading, spacing: 4) {
        Text(task.title).font(.system(size: 17, weight: .semibold)).tracking(-0.2)
          .foregroundStyle(task.isDone ? Theme.muted : Theme.ink).strikethrough(task.isDone, color: Theme.muted)
          .fixedSize(horizontal: false, vertical: true)
          .navLink("Open \(task.title)") { Workspace.shared.openTask(task.id, env: env) }
        if task.isDone {
          Text("Done").font(Theme.Font.bodyMedium).foregroundStyle(Theme.topThingText)
        } else if let reason = TopThingLogic.reason(for: task, env: env) {
          Text(reason).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(2).help(reason)
        }
      }
      Spacer(minLength: 0)
      if !task.isDone { handle(task) }
    }
    if !task.isDone {
      HStack(spacing: 8) {
        let block = store.blocks.filter { $0.taskId == task.id && $0.end > AppClock.now }.min { $0.start < $1.start }
        if let block {
          Text("Booked " + TimeFormat.dayTime(block.start))
            .font(Theme.Font.body).foregroundStyle(Theme.muted)
        }
        if let note { Text(note).font(Theme.Font.body).foregroundStyle(Theme.muted) }
        Spacer(minLength: 0)
      }
      .padding(.leading, 30)
      // Q3: the morning's second pick. Choosing it makes it the Top Thing; doing nothing keeps the goal pick.
      if TopThingLogic.isAutoPicked(task), let urgent = TopThingLogic.urgentPick(env, excluding: task.id),
         let other = store.task(urgent.taskId) {
        UrgentPickRow(task: other, reason: urgent.reason,
                      earliest: (task.dueDate ?? .distantFuture) > (other.dueDate ?? .distantFuture)) { TopThingLogic.set(other.id, env: env) }
          .padding(.leading, 30)
      }
    }
  }

  private var empty: some View {
    HStack(spacing: 8) {
      Button("Choose a task") { choosing = true }.buttonStyle(.ds(.secondary))
      Spacer()
      if TopThingLogic.suggest(env) != nil {
        Button("Suggest") { pickAnother(nil) }.buttonStyle(.ds(.secondary, size: .small))
      }
    }
  }

  private func handle(_ task: TaskItem) -> some View {
    Image(systemName: "line.3.horizontal").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.topThingText.opacity(0.7))
      .frame(width: 24, height: 24).contentShape(Rectangle())
      .pointerStyle(.grabIdle).help("Drag to the calendar")
      .onDrag {
        CalendarDrag.shared.begin("task:" + task.id.uuidString, title: task.title, minutes: max(5, TaskRules.remainingMinutes(task)),
                                  goalIndex: store.goal(task.goalId)?.colorIndex ?? 7)
      } preview: {
        Text(task.title).font(Theme.Font.uiMedium).padding(.horizontal, 12).frame(height: 30).floating(radius: 8)
      }
  }

  private func toggle(_ task: TaskItem) {
    let finishing = !task.isDone
    Actions.setDone(finishing, task: task, store: store)
  }

  private func pickAnother(_ task: TaskItem?) {
    if let task { skipped.insert(task.id) }
    let next = TopThingLogic.suggest(env, exclude: skipped) ?? (skipped.isEmpty ? nil : { skipped = task.map { [$0.id] } ?? []; return TopThingLogic.suggest(env, exclude: skipped) }())
    guard let next else { note = "No other task fits today"; return }
    note = nil
    TopThingLogic.set(next.taskId, env: env, auto: true)
  }
}

/// "Due first: Pay the bill", "Overdue since Mon" and Pick, under the goal pick.
struct UrgentPickRow: View {
  let task: TaskItem
  let reason: String
  /// True when nothing open is due before it, the current Top Thing included.
  var earliest = false
  let pick: () -> Void
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "exclamationmark.circle").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.warnText)
      VStack(alignment: .leading, spacing: 1) {
        Text((earliest ? "Due first: " : "") + task.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(1)
        Text(reason).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
      }
      Spacer(minLength: 6)
      Button("Pick", action: pick).buttonStyle(.ds(.secondary, size: .small)).fixedSize()
        .accessibilityLabel("Make \(task.title) the Top Thing")
    }
    .padding(8)
    .background(Theme.surface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
}

/// Searchable list of open tasks; picking one makes it today's Top Thing.
struct TopThingPicker: View {
  var close: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var query = ""

  var body: some View {
    let day = TopThingLogic.today(env)
    let list = Array(TopThingLogic.choices(env, query: query).prefix(40))
    let current = TopThingLogic.current(env)
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.faint)
        TextField("Search open tasks", text: $query).textFieldStyle(.plain).font(Theme.Font.ui)
          .onSubmit { if let first = list.first { pick(first.id) } }
      }
      .padding(.horizontal, 8).frame(height: 28)
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      if list.isEmpty {
        Text("No open tasks").font(Theme.Font.body).foregroundStyle(Theme.muted).padding(8)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(list) { task in
            Button { pick(task.id) } label: {
              HStack(spacing: 8) {
                Text(task.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(2)
                  .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if task.topThingDay.map(day.includes) == true {
                  Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.topThingText)
                } else if let due = task.dueDate {
                  Text(TimeFormat.date(due)).font(Theme.Font.number(11, .regular))
                    .foregroundStyle(Theme.faint).fixedSize()
                }
              }
              .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
              .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle(radius: 6))
          }
        }
      }
      .frame(maxHeight: 300)
      if current != nil {
        Hairline()
        Button { TopThingLogic.set(nil, env: env); close() } label: {
          Text("Clear Top Thing").font(Theme.Font.ui).foregroundStyle(Theme.muted)
            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle(radius: 6))
      }
    }
    .padding(8).frame(width: 300).doBearAppearance()
    .onExitCommand(perform: close)
  }

  private func pick(_ id: UUID) {
    TopThingLogic.set(id, env: env)
    close()
  }
}
