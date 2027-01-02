import DoBearCore
import DoBearPlanner
import SwiftUI

// Tasks tab (tasks3 redesign): a slim rail of views and nested lists, one calm list, and an inspector that slides in.

/// Rail keys stored in `TasksPrefs.list`. Anything else is a TaskList uuid.
enum TaskRailKey {
  static let all = "", inbox = "inbox", today = "today", upcoming = "upcoming", overdue = "overdue", completed = "completed"
  /// A list that shows this task: its day, else its own list.
  @MainActor static func home(of id: UUID, env: AppEnvironment) -> String {
    let b = TaskBuckets.current(env)
    guard let task = env.store.task(id), task.habitId == nil else { return all }
    if task.isDone { return completed }
    if b.today.contains(id) { return today }
    if b.overdue.contains(id) { return overdue }
    if b.upcoming.contains(id) { return upcoming }
    return task.listId?.uuidString ?? inbox
  }
  static func title(_ key: String) -> String? {
    switch key {
    case inbox: "Unsorted"
    case today: "Today"
    case upcoming: "Upcoming"
    case overdue: "Overdue"
    case completed: "Completed"
    default: nil
    }
  }
}

/// Which open tasks fall in Inbox / Today / Upcoming / Overdue, plus per-list counts.
/// Memoised per (store revision, clock minute) so the rail costs one pass per change, not per render.
@MainActor enum TaskBuckets {
  struct Snapshot {
    var inbox = Set<UUID>(), today = Set<UUID>(), upcoming = Set<UUID>(), overdue = Set<UUID>()
    var completed = 0
    /// Open tasks per list (own tasks only).
    var perList: [UUID: Int] = [:]
    /// The day an upcoming task lands on (earliest of due date and scheduled block).
    var upcomingDate: [UUID: Date] = [:]
    /// Open tasks whose booked time went by unticked, with that booking. They count as overdue.
    var missed: [UUID: Block] = [:]
  }
  private static var key: (ObjectIdentifier, Int, Int)?
  private static var cached = Snapshot()

  static func current(_ env: AppEnvironment) -> Snapshot {
    let store = env.store
    let minute = Int(AppClock.now.timeIntervalSinceReferenceDate / 60)
    if let k = key, k.0 == ObjectIdentifier(store), k.1 == store.revision, k.2 == minute { return cached }
    key = (ObjectIdentifier(store), store.revision, minute)
    cached = compute(store, calendar: env.calendar, day: env.todayWorkDay, span: env.todaySpan)
    return cached
  }

  /// `day` is the work day Today is about and `span` the time it covers, so just after midnight nothing turns overdue here before it does on Today.
  static func compute(_ store: DataStore, calendar cal: Calendar, day: Date, span: DateInterval) -> Snapshot {
    var s = Snapshot()
    let todayStart = cal.startOfDay(for: day)
    let todayEnd = cal.date(byAdding: .day, value: 1, to: todayStart)!
    let missed = TaskRules.missed(blocks: store.blocks, sessions: store.sessions, now: AppClock.now)
    var firstBlock: [UUID: Date] = [:]
    for b in store.blocks where b.completedAt == nil && b.end > span.start {
      guard let t = b.taskId else { continue }
      if firstBlock[t].map({ b.start < $0 }) ?? true { firstBlock[t] = b.start }
    }
    for t in store.tasks where t.habitId == nil {  // habits live in Habits, not task lists
      if t.isDone { s.completed += 1; continue }
      if t.listId == nil { s.inbox.insert(t.id) } else { s.perList[t.listId!, default: 0] += 1 }
      let due = t.dueDate, block = firstBlock[t.id]
      if let due, due < todayStart { s.overdue.insert(t.id) }
      if let b = missed[t.id] { s.overdue.insert(t.id); s.missed[t.id] = b }
      let inToday = (due.map { $0 >= todayStart && $0 < todayEnd } ?? false)
        || (block.map { $0 < span.end } ?? false)
        || (t.topThingDay.map { cal.isDate($0, inSameDayAs: day) } ?? false)
      if inToday { s.today.insert(t.id); continue }
      let later = [due.flatMap { $0 >= todayEnd ? $0 : nil }, block.flatMap { $0 >= span.end ? $0 : nil }].compactMap { $0 }.min()
      if let later { s.upcoming.insert(t.id); s.upcomingDate[t.id] = later }
    }
    return s
  }
}

/// The Tasks tab: rail, list and (when a task is open) the inspector.
struct TasksView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @AppStorage(TasksPrefs.list) private var key = ""

  var body: some View {
    GeometryReader { geo in
      let inspected = ws.inspectedTask.flatMap { store.task($0) }
      // The rail folds into a menu button on narrow windows, or when the open inspector would squeeze the list.
      let compact = geo.size.width < 860 || (inspected != nil && geo.size.width - Theme.Layout.railWidth - 1 - 321 < 400)
      HStack(spacing: 0) {
        if !compact {
          TasksRail(key: $key).frame(width: Theme.Layout.railWidth)
          Hairline(vertical: true)
        }
        TaskListPane(key: $key, compact: compact)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        if let t = inspected {
          Hairline(vertical: true)
          TaskInspector(task: t).id(t.id)
            .frame(width: 320)
            .transition(.rise(x: 28, y: 0))
        }
      }
      // Keyed on open/closed only, so switching between tasks doesn't slide.
      .motion(value: inspected != nil)
    }
    .background(Theme.surface)
    .onChange(of: env.screen) { if env.screen != .tasks { ws.inspectedTask = nil } }
  }
}

