import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Drag state

/// What is being dragged right now, so drop targets can draw a snapped ghost with live times.
final class CalendarDrag: ObservableObject {
  static let shared = CalendarDrag()
  @Published var payload: String?
  @Published var title = ""
  @Published var minutes = 15
  @Published var goalIndex = 7
  /// The tile being moved, and how far below its top it was grabbed, so it stays under the pointer.
  var item: CalendarItem?
  private(set) var grab: CGFloat = 0
  /// The pointer inside the tile it is over; a drag that starts there grabs it at this height.
  var pointerY: CGFloat = 0
  func begin(_ payload: String, title: String, minutes: Int, goalIndex: Int) -> NSItemProvider {
    self.payload = payload
    self.title = title
    self.minutes = max(5, minutes)
    self.goalIndex = goalIndex
    item = nil
    grab = 0
    GridScroller.shared.endDrag()
    return NSItemProvider(object: payload as NSString)
  }
  /// Moves `tile` itself: it lifts off its place and follows the pointer.
  func beginTile(_ tile: CalendarItem) -> NSItemProvider? {
    let provider: NSItemProvider
    if let block = tile.block { provider = beginBlock(block, goalIndex: tile.goalIndex) }
    else if let event = tile.event { provider = beginEvent(event) }
    else { return nil }
    item = tile
    grab = max(0, pointerY)
    return provider
  }
  func end() {
    payload = nil
    item = nil
    grab = 0
    DragSource.shared.set(nil)
    GroupDrag.shared.end()
    GridScroller.shared.endDrag()
  }

  /// A block drag began from a calendar tile. The source tile hides (or, for an option-drag duplicate,
  /// stays) until a drop ends the drag; a cancelled drag is detected when the mouse button comes up
  /// without a drop, and the tile reappears.
  private func beginBlock(_ block: Block, goalIndex: Int) -> NSItemProvider {
    let duplicate = NSEvent.modifierFlags.contains(.option)
    DragSource.shared.set(duplicate ? nil : (block.kind == .protected ? "w" : "b") + block.id.uuidString)
    beginGroup((block.kind == .protected ? "w" : "b") + block.id.uuidString)
    lastDragBegan = Date()
    watchForMouseUp()
    return begin("block:" + block.id.uuidString, title: block.title, minutes: block.minutes, goalIndex: goalIndex)
  }
  /// An editable calendar event drag began from its tile (moves it in Apple Calendar on drop).
  private func beginEvent(_ event: ExternalEvent) -> NSItemProvider {
    DragSource.shared.set("e" + event.id)
    beginGroup("e" + event.id)
    lastDragBegan = Date()
    watchForMouseUp()
    let minutes = Int(event.end.timeIntervalSince(event.start) / 60)
    return begin("event:" + event.id, title: event.title, minutes: minutes, goalIndex: 7)
  }
  /// A drag of a selected tile drags the whole selection (ghosts for every member, originals hidden).
  private func beginGroup(_ anchor: String) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { GroupDrag.shared.begin(anchor: anchor, env: AppEnvironment.shared) }
    } else {
      GroupDrag.shared.end()
    }
  }
  /// When the last tile drag began; a tap ending right after it is the drag's mouse-up, not a click.
  private(set) var lastDragBegan = Date.distantPast
  private var lastDragEnded = Date.distantPast
  /// False while a tile drag is live or just ended, so its mouse-up can't open the popover.
  var clickAllowed: Bool {
    mouseUpTimer == nil && Date().timeIntervalSince(lastDragEnded) > 0.4 && Date().timeIntervalSince(lastDragBegan) > 0.4
  }
  private var mouseUpTimer: Timer?
  private func watchForMouseUp() {
    mouseUpTimer?.invalidate()
    mouseUpTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] t in
      guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
      t.invalidate()
      self?.lastDragEnded = Date()
      // Let a pending drop land first (it clears the source itself); then restore a cancelled drag.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
        guard let self, self.mouseUpTimer === t else { return }
        self.mouseUpTimer = nil
        if DragSource.shared.id != nil { DragSource.shared.set(nil) }
        GroupDrag.shared.end()
        GridScroller.shared.endDrag()
        if self.payload?.hasPrefix("block:") == true || self.payload?.hasPrefix("event:") == true {
          self.payload = nil
          self.item = nil
          self.grab = 0
        }
      }
    }
  }

  static func load(_ info: DropInfo, _ done: @escaping (String) -> Void) -> Bool {
    guard let provider = info.itemProviders(for: [.utf8PlainText, .plainText, .text]).first else { return false }
    _ = provider.loadObject(ofClass: NSString.self) { value, _ in
      guard let s = value as? String else { return }
      DispatchQueue.main.async { done(s) }
    }
    return true
  }
}

