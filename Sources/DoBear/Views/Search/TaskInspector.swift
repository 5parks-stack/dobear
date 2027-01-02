import DoBearCore
import DoBearPlanner
import SwiftUI

/// The Tasks inspector: a task beside the list. ✕ or Esc closes it.
struct TaskInspector: View {
  let task: TaskItem
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    TaskPanel(task: task, width: 320) { withAnimation(DS.animation(Theme.Motion.drawer)) { ws.inspectedTask = nil } }
      .frame(maxHeight: .infinity, alignment: .top)
      // The pane ends where the plan strip begins; a hairline marks that edge while content scrolls.
      .overlay(alignment: .bottom) { Hairline() }
      .clipped()
      .background(Theme.canvas)
  }
}

/// Everything about one task: title, description, then Details, Progress, Links and Journal, with the actions fixed at
/// the bottom. One label column, so every value starts at the same place. The same panel is the pane and the sheet.
struct TaskPanel: View {
  let task: TaskItem
  let width: CGFloat
  let dismiss: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @ObservedObject private var stuckRequest = StuckRequest.shared
  @State private var title = ""
  @State private var notes = ""
  @State private var tagText = ""
  /// The fields as the task last had them: only what was typed here is saved, so a change from elsewhere stays.
  @State private var shown = (title: "", notes: "", tags: "")
  @State private var subtask = ""
  @State private var condition: String?
  @State private var stuck = false
  @State private var picker: TaskPickerKind?
  @State private var waiting = false
  @FocusState private var focus: Field?
  private enum Field { case title, notes, tags, subtask }

  private static let labelWidth: CGFloat = 84
  private static let rowHeight: CGFloat = 32