// MARK: - Rail

/// Shared geometry for two-pane screens (Tasks, Notes): the rail's first row is
/// centred on the list pane's title row, and rail rows use the main sidebar's insets.
enum PaneLayout {
  /// Top of the list pane's title row and its height.
  static let headerTop: CGFloat = Theme.Layout.pageTop
  static let headerHeight: CGFloat = Theme.Layout.headerHeight
  /// Rail rows match the sidebar's nav rows: 30 pt tall, 10 pt outer padding, 9 pt inner inset.
  static let rowHeight: CGFloat = 30
  static let railOuter: CGFloat = 10
  static let rowInset: CGFloat = 9
  /// First rail row centred on the title row: 34 + (36 − 30) / 2 = 37.
  static let railTop: CGFloat = headerTop + (headerHeight - rowHeight) / 2
}

struct TasksRail: View {
  @Binding var key: String
  var onPick: (() -> Void)? = nil
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @AppStorage(TasksPrefs.collapsed) private var collapsedRaw = ""
  @State private var naming = false
  @State private var parentForNew: UUID?
  @State private var renaming: TaskList?
  @State private var name = ""
  @State private var dropTarget: String?

  private var collapsed: Set<UUID> { Set(collapsedRaw.split(separator: ",").compactMap { UUID(uuidString: String($0)) }) }