extension AppEnvironment {
  /// Writes new times for an editable calendar event (drag/resize on the grid), showing the result at once.
  @discardableResult
  func retimeEvent(_ event: ExternalEvent, start: Date, end: Date) -> Bool {
    guard let service = calendarService, start != event.start || end != event.end else { return false }
    do {
      let moved = try EventCreation.retime(event, start: start, end: end, service: service, calendars: calendars, calendar: calendar)
      events.removeAll { $0.id == event.id || $0.id == moved.id }
      events.append(moved)
      refreshEvents()
      return true
    } catch {
      notice = "Couldn’t move “\(event.title)”: \(error.localizedDescription)"
      return false
    }
  }
}

/// The tile being dragged, by its calendar id. Observed only by `DragSourceHidden` on each tile (an opacity
/// toggle), never by the day column, so a drag start doesn't re-layout the grid.
final class DragSource: ObservableObject {
  static let shared = DragSource()
  @Published private(set) var id: String?
  /// The moving tile is drawn in the grid. Outside it, the original shows faintly where it was.
  @Published private(set) var overGrid = true
  private var leaving: DispatchWorkItem?
  func set(_ id: String?) {
    if self.id != id { self.id = id }
    over(true)
  }
  /// Leaving waits a moment, so crossing from one day to the next doesn't flash.
  func over(_ grid: Bool) {
    leaving?.cancel()
    leaving = nil
    if grid { if !overGrid { overGrid = true }; return }
    let work = DispatchWorkItem { [weak self] in self?.overGrid = false }
    leaving = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }
}

/// Hides the dragged tile (or every tile of a dragged selection) in place, leaving a faint dashed outline.
struct DragSourceHidden: ViewModifier {
  let id: String?
  @ObservedObject var source = DragSource.shared
  @ObservedObject var group = GroupDrag.shared
  func body(content: Content) -> some View {
    let hidden = id.map { source.id == $0 || group.hidden.contains($0) } ?? false
    content
      .opacity(hidden ? (source.overGrid ? 0 : 0.4) : 1)
  }
}

// MARK: - Right click

private final class HoverBox {
  var hovering = false
  var action: () -> Void = {}
}

/// Calls `action` on a secondary click over the view, without stealing normal clicks or drags.
struct RightClick: ViewModifier {
  let action: () -> Void
  @State private var box = HoverBox()
  @State private var monitor: Any?
  func body(content: Content) -> some View {
    // Always the latest: a suggestion that was kept is an ordinary block from then on.
    let _ = box.action = action
    content
      .onHover { box.hovering = $0 }
      .onAppear {
        guard monitor == nil else { return }
        let box = box
        monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
          guard box.hovering else { return event }
          box.action()
          return nil
        }
      }
      .onDisappear {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
      }
  }
}

extension View {
  func onRightClick(_ action: @escaping () -> Void) -> some View { modifier(RightClick(action: action)) }
}

// MARK: - Block actions