  var body: some View {
    let t = store.task(task.id) ?? task
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .top, spacing: 8) {
        TextField("Title", text: $title, axis: .vertical)
          .textFieldStyle(.plain).font(.system(size: 20, weight: .bold)).foregroundStyle(Theme.ink)
          .lineLimit(1...4).focused($focus, equals: .title)
          .onSubmit(saveText)
        IconButton("xmark", label: "Close", size: 26, action: close).keyboardShortcut(.cancelAction)
      }
      .padding(.leading, 20).padding(.trailing, 12).padding(.top, 16).padding(.bottom, 8)
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          VStack(alignment: .leading, spacing: 10) {
            TextField("Description", text: $notes, axis: .vertical)
              .textFieldStyle(.plain).font(Theme.Font.ui).foregroundStyle(Theme.ink2).lineLimit(1...8).focused($focus, equals: .notes)
              .accessibilityLabel("Description")
            if !t.isDone { LastTimeLine(title: t.title, goalId: t.goalId, compact: true) }
          }
          section("Details") { details(t) }
          section("Progress") { progress(t) }
          section("Links") { links(t) }
          VStack(alignment: .leading, spacing: 12) {
            HistorySection(title: t.title, goalId: t.goalId, taskId: t.id, done: t.isDone)
            RelatedJournalEntries(taskId: t.id, limit: 3)
          }
        }
        .padding(.horizontal, 20).padding(.top, 2).padding(.bottom, 24)
        .frame(width: width, alignment: .leading)
        .overlayScroller()
      }
      actionBar(t)
    }
    .frame(width: width)
    .onAppear {
      title = t.title
      notes = t.notes
      tagText = t.tags.joined(separator: " ")
      shown = (title, notes, tagText)
      condition = nil
      takeStuckRequest()
    }
    // "I’m stuck" from the "keeps slipping" nudge opens this inspector with the popover showing.
    .onChange(of: stuckRequest.taskID) { takeStuckRequest() }
    .onChange(of: focus) { old, _ in if old != nil { saveText() } }
    // Edits made elsewhere (list row rename, coach, Reminders) refresh the fields unless they are being typed in.
    .onChange(of: t.title) { _, new in if title == shown.title || focus != .title { title = new }; shown.title = new }
    .onChange(of: t.notes) { _, new in if notes == shown.notes || focus != .notes { notes = new }; shown.notes = new }
    .onChange(of: t.tags) { _, new in
      let new = new.joined(separator: " ")
      if tagText == shown.tags || focus != .tags { tagText = new }
      shown.tags = new
    }
    .keepsTyping(t.id, value: [title, notes, tagText, condition ?? "", subtask]) { saveText(); saveCondition(); addPart() }
    .onDisappear { saveText(); saveCondition(); addPart() }
    .onExitCommand(perform: close)
    .taskRelationSheets(task: t, picker: $picker, waiting: $waiting)
  }

  // MARK: Layout

  private func section<C: View>(_ name: String, @ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      SectionHeader(title: name).padding(.bottom, 2)
      content()
    }
  }

  private func label(_ s: String) -> some View {
    Text(s).font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted)
  }

  private func field<C: View>(_ name: String, @ViewBuilder _ c: () -> C) -> some View {
    HStack(spacing: 8) {
      label(name).frame(width: Self.labelWidth, alignment: .leading)
      c()
      Spacer(minLength: 0)
    }
    .frame(minHeight: Self.rowHeight)
  }

  /// Every value you can change looks like the app's other buttons. Colour is kept for the words, and only where it says something.
  private func chip(_ text: String, dot: Color? = nil, ink: Color = Theme.ink) -> some View {
    HStack(spacing: 6) {
      if let dot { GoalDot(color: dot, size: 7) }
      Text(text).font(Theme.Font.uiMedium).foregroundStyle(ink).lineLimit(1)
    }
    .controlFace()
  }
  /// A value that is only for reading.
  private func plain(_ text: String, ink: Color = Theme.ink) -> some View {
    Text(text).font(Theme.Font.uiMedium).foregroundStyle(ink).lineLimit(1).padding(.leading, 11)
  }

  private func menu<C: View, L: View>(_ name: String, @ViewBuilder _ items: () -> C, @ViewBuilder label: () -> L) -> some View {
    Menu(content: items, label: label)
      .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).pointerStyle(.link).accessibilityLabel(name)
  }

  // MARK: Details

  @ViewBuilder private func details(_ t: TaskItem) -> some View {
    let goal = store.goal(t.goalId)
    field("Goal") {
      menu("Goal") {
        Button("None") { update { $0.goalId = nil; $0.milestoneId = nil } }
        ForEach(store.goals.filter { !$0.isCompleted }) { g in Button(g.title) { update { $0.goalId = g.id; $0.milestoneId = nil } } }
      } label: {
        if let goal {
          let c = Theme.goal(goal.colorIndex)
          chip(goal.title, dot: c.solid)
        } else {
          chip("None", ink: Theme.muted)
        }
      }
    }
    let ms = store.milestones.filter { $0.goalId == t.goalId && (!$0.isDone || $0.id == t.milestoneId) }.sorted { $0.order < $1.order }
    if t.goalId != nil, !ms.isEmpty {
      field("Milestone") {
        menu("Milestone") {
          Button("None") { update { $0.milestoneId = nil } }
          ForEach(ms) { m in Button(m.title) { update { $0.milestoneId = m.id } } }
        } label: {
          let current = ms.first { $0.id == t.milestoneId }?.title
          chip(current ?? "None", ink: current == nil ? Theme.muted : Theme.ink)
        }
      }
    }
    field("List") {
      menu("List") {
        Button("Unsorted") { update { $0.listId = nil } }
        ForEach(TaskLists.all(store)) { l in Button(TaskLists.path(l.id, store: store)) { update { $0.listId = l.id } } }
      } label: {
        let path = t.listId.map { TaskLists.path($0, store: store) }.flatMap { $0.isEmpty ? nil : $0 }
        chip(path ?? "Unsorted", ink: path == nil ? Theme.muted : Theme.ink)
      }
    }
    field("Due") {
      DueChip(date: Binding(get: { store.task(t.id)?.dueDate }, set: { d in update { $0.dueDate = d } }), tone: dueTone(t))
    }
    field("Estimate") {
      menu("Estimate") {
        ForEach(NewTaskDraft.estimates, id: \.self) { m in Button(TimeFormat.duration(minutes: m)) { update { $0.estimateMinutes = m } } }
        if Defaults.learnEstimates, let hint = EstimateHistory.suggestion(for: t, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions) {
          Divider()
          Button("\(TimeFormat.duration(minutes: hint)) from focus history") { update { $0.estimateMinutes = hint } }
        }
      } label: {
        chip(TimeFormat.duration(minutes: TaskParts.plannedMinutes(t)))
      }
    }
    if t.reminderId != nil { field("From") { plain("Reminders") } }
    // Fields most tasks never use.
    MoreOptions(startOpen: !t.tags.isEmpty || !(t.openAtStart ?? []).isEmpty || t.blockingRule != nil
                  || t.keepWhole == true || t.energy != nil) {
      VStack(alignment: .leading, spacing: 4) {
        field("Tags") {
          TextField("Add tags", text: $tagText).textFieldStyle(.plain).font(Theme.Font.ui).focused($focus, equals: .tags)
            .fieldWell()
            .onSubmit(saveText)
        }
        field("Energy") {
          menu("Energy") {
            Button("Any") { update { $0.energy = nil } }
            ForEach(EnergyTag.allCases, id: \.self) { e in Button(e.displayName) { update { $0.energy = e } } }
          } label: { chip(t.energy?.displayName ?? "Any", ink: t.energy == nil ? Theme.muted : Theme.ink) }
        }
        field("Don’t split") {
          DSSwitch(isOn: Binding(
            get: { store.task(t.id)?.keepWhole == true },
            set: { TaskFlow.setKeepWhole($0, taskId: t.id, store: store) }
          ))
          .accessibilityLabel("Don’t split")
        }
        if t.routine != nil || t.habitId != nil {
          field("Auto-start") {
            DSSwitch(isOn: Binding(get: { store.task(t.id)?.startAutomatically == true },
              set: { on in update { $0.startAutomatically = on } }))
            .accessibilityLabel("Start automatically")
          }
        }
        field("Open at start") {
          OpenAtStartEditor(items: Binding(
            get: { store.task(t.id)?.openAtStart ?? [] },
            set: { v in update { $0.openAtStart = v.isEmpty ? nil : v } }))
        }
        field("Blocking") {
          TaskBlockingEditor(rule: t.blockingRule, presets: store.settings.focus.presets) { rule in
            update { $0.blockingRule = rule }
          }
        }
      }
    }
    .id(t.id).padding(.top, 6)
  }

  private func dueTone(_ t: TaskItem) -> Color {
    if TaskRules.isOverdue(t, workDay: env.todayWorkDay) { return Theme.badText }
    if !t.isDone, let due = t.dueDate, env.calendar.isDate(due, inSameDayAs: env.todayWorkDay) { return Theme.warnText }
    return Theme.ink
  }

  // MARK: Progress

  @ViewBuilder private func progress(_ t: TaskItem) -> some View {
    let status = TaskRules.status(t, now: AppClock.now)
    field("Status") { StatusPills(status: status) { setStatus($0, t) } }
    if status == .waiting, let on = t.waitingOn {
      field("Waiting on") { plain(on, ink: Theme.warnText) }
    }
    if !t.isDone {
      field("Progress") {
        TaskProgressBar(task: t, tint: store.goal(t.goalId).map { Theme.goal($0.colorIndex).solid } ?? Theme.ink2)
      }
    }
    parts(t)
  }

  private func setStatus(_ s: TaskStatus, _ t: TaskItem) {
    switch s {
    case .waiting: waiting = true
    case .open:
      if t.isDone { Actions.toggle(t, store: store) } else { store.upsert(TaskRules.unblock(t), in: \.tasks) }
    case .done: if !t.isDone { Actions.toggle(t, store: store) }
    }
  }

  // MARK: Links

  @ViewBuilder private func links(_ t: TaskItem) -> some View {
    let byId = TaskFlow.index(store)
    let siblings = TaskRules.siblings(t, in: store.tasks)
    let deps = (t.dependsOn ?? []).compactMap { byId[$0] }
    relation("Either/or", items: siblings, kind: .choice) { other in
      if siblings.count > 1 {
        var o = other; o.choiceGroupId = nil
        TaskFlow.save([o], store: store)
      } else {
        var me = t, o = other
        me.choiceGroupId = nil; o.choiceGroupId = nil
        TaskFlow.save([me, o], store: store)
      }
    }
    relation("After", items: deps, kind: .after) { other in
      var me = t; me.dependsOn = (me.dependsOn ?? []).filter { $0 != other.id }
      TaskFlow.save([me], store: store)
    }
    if !deps.isEmpty {
      field("Condition") {
        TextField("If the client says yes", text: Binding(get: { condition ?? t.conditionNote ?? "" }, set: { condition = $0 }))
          .textFieldStyle(.plain).font(Theme.Font.ui)
          .fieldWell()
          .onSubmit(saveCondition)
      }
    }
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      label("Linked notes").frame(width: Self.labelWidth, alignment: .leading)
      NotesSection(taskId: t.id, title: t.title, goalId: t.goalId, heading: "")
    }
    .padding(.top, 5)
  }

  private func relation(_ name: String, items: [TaskItem], kind: TaskPickerKind, remove: @escaping (TaskItem) -> Void) -> some View {
    field(name) {
      FlowLayout(spacing: 6) {
        ForEach(items) { o in FilterChip(text: (o.isDone ? "✓ " : "") + o.title) { remove(o) } }
        Button { picker = kind } label: { chip("Add", ink: Theme.muted) }
          .buttonStyle(.plain).pointerStyle(.link).accessibilityLabel("\(name): add a task")
      }
    }
  }

  /// Return adds the part; so does closing the panel with a part still in the field.
  @discardableResult private func addPart() -> Bool {
    let s = subtask.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return false }
    subtask = ""
    guard store.task(task.id)?.isDeleted == false else { return false }
    update { $0.subtasks.append(Subtask(title: s)) }
    return true
  }

  private func saveCondition() {
    guard let condition, var t = store.task(task.id), !t.isDeleted else { return }
    self.condition = nil
    let c = condition.trimmingCharacters(in: .whitespaces)
    let v: String? = c.isEmpty ? nil : c
    guard t.conditionNote != v else { return }
    t.conditionNote = v
    store.upsert(t, in: \.tasks)
  }

  // MARK: Actions bar

  private func actionBar(_ t: TaskItem) -> some View {
    let next = store.blocks.filter { $0.taskId == t.id && $0.completedAt == nil && $0.end > AppClock.now }.min { $0.start < $1.start }
    return HStack(spacing: 8) {
      if t.isDone {
        Button("Mark not done") { Actions.toggle(t, store: store) }.buttonStyle(.ds(.secondary))
      } else {
        Button { startFocus(t) } label: { Label("Start focus", systemImage: "play.fill").labelStyle(.titleAndIcon) }
          .buttonStyle(.ds(.primary))
        Button {
          if !TopThingLogic.schedule(t, env: env) { env.notice = "No free time this week" }
        } label: { Label("Schedule", systemImage: "calendar.badge.plus").labelStyle(.titleAndIcon) }
          .buttonStyle(.ds(.secondary))
      }
      Spacer(minLength: 0)
      Menu {
        if !t.isDone { Button("I’m stuck") { DispatchQueue.main.async { stuck = true } } }
        BreakDownButton(task: t)
        AddTimeMenu(task: t)
        if let next {
          Button("Open block · " + TimeFormat.dayTime(next.start)) {
            saveText()
            ws.detail = .block(next.id)
          }
        }
        Divider()
        if !t.isDone { Button("Mark done") { Actions.toggle(t, store: store) } }
        Button("Delete", role: .destructive) { close(); store.trash(t.id, in: \.tasks, what: "Task") }
      } label: { Image(systemName: "ellipsis").frame(width: 26, height: 26).contentShape(Rectangle()) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .foregroundStyle(Theme.ink2).help("More").accessibilityLabel("More")
        .popover(isPresented: $stuck) { TaskUnblockView(task: t) }
    }
    .padding(.horizontal, 20).frame(height: 54)
    .overlay(alignment: .top) { Hairline() }
  }

  // MARK: Parts

  /// Parts (the owner's breakdown) first, then the system split (Progress so far / Remaining) as read-only rows.
  private func parts(_ t: TaskItem) -> some View {
    let own = SubtaskPromotion.userParts(t)
    let split = SubtaskPromotion.systemParts(t)
    let line = TaskFlow.progressLine(t, store: store)
    return VStack(alignment: .leading, spacing: 6) {
      field("Parts") {
        if let line { Text(line.text).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted).lineLimit(1) }
      }
      ForEach(own) { s in ownPart(s, task: t) }
      HStack(spacing: 10) {
        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 18)
        TextField("Add part", text: $subtask).textFieldStyle(.plain).font(Theme.Font.ui).focused($focus, equals: .subtask)
          .onSubmit { if addPart() { focus = .subtask } }
      }
      if !split.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          ForEach(split) { s in splitPart(s, task: t) }
        }
        .padding(.top, 6)
      }
    }
  }

  private func ownPart(_ s: Subtask, task t: TaskItem) -> some View {
    let canPromote = SubtaskPromotion.canPromote(partId: s.id, of: t)
    return HStack(spacing: 10) {
      Button { Actions.setPartDone(!s.isDone, taskId: t.id, partId: s.id, store: store) } label: {
        // Neutral checkbox: parts are steps, not tasks.
        Image(systemName: s.isDone ? "checkmark.square.fill" : "square").font(.system(size: 14))
          .foregroundStyle(s.isDone ? Theme.ink2 : Theme.muted)
          .frame(width: 18, height: 18).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(s.isDone ? "Mark \(s.title) not done" : "Mark \(s.title) done")
      partTitle(s, task: t)
      Spacer(minLength: 4)
      menu("Estimate for \(s.title)") {
        Button("None") { setPartEstimate(nil, partId: s.id) }
        ForEach(NewTaskDraft.estimates, id: \.self) { minutes in
          Button(TimeFormat.duration(minutes: minutes)) { setPartEstimate(minutes, partId: s.id) }
        }
      } label: {
        chip(s.estimateMinutes.map { TimeFormat.duration(minutes: $0) } ?? "Time", ink: s.estimateMinutes == nil ? Theme.muted : Theme.ink)
      }
      .fixedSize()
      if canPromote {
        IconButton("arrow.up.forward.square", label: "Make into task", size: 20) { makeTask(s, of: t) }
          .opacity(0.7)
      }
      IconButton("xmark", label: "Remove part", size: 20) { update { $0.subtasks.removeAll { $0.id == s.id } } }
        .opacity(0.7)
    }
    .contextMenu {
      if canPromote { Button("Make into task") { makeTask(s, of: t) } }
      Button("Remove part", role: .destructive) { update { $0.subtasks.removeAll { $0.id == s.id } } }
    }
  }

  /// System split rows: no checkbox, no edits. Remaining still drags onto the calendar.
  private func splitPart(_ s: Subtask, task t: TaskItem) -> some View {
    HStack(spacing: 10) {
      Image(systemName: s.progressRole == .doneSoFar ? "circle.lefthalf.filled" : "circle.dashed")
        .font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 18, height: 18)
      Text(SubtaskPromotion.displayTitle(s)).font(Theme.Font.ui).foregroundStyle(Theme.ink2)
        .partDrag(task: t, part: s)
      Spacer(minLength: 4)
      if let minutes = s.estimateMinutes { label(TimeFormat.duration(minutes: minutes)) }
    }
  }

  private func makeTask(_ part: Subtask, of t: TaskItem) {
    saveText()
    TaskFlow.makeTask(fromPart: part.id, taskId: t.id, store: store, env: env)
  }

  @ViewBuilder private func partTitle(_ part: Subtask, task: TaskItem) -> some View {
    let title = Text(part.title).font(Theme.Font.ui)
      .foregroundStyle(part.isDone ? Theme.muted : Theme.ink).strikethrough(part.isDone)
      .fixedSize(horizontal: false, vertical: true)
    title.partDrag(task: task, part: part)
  }

  private func setPartEstimate(_ minutes: Int?, partId: UUID) {
    update { task in
      if let i = task.subtasks.firstIndex(where: { $0.id == partId }) { task.subtasks[i].estimateMinutes = minutes }
    }
  }

  // MARK: Actions

  private func update(_ change: (inout TaskItem) -> Void) {
    guard var t = store.task(task.id) else { return }
    let before = t
    change(&t)
    guard t != before else { return }
    TaskFlow.save([t], store: store)
  }

  private func saveText() {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let tags = NewTaskDraft.tags(tagText), typed = shown
    update { t in
      if title != typed.title, !name.isEmpty { t.title = name }
      if notes != typed.notes { t.notes = notes }
      if tagText != typed.tags { t.tags = tags }
    }
  }

  private func startFocus(_ t: TaskItem) {
    let now = AppClock.now
    let part = TaskParts.focusPart(t)
    let preferred = store.blocks.first {
      $0.taskId == t.id && $0.completedAt == nil && $0.end > now && (part == nil || $0.subtaskId == part?.id)
    }
    let duration = part?.estimateMinutes ?? max(5, TaskRules.remainingMinutes(t))
    var block = preferred ?? Block(title: t.title, taskId: t.id, goalId: t.goalId, start: now,
                                   end: now.addingTimeInterval(Double(duration) * 60))
    if let part { TaskParts.link(&block, to: part, of: t) }
    env.startFocus(block: block)
  }

  private func takeStuckRequest() {
    guard stuckRequest.taskID == task.id else { return }
    stuckRequest.taskID = nil
    if store.task(task.id)?.isDone == false { DispatchQueue.main.async { stuck = true } }
  }

  private func close() {
    saveText()
    dismiss()
  }
}