  var body: some View {
    let b = TaskBuckets.current(env)
    let raw = TaskLists.raw(store)
    let rows = TaskListTree.flattened(raw, collapsed: collapsed)
    VStack(alignment: .leading, spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 1) {
          viewRow(TaskRailKey.inbox, "Unsorted", "tray", b.inbox.count)
          viewRow(TaskRailKey.today, "Today", nil, b.today.count)
          viewRow(TaskRailKey.upcoming, "Upcoming", nil, b.upcoming.count)
          viewRow(TaskRailKey.overdue, "Overdue", "exclamationmark.circle", b.overdue.count, alert: true)
          viewRow(TaskRailKey.completed, "Completed", "checkmark.circle", b.completed)
          if !rows.isEmpty {
            Hairline().padding(.horizontal, Col.inset).padding(.vertical, 8)
          }
          ForEach(rows, id: \.list.id) { r in listRow(r.list, depth: r.depth, hasChildren: r.hasChildren, count: count(r.list.id, b, raw)) }
        }
        .padding(.horizontal, PaneLayout.railOuter).padding(.top, PaneLayout.railTop).padding(.bottom, 8)
      }
      .scrollIndicators(.never)
      VStack(alignment: .leading, spacing: 1) {
        Button { parentForNew = nil; name = ""; naming = true } label: {
          railRow(chevron: { Color.clear }, icon: {
            Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
          }, title: Text("List").font(Theme.Font.ui).foregroundStyle(Theme.muted), count: nil, selected: false)
          .contentShape(Rectangle())
        }
        .buttonStyle(RowButtonStyle())
        .help("New list")
      }
      .padding(.horizontal, PaneLayout.railOuter).padding(.bottom, 12).padding(.top, 4)
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Theme.surface2)
    .alert(parentForNew == nil ? "New list" : "New sub-list", isPresented: $naming) {
      TextField("Name", text: $name)
      Button("Create") {
        let n = name.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty {
          let l = TaskLists.create(n, parent: parentForNew, store: store)
          if let p = parentForNew { setCollapsed(p, false) }
          pick(l.id.uuidString)
        }
      }
      Button("Cancel", role: .cancel) {}
    }
    .alert("Rename list", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
      TextField("Name", text: $name)
      Button("Save") {
        let n = name.trimmingCharacters(in: .whitespaces)
        if var l = renaming, !n.isEmpty { l.name = n; TaskLists.upsert(l, store: store) }
        renaming = nil
      }
      Button("Cancel", role: .cancel) { renaming = nil }
    }
    .onChange(of: ws.newListPrompt, initial: true) { if ws.newListPrompt { ws.newListPrompt = false; parentForNew = nil; name = ""; naming = true } }
  }

  /// Open tasks in a list and its collapsed sub-lists (expanded sub-lists show their own counts).
  private func count(_ id: UUID, _ b: TaskBuckets.Snapshot, _ raw: [TaskList]) -> Int {
    var n = b.perList[id] ?? 0
    if collapsed.contains(id) { for d in TaskListTree.descendants(of: id, in: raw) { n += b.perList[d] ?? 0 } }
    return n
  }

  private func pick(_ k: String) {
    let ws = Workspace.shared
    ws.taskQuery = "is:open"
    withAnimation(DS.animation(Theme.Motion.snappy)) { key = k }
    onPick?()
  }

  private func setCollapsed(_ id: UUID, _ on: Bool) {
    var s = collapsed
    if on { s.insert(id) } else { s.remove(id) }
    collapsedRaw = s.map(\.uuidString).sorted().joined(separator: ",")
  }

  // Shared rail geometry: every row is [indent][chevron col][icon col][label][count col] inside one 8pt inset.
  private enum Col { static let chevron: CGFloat = 14, icon: CGFloat = 16, gap: CGFloat = 6, indent: CGFloat = 16, count: CGFloat = 26, height: CGFloat = PaneLayout.rowHeight, inset: CGFloat = PaneLayout.rowInset }

  @ViewBuilder
  private func railRow<Chev: View, Icon: View, Title: View>(depth: Int = 0, @ViewBuilder chevron: () -> Chev, @ViewBuilder icon: () -> Icon, title: Title, count: Text?, selected: Bool) -> some View {
    HStack(spacing: Col.gap) {
      chevron().frame(width: Col.chevron, height: Col.height)
      icon().frame(width: Col.icon)
      title
      Spacer(minLength: 4)
      // At least the column's width: a count in the thousands grows leftwards instead of being cut off.
      if let count { count.lineLimit(1).fixedSize().frame(minWidth: Col.count, alignment: .trailing) }
    }
    .padding(.leading, Col.inset + CGFloat(depth) * Col.indent).padding(.trailing, Col.inset).frame(height: Col.height)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
  }

  private func viewRow(_ k: String, _ title: String, _ symbol: String?, _ count: Int, alert: Bool = false) -> some View {
    let selected = key == k
    return Button { pick(k) } label: {
      railRow(chevron: { Color.clear }, icon: {
        if let symbol {
          Image(systemName: symbol).font(.system(size: 12.5))
            .foregroundStyle(alert && count > 0 ? Theme.bad : Theme.muted)
        }
      }, title: Text(title).font(Theme.Font.uiMedium)
        .foregroundStyle(selected ? Theme.ink : Theme.ink2).lineLimit(1),
        count: count > 0 ? Text("\(count)").font(Theme.Font.number(12, .regular)).foregroundStyle(alert ? Theme.bad : Theme.muted) : nil,
        selected: selected)
      .contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(hoverFill: selected ? .clear : Theme.hover))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func listRow(_ l: TaskList, depth: Int, hasChildren: Bool, count: Int) -> some View {
    let k = l.id.uuidString
    let selected = key == k
    let isCollapsed = collapsed.contains(l.id)
    let raw = TaskLists.raw(store)
    let siblings = TaskListTree.children(of: TaskListTree.parent(of: l.id, in: raw), in: raw)
    let index = siblings.firstIndex { $0.id == l.id } ?? 0
    return Button { pick(k) } label: {
      railRow(depth: depth, chevron: {
        if hasChildren {
          Button { withAnimation(DS.animation(Theme.Motion.snappy)) { setCollapsed(l.id, !isCollapsed) } } label: {
            Image(systemName: "chevron.right").font(Theme.Font.chevron).foregroundStyle(Theme.faint)
              .rotationEffect(.degrees(isCollapsed ? 0 : 90))
              .frame(width: Col.chevron, height: Col.height).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(isCollapsed ? "Expand \(l.name)" : "Collapse \(l.name)")
        } else {
          Color.clear
        }
      }, icon: {
        Image(systemName: l.symbol).font(.system(size: 12.5)).foregroundStyle(Theme.goal(l.colorIndex).solid)
      }, title: Text(l.name).font(Theme.Font.ui).foregroundStyle(selected ? Theme.ink : Theme.ink2).lineLimit(1),
        count: count > 0 ? Text("\(count)").font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.faint) : nil,
        selected: selected)
      .overlay {
        if dropTarget == k {
          RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Theme.line2, lineWidth: 1.5)
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(hoverFill: selected ? .clear : Theme.hover))
    .help(TaskLists.path(l.id, store: store))
    .accessibilityAddTraits(selected ? .isSelected : [])
    .contextMenu {
      Button("Rename…") { name = l.name; renaming = l }
      Button("New sub-list…") { parentForNew = l.id; name = ""; naming = true }
      Menu("Move into…") {
        Button("Top level") { withAnimation(DS.animation(Theme.Motion.snappy)) { _ = TaskLists.nest(l.id, under: nil, store: store) } }
          .disabled(TaskListTree.parent(of: l.id, in: raw) == nil)
        Divider()
        ForEach(TaskLists.all(store).filter { TaskListTree.canNest(l.id, under: $0.id, in: raw) && TaskListTree.parent(of: l.id, in: raw) != $0.id }) { target in
          Button(TaskLists.path(target.id, store: store)) {
            withAnimation(DS.animation(Theme.Motion.snappy)) { _ = TaskLists.nest(l.id, under: target.id, store: store) }
            setCollapsed(target.id, false)
          }
        }
      }
      Button("Move up") { withAnimation(DS.animation(Theme.Motion.snappy)) { TaskLists.move(l.id, by: -1, store: store) } }.disabled(index == 0)
      Button("Move down") { withAnimation(DS.animation(Theme.Motion.snappy)) { TaskLists.move(l.id, by: 1, store: store) } }
        .disabled(index >= siblings.count - 1)
      Menu("Colour") { ForEach(0..<8, id: \.self) { c in Button("Colour \(c + 1)") { var m = l; m.colorIndex = c; TaskLists.upsert(m, store: store) } } }
      Divider()
      Button("Delete", role: .destructive) {
        if key == k { key = TaskListTree.parent(of: l.id, in: raw)?.uuidString ?? TaskRailKey.inbox }
        withAnimation(DS.animation(Theme.Motion.snappy)) { TaskLists.delete(l.id, store: store) }
      }
    }
    .onDrag { NSItemProvider(object: ("list:" + k) as NSString) }
    // Drop a list to nest it here, or a task to move it into this list.
    .dropDestination(for: String.self) { payload, _ in
      dropTarget = nil
      guard let p = payload.first else { return false }
      if p.hasPrefix("list:"), let id = UUID(uuidString: String(p.dropFirst(5))) {
        let ok = TaskLists.nest(id, under: l.id, store: store)
        if ok { setCollapsed(l.id, false) }
        return ok
      }
      if p.hasPrefix("task:"), let id = UUID(uuidString: String(p.dropFirst(5))), var t = store.task(id) {
        t.listId = l.id
        store.upsert(t, in: \.tasks)
        CalendarDrag.shared.end()
        return true
      }
      return false
    } isTargeted: { dropTarget = $0 ? k : (dropTarget == k ? nil : dropTarget) }
  }
}

/// The rail as a menu button, for narrow windows.
struct TasksRailMenu: View {
  @Binding var key: String
  let title: String
  @State private var open = false
  var body: some View {
    Button { open.toggle() } label: {
      HStack(spacing: 6) {
        Image(systemName: "sidebar.left").font(.system(size: 12, weight: .medium))
        Image(systemName: "chevron.down").font(Theme.Font.chevron)
      }
      .foregroundStyle(Theme.muted)
      .padding(.horizontal, 8).frame(height: 28)
      .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.line2))
      .contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(radius: Theme.Radius.control))
    .help("Lists")
    .accessibilityLabel("Lists, showing \(title)")
    .popover(isPresented: $open, arrowEdge: .bottom) {
      TasksRail(key: $key, onPick: { open = false })
        .padding(.top, -44)
        .frame(width: 220, height: 420)
        .doBearAppearance()
    }
  }
}