@MainActor enum BlockActions {
  /// Complete or reopen a block. See `Actions.setDone(_:block:env:)`.
  static func setDone(_ done: Bool, block: Block, env: AppEnvironment) { Actions.setDone(done, block: block, env: env) }
  static func unschedule(_ block: Block, env: AppEnvironment) {
    env.apply(.remove, before: block, after: nil, reason: "Take off calendar")
  }
  static func shift(_ block: Block, by seconds: TimeInterval, env: AppEnvironment) {
    var b = block
    b.start += seconds
    b.end += seconds
    env.apply(.move, before: block, after: b, reason: "Reschedule block")
  }
  /// Moves by whole calendar days, so a 9:00 block stays at 9:00 across a DST change.
  static func shift(_ block: Block, days: Int, env: AppEnvironment) {
    var b = block
    let length = block.end.timeIntervalSince(block.start)
    b.start = env.calendar.date(byAdding: .day, value: days, to: block.start) ?? block.start.addingTimeInterval(Double(days) * 86_400)
    b.end = b.start.addingTimeInterval(length)
    env.apply(.move, before: block, after: b, reason: "Reschedule block")
  }
  enum Later { case hour, tomorrow, nextWeek }
  /// Tomorrow and next week are counted from today, not from the booking, so a missed one never lands in the past.
  /// Days are work days, so late at night "tomorrow" follows the evening still on screen.
  static func moved(_ block: Block, _ to: Later, now: Date, calendar cal: Calendar, planner: PlannerPreferences = PlannerPreferences()) -> Date {
    let today = planner.anchorDay(containing: now, calendar: cal), own = planner.anchorDay(containing: block.start, calendar: cal)
    func on(_ day: Date) -> Date {
      let days = cal.dateComponents([.day], from: own, to: cal.startOfDay(for: day)).day ?? 0
      return cal.date(byAdding: .day, value: days, to: block.start) ?? block.start
    }
    switch to {
    case .hour:
      if block.start > now { return block.start.addingTimeInterval(3600) }
      return Date(timeIntervalSinceReferenceDate: (now.timeIntervalSinceReferenceDate / 300).rounded(.up) * 300 + 3600)
    case .tomorrow: return on(cal.date(byAdding: .day, value: 1, to: today)!)
    case .nextWeek:
      let into = cal.dateComponents([.day], from: cal.dateInterval(of: .weekOfYear, for: own)!.start, to: own).day ?? 0
      let week = cal.dateInterval(of: .weekOfYear, for: cal.date(byAdding: .day, value: 7, to: today)!)!.start
      return on(cal.date(byAdding: .day, value: into, to: week)!)
    }
  }
  static func move(_ block: Block, _ to: Later, env: AppEnvironment) {
    var b = block
    b.start = moved(block, to, now: AppClock.now, calendar: env.calendar, planner: env.store.settings.planner)
    b.end = b.start.addingTimeInterval(block.end.timeIntervalSince(block.start))
    guard b.start != block.start else { return }
    env.apply(.move, before: block, after: b, reason: "Reschedule block")
  }
  static func delete(_ block: Block, env: AppEnvironment) {
    env.apply(.remove, before: block, after: nil, reason: "Delete block")
  }
}

// MARK: - Completion checkbox

/// The round check on a task block: a real toggle, centred, scaled to the block height.
struct BlockCheck: View {
  let done: Bool
  let color: Color
  let size: CGFloat
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      ZStack {
        Circle().strokeBorder(color, lineWidth: size < 11 ? 1.2 : 1.5)
        if done { Circle().fill(color) }
        if done || hovering {
          Image(systemName: "checkmark")
            .font(.system(size: size * 0.5, weight: .heavy))
            .foregroundStyle(done ? Theme.surface : color)
        }
      }
      .frame(width: size, height: size)
      .modifier(CheckPop(isOn: done))
      .opacity(done || hovering ? 0.95 : 0.6)
      .scaleEffect(hovering ? 1.1 : 1)
      .frame(width: size + 8, height: size + 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .animation(DS.animation(Theme.Motion.hover), value: hovering)
    .animation(DS.animation(Theme.Motion.spring), value: done)
    .pointerStyle(.link)
    .accessibilityLabel(done ? "Mark not done" : "Mark done")
  }
}

