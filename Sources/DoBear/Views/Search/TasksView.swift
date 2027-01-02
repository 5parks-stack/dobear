import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Persisted Tasks-section choices

enum TasksPrefs {
  /// Legacy "tasks" | "notes" (Notes is its own tab now; kept so old defaults stay readable).
  static let mode = "tasks.mode"
  /// Rail selection: "" = all, "inbox", "today", "upcoming", "overdue", "completed", otherwise a TaskList uuid.
  static let list = "tasks.list"
  /// Upcoming › "Show events" (off by default).
  static let upcomingEvents = "tasks.upcomingEvents"
  /// Comma-separated ids of collapsed lists in the rail.
  static let collapsed = "tasks.collapsedLists"
  static let group = "tasks.group"
}

enum TaskGrouping: String, CaseIterable, Identifiable {
  case none, list, tag, goal, due
  var id: String { rawValue }
  var title: String { self == .none ? "None" : rawValue.capitalized }
}

/// Task lists (nested via `TaskList.parentId`, see `TaskListTree`) for the Tasks rail and menus.
@MainActor enum TaskLists {
  /// Live lists in display order (depth-first, parents before children).
  static func all(_ store: DataStore) -> [TaskList] {
    TaskListTree.flattened(store.data.taskLists ?? []).map(\.list)
  }
  static func raw(_ store: DataStore) -> [TaskList] { store.data.taskLists ?? [] }
  static func upsert(_ list: TaskList, store: DataStore) {
    store.mutate { d in
      var l = list; l.updatedAt = Date()
      var arr = d.taskLists ?? []
      if let i = arr.firstIndex(where: { $0.id == l.id }) { arr[i] = l } else { arr.append(l) }
      d.taskLists = arr
    }
  }
  static func create(_ name: String, parent: UUID? = nil, store: DataStore) -> TaskList {
    let lists = raw(store)
    let siblings = TaskListTree.children(of: parent, in: lists)
    let l = TaskList(name: name, colorIndex: lists.filter { !$0.isDeleted }.count % 8, order: (siblings.map(\.order).max() ?? -1) + 1,
                     parentId: parent)
    upsert(l, store: store)
    return l
  }
  /// Tombstones the list; sub-lists and tasks move up to its parent (one undo step).
  static func delete(_ id: UUID, store: DataStore) {
    store.mutate { d in
      let r = TaskListTree.delete(id, lists: d.taskLists ?? [], tasks: d.tasks)
      d.taskLists = r.lists
      d.tasks = r.tasks
    }
  }
  static func move(_ id: UUID, by delta: Int, store: DataStore) {
    store.mutate { d in d.taskLists = TaskListTree.move(id, by: delta, in: d.taskLists ?? []) }
  }
  /// Nests `id` under `parent` (nil = top level). Returns false when it would make a cycle.
  @discardableResult static func nest(_ id: UUID, under parent: UUID?, store: DataStore) -> Bool {
    guard let next = TaskListTree.nest(id, under: parent, in: raw(store)) else { return false }
    store.mutate { d in d.taskLists = next }
    return true
  }
  /// "Uni › Maths" for menus.
  static func path(_ id: UUID, store: DataStore) -> String { TaskListTree.path(id, in: raw(store)) }
  /// Ids of the list and every sub-list under it.
  static func scope(_ id: UUID, store: DataStore) -> Set<UUID> { TaskListTree.descendants(of: id, in: raw(store)).union([id]) }
}

/// Completion that honours either/or groups (one undo step).
@MainActor enum TaskFlow {
  /// The single completion path: either/or rules, linked calendar blocks, one undo step.
  static func toggle(_ task: TaskItem, store: DataStore) {
    let current = store.task(task.id) ?? task
    setDone(!current.isDone, task: current, store: store)
  }
  static func setDone(_ done: Bool, task: TaskItem, store: DataStore) {
    let now = AppClock.now
    guard !TaskRules.setDone(task.id, done: done, tasks: store.tasks, blocks: store.blocks, now: now).tasks.isEmpty else { return }
    var cascade: [MilestoneRules.Change] = []
    withAnimation(DS.animation(Theme.Motion.list)) {
      // Task, linked blocks, milestones and goal in one mutate: one undo step reverses all of it.
      store.mutate { d in
        cascade = CompletionFlow.setTaskDone(task.id, done: done, in: &d, now: now, cascade: MilestoneAutoCompleter.enabled)
      }
    }
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
  }
  /// Saves edited tasks and runs the milestone/goal cascade in the same undo step.
  static func save(_ tasks: [TaskItem], store: DataStore) {
    var cascade: [MilestoneRules.Change] = []
    store.mutate { d in
      for t in tasks {
        if let i = d.tasks.firstIndex(where: { $0.id == t.id }) { var t = t; t.updatedAt = Date(); d.tasks[i] = t }
      }
      cascade = MilestoneAutoCompleter.cascade(&d, now: AppClock.now)
    }
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
  }
  static func setPartDone(_ done: Bool, taskId: UUID, partId: UUID, store: DataStore) {
    guard var task = store.task(taskId), let i = task.subtasks.firstIndex(where: { $0.id == partId }),
          task.subtasks[i].isDone != done else { return }
    let wasDone = task.isDone
    let now = AppClock.now
    TaskParts.setDone(&task.subtasks[i], done, now: now)
    TaskParts.updateParent(&task, now: now)
    let siblings = wasDone == task.isDone ? [] : TaskRules.toggle(taskId, in: store.tasks, now: now).filter { $0.id != taskId }
    save([task] + siblings, store: store)
  }