// MARK: - List pane

struct TaskListPane: View {
  @Binding var key: String
  var compact: Bool
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @AppStorage(TasksPrefs.group) private var groupRaw = TaskGrouping.none.rawValue
  @AppStorage(TasksPrefs.upcomingEvents) private var showEvents = false
  @State private var chips: [String] = []
  @State private var text = ""
  @State private var sort: SearchSort = .due
  @State private var adding = ""
  @State private var naming = false
  @State private var listName = ""
  @State private var showCompleted = false
  @State private var dropping = false
  @State private var filterOpen = false

  private var listId: UUID? { UUID(uuidString: key) }

  var body: some View {
    let b = TaskBuckets.current(env)
    let query = (chips + [text]).joined(separator: " ")
    let hits = SearchIndex.taskList(query, items: SearchData.items(env), goals: store.goals, now: env.searchNow, calendar: env.calendar, sort: sort, clock: AppClock.now)
    let scope = listId.map { TaskLists.scope($0, store: store) }
    let inScope = hits.compactMap { store.task($0.refId) }.filter { matches($0, b, scope) }
    let open = sort == .due ? orderUndated(inScope.filter { !$0.isDone }) : inScope.filter { !$0.isDone }
    let done = inScope.filter(\.isDone)
    let title = paneTitle
    VStack(alignment: .leading, spacing: 0) {
      header(title: title)
      if !visibleChips.isEmpty { activeFilters.padding(.horizontal, 28).padding(.bottom, 8) }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if key != TaskRailKey.completed {
            addRow
            Hairline()
          }
          if key == TaskRailKey.completed {
            if done.isEmpty { EmptyState(symbol: "checkmark.circle", title: "Nothing completed yet").padding(.top, 12) }
            ForEach(CompletedTasks.byDay(done, calendar: env.calendar), id: \.day) { g in
              groupHeader(Self.completedDayTitle(g.day, calendar: env.calendar))
              ForEach(g.tasks) { t in row(t) }
            }
          } else if key == TaskRailKey.upcoming && (TaskGrouping(rawValue: groupRaw) ?? TaskGrouping.none) == TaskGrouping.none {
            upcoming(open, b)
          } else {
            if open.isEmpty {
              let empty = Self.emptyState(key: key, filtered: !visibleChips.isEmpty || !text.isEmpty)
              EmptyState(symbol: empty.symbol, title: empty.title).padding(.top, 24)
            }
            ForEach(groups(open), id: \.0) { g in
              if !g.0.isEmpty { groupHeader(g.0) }
              ForEach(g.1) { t in row(t) }
            }
          }
          if key != TaskRailKey.completed && !done.isEmpty { completed(done) }
        }
        .padding(.horizontal, 20).padding(.bottom, 32)
        .motion(Theme.Motion.list, value: store.revision)
        .overlay {
          if dropping {
            RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.line2, style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
              .padding(.horizontal, 12).allowsHitTesting(false)
          }
        }
      }
      .id(key)
      .transition(.pageIn(y: 3))
      // Dropping a calendar block here unschedules it back to its task (undoable ChangeSet).
      .unscheduleDropTarget(targeted: $dropping)
    }
    .onAppear(perform: load)
    .onChange(of: ws.taskQuery) { load() }
    .alert("Save list", isPresented: $naming) {
      TextField("Name", text: $listName)
      Button("Save") {
        let name = listName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        store.updateSettings { $0.smartLists = $0.smartListsOrDefault + [SmartList(name: name, query: (chips + [text]).joined(separator: " ").trimmingCharacters(in: .whitespaces))] }
        listName = ""
      }
      Button("Cancel", role: .cancel) {}
    }
  }

  private func orderUndated(_ tasks: [TaskItem]) -> [TaskItem] {
    let undated = tasks.filter { $0.dueDate == nil }
    guard undated.count > 1 else { return tasks }
    let lag = env.undatedGoalLag
    var sorted = undated.sorted { a, b in
      let first = a.goalId.flatMap { lag[$0] } ?? 0
      let second = b.goalId.flatMap { lag[$0] } ?? 0
      if first != second { return first > second }
      return (a.createdAt, a.id.uuidString) < (b.createdAt, b.id.uuidString)
    }.makeIterator()
    return tasks.map { $0.dueDate == nil ? sorted.next() ?? $0 : $0 }
  }

  private var paneTitle: String {
    if let t = TaskRailKey.title(key) { return t }
    if let id = listId, let l = TaskLists.raw(store).first(where: { $0.id == id && !$0.isDeleted }) { return l.name }
    return store.settings.smartListsOrDefault.first { $0.query == ws.taskQuery }?.name ?? "All tasks"
  }

  private var visibleChips: [String] { chips.filter { $0 != "is:open" } }

  /// Says what this list would hold, in the list's own words.
  static func emptyState(key: String, filtered: Bool) -> (symbol: String, title: String) {
    if filtered { return ("line.3.horizontal.decrease", "No tasks match these filters") }
    switch key {
    case TaskRailKey.inbox: return ("tray", "Nothing unsorted")
    case TaskRailKey.today: return ("sun.max", "Nothing due today")
    case TaskRailKey.overdue: return ("checkmark.circle", "Nothing overdue")
    case TaskRailKey.all: return ("checklist", "No open tasks")
    default: return ("checklist", "No open tasks in this list")
    }
  }

  // MARK: Header

  private func header(title: String) -> some View {
    HStack(spacing: 10) {
      if compact { TasksRailMenu(key: $key, title: title) }
      Text(title).font(Theme.Font.page).tracking(-0.4).foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
      Spacer(minLength: 12)
      // Groups are of tasks, so events show in the plain day list only.
      if key == TaskRailKey.upcoming && (TaskGrouping(rawValue: groupRaw) ?? TaskGrouping.none) == TaskGrouping.none {
        HStack(spacing: 6) {
          Text("Show events").font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted).fixedSize()
          DSSwitch(isOn: $showEvents)
        }
        .help("Show calendar events in Upcoming")
      }
      SearchField(text: $text, prompt: "Search tasks", width: compact ? 130 : 180)
      filterButton
      NewItemMenu(listId: listId) {
        Text("New ⌘N").font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink2).fixedSize()
          .padding(.horizontal, 11).frame(height: 28)
          .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.line2))
          .contentShape(Rectangle())
      }
      .buttonStyle(RowButtonStyle(radius: Theme.Radius.control))
      .help("New task, event, note or list")
    }
    .frame(height: PaneLayout.headerHeight)
    .modifier(CompactHeaderInset(compact: compact))
    .padding(.trailing, 20).padding(.top, PaneLayout.headerTop).padding(.bottom, 12)
  }

  private var filterButton: some View {
    let active = !visibleChips.isEmpty || sort != .due || groupRaw != TaskGrouping.none.rawValue
    return Button { filterOpen.toggle() } label: {
      Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        .font(.system(size: 12.5, weight: .medium)).foregroundStyle(active ? Theme.ink2 : Theme.muted)
        .frame(width: 30, height: 28)
        .overlay(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.line2))
        .contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(radius: Theme.Radius.control))
    .help("Filter, sort and group")
    .accessibilityLabel("Filter")
    .popover(isPresented: $filterOpen, arrowEdge: .bottom) {
      FilterPopover(sort: $sort, chips: $chips, sorts: SearchSort.allCases.filter { $0 != .relevance }) {
        VStack(alignment: .trailing, spacing: 8) {
          HStack(spacing: 6) {
            Text("Group").font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted)
            Menu((TaskGrouping(rawValue: groupRaw) ?? .none).title) {
              ForEach(TaskGrouping.allCases) { g in
                Button { groupRaw = g.rawValue } label: { if groupRaw == g.rawValue { Label(g.title, systemImage: "checkmark") } else { Text(g.title) } }
              }
            }
            .menuStyle(.button).buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          }
          if !visibleChips.isEmpty || !text.isEmpty {
            Button("Save as smart list") { filterOpen = false; naming = true }.buttonStyle(.ds(.ghost, size: .small))
          }
        }
      }
    }
  }

  private var activeFilters: some View {
    FlowLayout(spacing: 6) {
      ForEach(visibleChips, id: \.self) { token in
        FilterChip(text: FilterTokens.label(token, goals: store.goals)) {
          withAnimation(DS.animation(Theme.Motion.snappy)) { chips.removeAll { $0 == token } }
        }
      }
    }
  }

  private var addRow: some View {
    HStack(spacing: 12) {
      Image(systemName: "plus").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.faint).frame(width: 22)
      TextField("Add a task…", text: $adding).textFieldStyle(.plain).font(Theme.Font.bodyLarge)
        .onSubmit(add)
        .help("For example, “Call the dentist tomorrow 15 min”")
    }
    .padding(.horizontal, 8).frame(height: 44)
  }

  private func groupHeader(_ title: String) -> some View {
    Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink2)
      .padding(.horizontal, 8).padding(.top, 18).padding(.bottom, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .overlay(alignment: .bottom) { Hairline() }
  }

  private func row(_ t: TaskItem) -> some View {
    TaskListRow(task: t, selected: ws.inspectedTask == t.id).overlay(alignment: .bottom) { Hairline() }
      .transition(.row)
  }

  // MARK: Upcoming (by day, optionally with events)

  private enum Entry: Identifiable {
    case task(TaskItem), event(ExternalEvent)
    var id: String { switch self { case .task(let t): "t" + t.id.uuidString; case .event(let e): "e" + e.id } }
  }

  @ViewBuilder private func upcoming(_ open: [TaskItem], _ b: TaskBuckets.Snapshot) -> some View {
    let cal = env.calendar
    let todayEnd = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: env.todayWorkDay))!
    let horizon = cal.date(byAdding: .day, value: 14, to: todayEnd)!
    var byDay: [Date: [(Date, Entry)]] = [:]
    let _ = {
      for t in open {
        let d = b.upcomingDate[t.id] ?? t.dueDate ?? todayEnd
        byDay[cal.startOfDay(for: d), default: []].append((d, .task(t)))
      }
      if showEvents {
        for e in env.events where e.end > todayEnd && e.start < horizon {
          let d = max(e.start, todayEnd)
          byDay[cal.startOfDay(for: d), default: []].append((e.isAllDay ? cal.startOfDay(for: d) : e.start, .event(e)))
        }
      }
    }()
    let days = byDay.keys.sorted()
    if days.isEmpty { EmptyState(symbol: "calendar", title: "Nothing coming up").padding(.top, 24) }
    ForEach(days, id: \.self) { day in
      groupHeader(Self.dayTitle(day, calendar: cal))
      ForEach(byDay[day]!.sorted { $0.0 < $1.0 }.map(\.1)) { entry in
        switch entry {
        case .task(let t): row(t)
        case .event(let e): UpcomingEventRow(event: e).overlay(alignment: .bottom) { Hairline() }
        }
      }
    }
  }

  static func dayTitle(_ day: Date, calendar: Calendar) -> String {
    if TimeFormat.day(day, calendar: calendar) == "Tomorrow" { return "Tomorrow, " + TimeFormat.weekdayDate(day, calendar: calendar) }
    return TimeFormat.longDay(day)
  }

  // MARK: Completed

  static func completedDayTitle(_ day: Date, calendar: Calendar) -> String {
    let near = TimeFormat.day(day, calendar: calendar)
    return near == "Today" || near == "Yesterday" ? near : TimeFormat.longDay(day, calendar: calendar)
  }

  private func completed(_ done: [TaskItem]) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      Button { withAnimation(DS.animation(Theme.Motion.snappy)) { showCompleted.toggle() } } label: {
        HStack(spacing: 6) {
          Image(systemName: "chevron.right").font(Theme.Font.chevron).rotationEffect(.degrees(showCompleted ? 90 : 0))
          Text("Completed").font(Theme.Font.uiMedium)
          Text("\(done.count)").font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.faint)
          Spacer()
        }
        .foregroundStyle(Theme.muted).padding(.horizontal, 8).frame(height: 40).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      if showCompleted {
        Hairline()
        LazyVStack(spacing: 0) {
          ForEach(done.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }) { t in row(t) }
        }
      }
    }
    .padding(.top, 14)
  }

  // MARK: Logic

  private func matches(_ t: TaskItem, _ b: TaskBuckets.Snapshot, _ scope: Set<UUID>?) -> Bool {
    switch key {
    case TaskRailKey.all: return true
    case TaskRailKey.inbox: return t.listId == nil
    case TaskRailKey.today:
      return t.isDone ? t.completedAt.map(env.isInTodaysWorkDay) ?? false : b.today.contains(t.id)
    case TaskRailKey.upcoming: return !t.isDone && b.upcoming.contains(t.id)
    case TaskRailKey.overdue: return !t.isDone && b.overdue.contains(t.id)
    case TaskRailKey.completed: return t.isDone
    default: return scope.map { t.listId.map($0.contains) ?? false } ?? false
    }
  }

  private func groups(_ tasks: [TaskItem]) -> [(String, [TaskItem])] {
    let g = TaskGrouping(rawValue: groupRaw) ?? .none
    func bucket(_ key: (TaskItem) -> String, order: [String]) -> [(String, [TaskItem])] {
      var dict: [String: [TaskItem]] = [:]
      for t in tasks { dict[key(t), default: []].append(t) }
      var seen = Set<String>()   // two lists or goals can share a name
      let keys = order.filter { dict[$0] != nil && seen.insert($0).inserted } + dict.keys.filter { !order.contains($0) }.sorted()
      return keys.map { ($0, dict[$0]!) }
    }
    switch g {
    case .none: return [("", tasks)]
    case .list:
      let lists = TaskLists.all(store)
      let names = Dictionary(lists.map { ($0.id, TaskLists.path($0.id, store: store)) }, uniquingKeysWith: { a, _ in a })
      return bucket({ $0.listId.flatMap { names[$0] } ?? "Unsorted" }, order: ["Unsorted"] + lists.compactMap { names[$0.id] })
    case .tag: return bucket({ $0.tags.first.map { "#" + $0 } ?? "No tag" }, order: [])
    case .goal: return bucket({ store.goal($0.goalId)?.title ?? "No goal" }, order: store.goals.map(\.title) + ["No goal"])
    case .due:
      let cal = AppCalendar.current, today = cal.startOfDay(for: env.todayWorkDay)
      let week = cal.date(byAdding: .day, value: 7, to: today)!
      return bucket({ t in
        guard let d = t.dueDate else { return "No date" }
        return d < today ? "Overdue" : cal.isDate(d, inSameDayAs: today) ? "Today" : d < week ? "This week" : "Later"
      }, order: ["Overdue", "Today", "This week", "Later", "No date"])
    }
  }

  private func load() {
    let parts = FilterTokens.split(ws.taskQuery)
    chips = parts.chips
    text = parts.text
  }

  /// Added from Today with no date: it belongs to today, as a whole day.
  static func due(_ typed: Date?, key: String, env: AppEnvironment) -> Date? {
    typed ?? (key == TaskRailKey.today ? env.calendar.startOfDay(for: env.todayWorkDay) : nil)
  }

  private func add() {
    let p = QuickCaptureParser.parse(adding, goals: store.goals, now: AppClock.now, calendar: env.calendar)
    guard !p.title.isEmpty else { return }
    var t = TaskItem(title: p.title, goalId: p.goalID, estimateMinutes: p.durationMinutes ?? 30, dueDate: Self.due(p.dueDate ?? p.date, key: key, env: env))
    t.listId = listId
    withAnimation(DS.animation(Theme.Motion.list)) { store.upsert(t, in: \.tasks) }
    adding = ""
  }
}