/// Open (neutral), Waiting (amber), Done (green).
private struct StatusPills: View {
  let status: TaskStatus
  let set: (TaskStatus) -> Void
  var body: some View {
    HStack(spacing: 0) {
      ForEach(TaskStatus.allCases, id: \.self) { s in
        let on = s == status
        let tint: (fill: Color, ink: Color) = switch s {
        case .waiting: (Theme.warnSurface, Theme.warnText)
        case .done: (Theme.okSurface, Theme.okText)
        default: (Theme.surface, Theme.ink)
        }
        Button { if !on { set(s) } } label: {
          Text(s == .open ? "Open" : s == .waiting ? "Waiting" : "Done").font(Theme.Font.bodyMedium)
            .foregroundStyle(on ? tint.ink : Theme.muted)
            .padding(.horizontal, 9).frame(height: 20)
            .background(on ? tint.fill : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerStyle(.link).accessibilityAddTraits(on ? .isSelected : [])
      }
    }
    .padding(2)
    .background(Theme.surface3, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    .fixedSize()
  }
}

/// The due date, which opens a calendar. Its words carry the overdue or today colour.
private struct DueChip: View {
  @Binding var date: Date?
  let tone: Color
  @State private var open = false
  var body: some View {
    Button { open = true } label: {
      Text(date.map { TimeFormat.day($0) } ?? "Add date")
        .font(Theme.Font.uiMedium).foregroundStyle(date == nil ? Theme.muted : tone)
        .controlFace()
    }
    .buttonStyle(.plain).pointerStyle(.link)
    .popover(isPresented: $open, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: 10) {
        DatePicker("", selection: Binding(get: { date ?? AppCalendar.today(now: AppClock.now) }, set: { date = $0 }), displayedComponents: .date)
          .datePickerStyle(.graphical).labelsHidden()
        HStack {
          Button("Today") { date = AppCalendar.today(now: AppClock.now); open = false }
          if date != nil { Button("Clear") { date = nil; open = false } }
          Spacer()
          Button("Done") { open = false }.buttonStyle(.ds(.primary, size: .small)).keyboardShortcut(.defaultAction)
        }
        .buttonStyle(.ds(.ghost, size: .small))
      }
      .padding(14).frame(width: 250).doBearAppearance()
    }
  }
}

/// How far the task is, in its goal's colour: drag the bar or type the percent. Read-only while the time is split into
/// "Progress so far" and "Remaining", which set it themselves.
private struct TaskProgressBar: View {
  let task: TaskItem
  let tint: Color
  @EnvironmentObject var store: DataStore
  @State private var value: Double = 0
  @State private var dragging = false
  @FocusState private var typing: Bool

  private var current: Double {
    TaskRules.isPartlyDone(task) ? (TaskRules.progressFraction(task) * 100).rounded() : 0
  }
  private var locked: Bool { TaskParts.allocatedMinutes(task) != nil }

  var body: some View {
    HStack(spacing: 8) {
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(Theme.surface3)
          Capsule().fill(tint).frame(width: value > 0 ? max(6, g.size.width * value / 100) : 0)
        }
        .frame(height: 6).frame(maxHeight: .infinity).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
          .onChanged { drag in dragging = true; value = min(99, max(0, (drag.location.x / g.size.width * 100).rounded())) }
          .onEnded { _ in dragging = false; commit() }, including: locked ? .none : .all)
      }
      .accessibilityElement().accessibilityLabel("Progress").accessibilityValue("\(Int(value))%")
      .accessibilityAdjustableAction { direction in
        guard !locked else { return }
        value = min(99, max(0, value + (direction == .increment ? 5 : -5)))
        commit()
      }
      if locked {
        Text("\(Int(value))%").font(Theme.Font.number(12.5, .medium)).foregroundStyle(Theme.ink2)
      } else {
        HStack(spacing: 1) {
          TextField("", value: $value, format: .number.precision(.fractionLength(0))).textFieldStyle(.plain)
            .multilineTextAlignment(.trailing).frame(width: 22).focused($typing).onSubmit(commit).accessibilityLabel("Percent done")
          Text("%")
        }
        .font(Theme.Font.number(12.5, .medium)).foregroundStyle(Theme.ink2)
      }
    }
    .frame(height: 24)
    .onAppear { value = current }
    .onChange(of: current) { old, new in if !dragging && (!typing || value == old) { value = new } }
    .onChange(of: typing) { _, now in if !now { commit() } }
  }

  private func commit() {
    value = min(99, max(0, value.rounded()))
    guard !locked, value != current else { return }
    TaskFlow.setProgress(value > 0 ? value / 100 : nil, task: task, store: store)
  }
}