  /// "Make into task" on an owner part: new task, moved blocks and sessions, shrunk parent, cascade, one undo step.
  @discardableResult static func makeTask(fromPart partId: UUID, taskId: UUID, store: DataStore, env: AppEnvironment) -> UUID? {
    guard let task = store.task(taskId), SubtaskPromotion.canPromote(partId: partId, of: task) else { return nil }
    let now = AppClock.now
    var made: UUID?
    var cascade: [MilestoneRules.Change] = []
    withAnimation(DS.animation(Theme.Motion.list)) {
      store.mutate { d in
        made = SubtaskPromotion.promote(partId: partId, taskId: taskId, in: &d, now: now)
        if made != nil { cascade = MilestoneAutoCompleter.cascade(&d, now: now) }
      }
    }
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
    // Moved blocks carry the new task's title in the DoBear calendar.
    env.mirror([])
    return made
  }

  static func setKeepWhole(_ keepWhole: Bool, taskId: UUID, store: DataStore) {
    guard var task = store.task(taskId), (task.keepWhole == true) != keepWhole else { return }
    task.keepWhole = keepWhole ? true : nil
    store.upsert(task, in: \.tasks)
  }

  /// Partly done (nil clears). Reopens a done task (and its linked blocks and cascade) in one undo step.
  static func setProgress(_ progress: Double?, task: TaskItem, store: DataStore) {
    let current = store.task(task.id) ?? task
    let now = AppClock.now
    var updated = TaskRules.setProgress(current, progress)
    // Round 2: the share is of the allocated time (a stretched block counts), so "left" matches Replan and goal hours.
    if updated.progress != nil { updated.estimateMinutes = TimeCredit.allocatedMinutes(current, blocks: store.blocks) }
    guard updated != current else { return }
    let restored = current.isDone ? TaskRules.toggle(current.id, in: store.tasks, now: now).filter { $0.id != current.id } : []
    let blocks = current.isDone ? TaskRules.syncedBlocks(for: [updated] + restored, blocks: store.blocks, now: now) : []
    var cascade: [MilestoneRules.Change] = []
    withAnimation(DS.animation(Theme.Motion.list)) {
      store.mutate { d in
        for var task in [updated] + restored {
          if let i = d.tasks.firstIndex(where: { $0.id == task.id }) { task.updatedAt = now; d.tasks[i] = task }
        }
        for b in blocks { if let i = d.blocks.firstIndex(where: { $0.id == b.id }) { d.blocks[i] = b } }
        cascade = MilestoneAutoCompleter.cascade(&d, now: now)
      }
    }
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
  }
  /// Focus credit grouped by task, rebuilt once per store revision so rows never scan the store each.
  private static var credit: TimeCredit.Index?
  private static var creditRev = -1
  static func creditIndex(_ store: DataStore) -> TimeCredit.Index {
    if creditRev != store.revision || credit == nil {
      creditRev = store.revision
      credit = TimeCredit.Index(blocks: store.blocks, sessions: store.sessions)
    }
    return credit!
  }
  /// The one progress line for rows, inspector and Today, with focus credit.
  static func progressLine(_ task: TaskItem, store: DataStore) -> TaskProgressLine? {
    TaskProgressLine.make(task, index: creditIndex(store))
  }
  static var byId: [UUID: TaskItem] = [:]
  private static var rev = -1
  static func index(_ store: DataStore) -> [UUID: TaskItem] {
    if rev != store.revision { rev = store.revision; byId = Dictionary(store.tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }) }
    return byId
  }
}

/// "Make Top Thing" for any open task row (checked when it already is today's).
struct MakeTopThingButton: View {
  let task: TaskItem
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    if !task.isDone {
      let isTop = task.topThingDay.map(TopThingLogic.today(env).includes) == true
      Button(isTop ? "Clear Top Thing" : "Make Top Thing") { TopThingLogic.set(isTop ? nil : task.id, env: env) }
    }
  }
}