// MARK: - Detail popover (right click)

/// The one block card, opened by click or right-click from Calendar, Today and the overflow list.
struct BlockInspector: View {
  private let snapshot: Block
  var close: () -> Void
  init(block: Block, close: @escaping () -> Void) { snapshot = block; self.close = close }
  /// Always the live block, so its state (done, pinned, moved) is current while the card is open.
  private var block: Block { store.block(snapshot.id) ?? snapshot }
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore

  var body: some View {
    let task = store.task(block.taskId)
    let goal = store.goal(block.goalId ?? task?.goalId)
    let milestone = task?.milestoneId.flatMap { id in store.milestones.first { $0.id == id } }
    let done = block.completedAt != nil
    VStack(alignment: .leading, spacing: 12) {
      if let goal {
        HStack(spacing: 6) {
          GoalDot(color: Theme.goal(goal.colorIndex).solid, size: 8)
          Text(goal.title).font(Theme.Font.bodyMedium).foregroundStyle(Theme.goal(goal.colorIndex).text)
          if goal.isSupportArea {
            Text("Support area").font(Theme.Font.caption).foregroundStyle(Theme.faint)
          } else {
            PriorityPill(priority: goal.priority)
          }
        }
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(block.title).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink).strikethrough(done)
        Text(
          TimeFormat.longDay(block.start) + "\n"
            + CalendarTileTime.range(block.start, block.end) + " · " + TimeFormat.duration(minutes: block.minutes)
        )
        .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
      }
      VStack(alignment: .leading, spacing: 6) {
        if let milestone {
          Text(milestone.title).font(Theme.Font.ui).foregroundStyle(Theme.ink2)
        }
        let focus = focusMinutes(task: task)
        Text(focus == 0 ? "No focus in the last 2 weeks" : TimeFormat.duration(minutes: focus) + " focus, last 2 weeks")
          .font(Theme.Font.ui).foregroundStyle(Theme.ink2)
      }
      // Q2: opening a goal block without a task asks once what it's for.
      if GoalBlockPrompt.needsTask(block) { GoalBlockTaskPrompt(blockID: block.id, panel: false) }
      if let task, block.kind == .task {
        HStack(spacing: 8) {
          KeepWholeRow(task: task)
          Spacer(minLength: 8)
          AddTimeMenu(task: task)
        }
      }
      if let task {
        TaskNotesField(task: task).id(task.id)
        if !task.subtasks.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            ForEach(task.subtasks) { sub in
              Toggle(
                isOn: Binding(
                  get: { sub.isDone },
                  set: { value in
                    Actions.setPartDone(value, taskId: task.id, partId: sub.id, store: store)
                    env.mirror([])
                  })
              ) { Text(sub.title).font(Theme.Font.ui) }
              .toggleStyle(CheckToggleStyle())
            }
          }
        }
      }
      if !done {
        VStack(alignment: .leading, spacing: 6) {
          Text("Open at start").font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
          if let task, let shared = task.openAtStart, !shared.isEmpty {
            Text("From the task: " + shared.map(\.name).joined(separator: ", ")).font(Theme.Font.body).foregroundStyle(Theme.muted)
              .lineLimit(2)
          }
          OpenAtStartEditor(items: Binding(
            get: { store.blocks.first { $0.id == block.id }?.openAtStart ?? [] },
            set: { v in
              guard var b = store.blocks.first(where: { $0.id == block.id }) else { return }
              b.openAtStart = v.isEmpty ? nil : v
              store.upsert(b, in: \.blocks)
            }))
        }
      }
      if !done { LastTimeLine(title: block.title, goalId: goal?.id, compact: true) }
      NotesSection(taskId: task?.id, blockId: block.id, title: block.title, goalId: goal?.id)
      HistorySection(title: block.title, goalId: goal?.id, taskId: task?.id, blockId: block.id, done: done)
      let notesFound = journal(task: task, goal: goal)
      if !notesFound.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("Journal").font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
          ForEach(notesFound) { r in
            VStack(alignment: .leading, spacing: 1) {
              Text(TimeFormat.date(r.date))
                .font(Theme.Font.number(11, .medium)).foregroundStyle(Theme.faint)
              Text(r.text).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(2)
            }
          }
        }
      }
      Button {
        FocusLaunchSource.record(key: FocusOriginKey.calendar(block.id), blockId: block.id, taskId: block.taskId)
        close()
        env.startFocus(block: block)
      } label: {
        Label("Start focus", systemImage: "play.fill").labelStyle(.titleAndIcon)
      }
      .buttonStyle(.ds(.primary, fullWidth: true))
      .disabled(done)
      HStack(spacing: 6) {
        Button(done ? "Not done" : "Done") {
          Actions.setDone(!done, block: block, env: env)
          close()
        }
        .buttonStyle(.ds(.secondary, size: .small, fullWidth: true))
        if !done, block.kind == .task {
          Button("Partly done") { PartlyDoneBlockFlow.apply(block, env: env); close() }
            .buttonStyle(.ds(.secondary, size: .small, fullWidth: true)).fixedSize(horizontal: true, vertical: false)
        }
      }
      HStack(spacing: 6) {
        Menu("Reschedule") {
          Button(block.start > AppClock.now ? "1 hour later" : "In 1 hour") { BlockActions.move(block, .hour, env: env); close() }
          Button("Tomorrow") { BlockActions.move(block, .tomorrow, env: env); close() }
          Button("Next week") { BlockActions.move(block, .nextWeek, env: env); close() }
        }
        .menuStyle(.button).buttonStyle(.ds(.secondary, size: .small, fullWidth: true))
        IconButton(block.isPinned ? "pin.fill" : "pin", label: block.isPinned ? "Unpin" : "Pin", size: 26) {
          var b = block
          b.isPinned.toggle()
          env.apply(.edit, before: block, after: b, reason: "Change pin")
          close()
        }
        IconButton("lock.shield", label: "Make protected", size: 26) {
          close()
          Workspace.shared.newProtected = ProtectedSeed(
            start: block.start, end: block.end, goalId: block.goalId ?? task?.goalId,
            milestoneId: nil, taskId: task == nil ? nil : block.taskId, replacing: block)
        }
        if block.taskId != nil {
          IconButton("tray.and.arrow.down", label: "Take off calendar", size: 26) {
            BlockActions.unschedule(block, env: env)
            close()
          }
        } else {
          IconButton("trash", label: "Delete", size: 26, tint: Theme.bad) {
            BlockActions.delete(block, env: env)
            close()
          }
        }
      }
    }
    .padding(16)
    .frame(width: 300)
    .doBearAppearance()
  }

  private func row(_ symbol: String, _ text: String) -> some View {
    HStack(spacing: 7) {
      Image(systemName: symbol).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.faint).frame(width: 14)
      Text(text).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(1)
    }
  }

  private func focusMinutes(task: TaskItem?) -> Int {
    let since = AppClock.now.addingTimeInterval(-14 * 86_400)
    let sessions = store.sessions.filter { s in
      s.start >= since && (s.blockId == block.id || (task != nil && s.taskId == task?.id))
    }
    return Int((TimeCredit.focusHours(sessions, now: AppClock.now) * 60).rounded())
  }

  private func journal(task: TaskItem?, goal: Goal?) -> [Reflection] {
    let keys = [block.title, task?.title, goal?.title].compactMap { $0 }.filter { $0.count >= 3 }
    guard !keys.isEmpty else { return [] }
    return Array(
      store.reflections
        .filter { r in !r.text.isEmpty && keys.contains { r.text.localizedCaseInsensitiveContains($0) } }
        .sorted { $0.date > $1.date }
        .prefix(2))
  }
}