/// Pads the list header past the floating sidebar toggle when the rail is folded and the sidebar hidden.
private struct CompactHeaderInset: ViewModifier {
  var compact: Bool
  func body(content: Content) -> some View {
    if compact { content.shellHeaderInset(base: 28) } else { content.padding(.leading, 28) }
  }
}

/// A calendar event in Upcoming: icon, time, calendar colour, no check. Click edits it (details when read-only).
struct UpcomingEventRow: View {
  let event: ExternalEvent
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var open = false
  @State private var hovering = false
  var body: some View {
    let hidden = event.isPrivate || store.settings.ai.privateCalendarIds.contains(event.calendarId)
    let info = env.calendars.first { $0.id == event.calendarId }
    Button {
      if event.isEditable && !hidden { Workspace.shared.newEvent = .edit(event) } else { open.toggle() }
    } label: {
      HStack(alignment: .top, spacing: 12) {
        Image(systemName: "calendar").font(.system(size: 13)).foregroundStyle(Theme.faint)
          .frame(width: 22, height: 22)
        VStack(alignment: .leading, spacing: 3) {
          Text(hidden ? "Busy" : event.title).font(Theme.Font.bodyLarge).foregroundStyle(Theme.ink2)
            .lineLimit(2).multilineTextAlignment(.leading)
          HStack(spacing: 6) {
            Circle().fill(NewEventSheet.color(info)).frame(width: 7, height: 7)
            Text(time + " · " + event.calendarTitle).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1)
          }
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8).padding(.vertical, 11)
      .background(hovering ? Theme.hover : .clear)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityLabel("Event, \(hidden ? "Busy" : event.title), \(time)")
    .popover(isPresented: $open, arrowEdge: .trailing) {
      EventInspector(event: event, hidden: hidden) { open = false }
    }
  }
  private var time: String {
    event.isAllDay ? "All day" : CalendarTileTime.range(event.start, event.end)
  }
}

// MARK: - Row

/// A task row: check circle, title, and one muted metadata line.
struct TaskListRow: View {
  let task: TaskItem
  var selected = false
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @State private var hovering = false
  @State private var picker: TaskPickerKind?
  @State private var waitingSheet = false
  @State private var customProgress = false
  var body: some View {
    let byId = TaskFlow.index(store)
    let goal = store.goal(task.goalId)
    let now = AppClock.now
    let status = TaskRules.status(task, now: now)
    let blockers = TaskRules.blockers(task, byId: byId)
    let locked = !blockers.isEmpty && !task.isDone
    let unlocked = TaskRules.justUnlocked(task, byId: byId, now: now)
    let overdue = !task.isDone && TaskRules.isOverdue(task, workDay: env.todayWorkDay)
    let missed = task.isDone ? nil : TaskBuckets.current(env).missed[task.id]
    let late = overdue || missed != nil
    let muted = task.isDone || status == .waiting || locked
    HStack(alignment: .top, spacing: 12) {
      Group {
        if locked {
          Image(systemName: "lock").font(.system(size: 12)).foregroundStyle(Theme.faint).frame(width: 22, height: 22)
        } else if TaskRules.isPartlyDone(task) {
          PartialCheck(progress: TaskRules.progressFraction(task), color: late ? Theme.bad : Theme.ink2, size: 17) { Actions.toggle(task, store: store) }
            .padding(-2.5)
        } else {
          BlockCheck(done: task.isDone, color: task.isDone ? Theme.ok : late ? Theme.bad : Theme.muted, size: 17) {
            Actions.toggle(task, store: store)
          }
          .frame(width: 22, height: 22)
        }
      }.progressMotion(task.isDone, duration: 0.12)
      VStack(alignment: .leading, spacing: 3) {
        Text(task.title).font(Theme.Font.uiMedium).foregroundStyle(muted ? Theme.muted : Theme.ink).strikethrough(task.isDone)
          .lineLimit(2)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          if let goal {
            GoalDot(goal: goal)
              .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 4 }
          }
          meta(goal: goal, status: status, blockers: blockers, locked: locked, overdue: overdue, missed: missed, byId: byId)
            .font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(2)
          NoteBadge(itemRef: .task(task.id), size: 10)
          if goal == nil && !task.isDone && hovering { NoGoalChip(taskId: task.id) }
        }
        TaskPartRows(task: task, showsHeader: false)
      }
      .padding(.top, 1)
      Spacer(minLength: 8)
      if task.isDone && hovering && Workspace.feedbackAllowed(store) {
        IconButton("text.bubble", label: "Add feedback", size: 24) {
          ws.feedback = FeedbackTarget(title: task.title, taskId: task.id, goalId: task.goalId)
        }
      }
    }
    .padding(.horizontal, 10).padding(.vertical, 10)
    .contentShape(Rectangle())
    .background {
      RoundedRectangle(cornerRadius: 8, style: .continuous)
        .fill(selected ? Theme.selection : hovering ? Theme.hover : unlocked ? Theme.okSurface.opacity(0.5) : .clear)
        .overlay { if selected { RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.muted.opacity(0.6)) } }
        .padding(.vertical, 2)
    }
    .onHover { hovering = $0 }
    .onTapGesture { ws.openTask(task.id, env: env) }
    .contextMenu { TaskRowMenu(task: task, picker: $picker, waiting: $waitingSheet, customProgress: $customProgress) }
    .popover(isPresented: $customProgress, arrowEdge: .bottom) { ProgressPopover(task: task) }
    .onDrag {
      CalendarDrag.shared.begin("task:" + task.id.uuidString, title: task.title, minutes: max(5, TaskRules.remainingMinutes(task)), goalIndex: goal?.colorIndex ?? 7)
    }
    .taskRelationSheets(task: task, picker: $picker, waiting: $waitingSheet)
    .taskSwipeActions(task)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  /// "● Study everyday · 30 min, Wed 25 Nov, 50%, Waiting on Theo" as one Text.
  private func meta(goal: Goal?, status: TaskStatus, blockers: [TaskItem], locked: Bool, overdue: Bool, missed: Block?, byId: [UUID: TaskItem]) -> Text {
    var parts: [Text] = []
    if let skipped = TaskRules.skippedLabel(task, byId: byId) { parts.append(Text(skipped).foregroundStyle(Theme.faint)) }
    // One progress line ("40 of 90 min · 2 of 4 parts") replaces the time left and the percent once work has started.
    let line = task.isDone ? nil : TaskFlow.progressLine(task, store: store)
    parts.append(Text(line?.text ?? TimeFormat.duration(minutes: task.isDone ? TaskParts.plannedMinutes(task) : TaskRules.remainingMinutes(task))))
    if let due = task.dueDate, !task.isDone {
      // The line starts with the time left, so "overdue", "today" and "booked" sit mid-sentence.
      let day = TimeFormat.day(due)
      parts.append(Text(overdue ? "overdue, " + TimeFormat.date(due) : ["Today", "Tomorrow", "Yesterday"].contains(day) ? day.lowercased() : day)
        .foregroundStyle(overdue ? Theme.bad : Theme.muted))
    }
    if let missed {
      let today = env.todaySpan.contains(missed.start)
      parts.append(Text("missed, " + (today ? TimeFormat.time(missed.start) : TimeFormat.dayAtTime(missed.start))).foregroundStyle(Theme.bad))
    } else if !task.isDone, let s = store.blocks.first(where: { $0.taskId == task.id && $0.completedAt == nil && $0.end > AppClock.now })
      ?? store.blocks.first(where: { $0.taskId == task.id && $0.completedAt == nil }) {
      let sameDay = task.dueDate.map { AppCalendar.current.isDate($0, inSameDayAs: s.start) } ?? false
      parts.append(Text("booked " + (sameDay ? TimeFormat.time(s.start) : TimeFormat.dayAtTime(s.start))))
    }
    if line == nil, TaskRules.isPartlyDone(task) { parts.append(Text(PartlyDone.percent(TaskRules.progressFraction(task)))) }
    if status == .waiting { parts.append(Text(task.waitingOn.map { "Waiting on " + $0 } ?? "Waiting")) }
    if locked { parts.append(Text("After: " + blockers.map(\.title).joined(separator: ", "))) }
    if let c = task.conditionNote, !c.isEmpty, !task.isDone { parts.append(Text("If " + c).foregroundStyle(Theme.faint)) }
    if task.choiceGroupId != nil && !task.isDone {
      let others = TaskRules.siblings(task, in: store.tasks).filter { !$0.isDone }
      if !others.isEmpty { parts.append(Text("or " + others.map(\.title).joined(separator: ", ")).foregroundStyle(Theme.faint)) }
    }
    if task.reminderId != nil { parts.append(Text(Image(systemName: "bell")).foregroundStyle(Theme.faint)) }
    var out = Text("")
    for (i, p) in parts.enumerated() { out = i == 0 ? p : out + Text(", ").foregroundStyle(Theme.faint) + p }
    if let goal { return parts.isEmpty ? Text(goal.title) : Text(goal.title) + Text(" · ").foregroundStyle(Theme.faint) + out }
    return out
  }
}