enum TaskPickerKind: String, Identifiable { case choice, after; var id: String { rawValue } }

/// Right-click menu for task rows.
struct TaskRowMenu: View {
  let task: TaskItem
  @Binding var picker: TaskPickerKind?
  @Binding var waiting: Bool
  var customProgress: Binding<Bool> = .constant(false)
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    Button("Open") { ws.openTask(task.id, env: env) }
    Button(task.isDone ? "Mark not done" : "Mark done") { Actions.toggle(task, store: store) }
    MakeTopThingButton(task: task)
    PartlyDoneMenu(task: task, custom: customProgress)
    if !task.isDone {
      if TaskRules.status(task, now: AppClock.now) == .waiting {
        Button("Unblock") { store.upsert(TaskRules.unblock(task), in: \.tasks) }
      } else {
        Button("Mark waiting…") { waiting = true }
      }
      Button("Make either/or with…") { picker = .choice }
      Button("Do after…") { picker = .after }
      BreakDownButton(task: task)
    }
    let lists = TaskLists.all(store)
    if !lists.isEmpty {
      Menu("Move to list") {
        Button("Unsorted") { var t = task; t.listId = nil; store.upsert(t, in: \.tasks) }
        ForEach(lists) { l in Button(TaskLists.path(l.id, store: store)) { var t = task; t.listId = l.id; store.upsert(t, in: \.tasks) } }
      }
    }
    Button("Add note") { ws.noteEditor = Note(text: "", taskId: task.id, subjectTitle: task.title, goalId: task.goalId) }
    Divider()
    Button("Delete", role: .destructive) { store.trash(task.id, in: \.tasks, what: "Task") }
  }
}

extension View {
  /// Pickers for either/or and dependencies, plus the waiting sheet.
  func taskRelationSheets(task: TaskItem, picker: Binding<TaskPickerKind?>, waiting: Binding<Bool>) -> some View {
    modifier(TaskRelationSheets(task: task, picker: picker, waiting: waiting))
  }
}

struct TaskRelationSheets: ViewModifier {
  let task: TaskItem
  @Binding var picker: TaskPickerKind?
  @Binding var waiting: Bool
  @EnvironmentObject var store: DataStore
  func body(content: Content) -> some View {
    content
      .sheet(item: $picker) { kind in
        let byId = TaskFlow.index(store)
        ItemPicker(title: kind == .choice ? "Either/or with" : "Do after",
                   exclude: [task.id],
                   allowed: { kind == .choice || TaskRules.canDepend(task.id, on: $0.id, byId: byId) },
                   pick: { ref in
                     if case .task(let other) = ref, let o = store.task(other), let me = store.task(task.id) {
                       if kind == .choice {
                         let (a, b) = TaskRules.linkChoice(me, o)
                         TaskFlow.save([a, b], store: store)
                       } else if let t = TaskRules.addingDependency(me, on: other, byId: byId) {
                         TaskFlow.save([t], store: store)
                       }
                     }
                     picker = nil
                   }, close: { picker = nil })
        .doBearAppearance()
      }
      .sheet(isPresented: $waiting) { WaitingSheet(task: task) { waiting = false }.doBearAppearance() }
  }
}

/// "Mark waiting…": on whom, and until when.
struct WaitingSheet: View {
  let task: TaskItem
  let close: () -> Void
  @EnvironmentObject var store: DataStore
  @State private var on = ""
  @State private var hasDate = false
  @State private var until = AppClock.now.addingTimeInterval(2 * 86_400)
  var body: some View {
    SheetChrome(title: "Waiting", eyebrow: task.title, width: 380, close: close, draft: true) {
      VStack(alignment: .leading, spacing: 10) {
        TextField("Waiting on (e.g. a reply)", text: $on).textFieldStyle(.plain).font(Theme.Font.ui).padding(8)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        HStack {
          Text("Resurface").font(Theme.Font.uiMedium)
          DSSwitch(isOn: $hasDate)
          Spacer()
          if hasDate { DatePicker("", selection: $until, displayedComponents: .date).labelsHidden() }
        }
      }
    } footer: {
      Spacer()
      Button("Cancel", action: close).buttonStyle(.ds(.secondary))
      Button("Mark waiting") {
        let t = TaskRules.markWaiting(store.task(task.id) ?? task, on: on, until: hasDate ? AppCalendar.current.startOfDay(for: until) : nil)
        store.upsert(t, in: \.tasks)
        close()
      }
      .buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
    }
    .onAppear { on = task.waitingOn ?? ""; if let u = task.waitingUntil { hasDate = true; until = u } }
    .onExitCommand(perform: close)
  }
}