/// The task's notes on its block card. Only typing here is saved: a card opened before the task was chosen, or before
/// its notes changed elsewhere, never puts an older version back.
struct TaskNotesField: View {
  let task: TaskItem
  @EnvironmentObject private var store: DataStore
  @State private var text: String
  @State private var saved: String

  init(task: TaskItem) {
    self.task = task
    _text = State(initialValue: task.notes)
    _saved = State(initialValue: task.notes)
  }

  var body: some View {
    TextField("Notes", text: $text, axis: .vertical)
      .textFieldStyle(.plain).font(Theme.Font.ui).foregroundStyle(Theme.ink2)
      .lineLimit(2...6)
      .padding(8)
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
      .onSubmit(save)
      .onChange(of: task.notes) { _, new in
        if text == saved { text = new }
        saved = new
      }
      .keepsTyping(task.id, value: text, save: save)
      .onDisappear(perform: save)
  }

  private func save() {
    guard text != saved, var t = store.task(task.id) else { return }
    saved = text
    guard t.notes != text else { return }
    t.notes = text
    store.upsert(t, in: \.tasks)
  }
}

struct EventInspector: View {
  let event: ExternalEvent
  let hidden: Bool
  var close: () -> Void
  @EnvironmentObject var store: DataStore
  @State private var added = false
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 6) {
        RoundedRectangle(cornerRadius: 1.5).fill(Theme.meetingEdge).frame(width: 3, height: 12)
        Text(event.calendarTitle).font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted)
      }
      VStack(alignment: .leading, spacing: 3) {
        Text(hidden ? "Busy" : event.title).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink)
        Text(
          TimeFormat.longDay(event.start) + "\n"
            + CalendarTileTime.range(event.start, event.end) + " · "
            + TimeFormat.duration(minutes: Int(event.end.timeIntervalSince(event.start) / 60))
        )
        .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
      }
      if !hidden, let location = event.location {
        Label(location, systemImage: "mappin.and.ellipse").font(Theme.Font.ui).foregroundStyle(Theme.ink2).lineLimit(2)
      }
      if let link = (event.isDoBearUserEvent ? nil : event.url) ?? Self.link(in: event.title) ?? event.location.flatMap(Self.link(in:)), !hidden {
        Link(destination: link) {
          Label(link.host() ?? link.absoluteString, systemImage: "link").font(Theme.Font.ui)
        }
      }
      if event.isEditable && !hidden {
        Button {
          close()
          let e = event
          DispatchQueue.main.async { Workspace.shared.newEvent = .edit(e) }
        } label: { Label("Edit", systemImage: "pencil").labelStyle(.titleAndIcon) }
          .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      } else if !event.isEditable {
        Text("Read-only calendar").font(Theme.Font.caption).foregroundStyle(Theme.faint)
      }
      if !hidden {
        NotesSection(eventId: event.id, title: event.title)
        HistorySection(title: event.title, done: false)
        Button {
          let task = TaskItem(
            title: "Prep: " + event.title, notes: CalendarTileTime.range(event.start, event.end),
            estimateMinutes: 15, dueDate: event.start)
          withAnimation(DS.animation(Theme.Motion.list)) { store.upsert(task, in: \.tasks) }
          added = true
        } label: {
          Label(added ? "Prep task added" : "Prep task", systemImage: added ? "checkmark" : "plus")
            .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.ds(.secondary, fullWidth: true))
        .disabled(added)
      }
    }
    .padding(16)
    .frame(width: 280)
    .doBearAppearance()
  }
  static func link(in text: String) -> URL? {
    let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    return detector?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text))?.url
  }
}
