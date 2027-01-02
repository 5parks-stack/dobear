import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// What a new task starts with: the list (Tasks view) and optionally a goal.
struct NewTaskSeed: Identifiable, Hashable {
  let id = UUID()
  var listId: UUID?
  var goalId: UUID?
  /// Drag-to-create on the calendar: the new task is also scheduled here.
  var slot: DateInterval? = nil
  /// The list open in the Tasks view, when Tasks is showing a custom list.
  @MainActor static func current() -> NewTaskSeed {
    let key = UserDefaults.standard.string(forKey: TasksPrefs.list) ?? ""
    return NewTaskSeed(listId: AppEnvironment.shared.screen == .tasks ? UUID(uuidString: key) : nil)
  }
}

/// The deterministic parts of building a task from the sheet's fields (tested in isolation).
enum NewTaskDraft {
  static let estimates = [5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240]
  static func tags(_ text: String) -> [String] { TaskRules.tags(in: text) }
}

/// "New task": title, goal and due date; the rest under More options. Return saves, Esc or ✕ closes.
struct NewTaskSheet: View {
  let seed: NewTaskSeed
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @State private var title = ""
  @State private var notes = ""
  @State private var goalId: UUID?
  @State private var milestoneId: UUID?
  @State private var listId: UUID?
  @State private var tagText = ""
  @State private var estimate = 30
  @State private var estimateTouched = false
  @State private var hasDue = false
  @State private var due = AppCalendar.today(now: AppClock.now)
  @State private var energy: EnergyTag?
  @State private var subtasks: [String] = []
  @State private var subtask = ""
  @FocusState private var focus: Field?
  private enum Field { case title, notes, tags, subtask }

  var body: some View {
    SheetChrome(title: "New task", width: 480, close: close) {
      VStack(alignment: .leading, spacing: 10) {
        field {
          TextField("Title", text: $title).textFieldStyle(.plain).font(Theme.Font.bodyLargeStrong).focused($focus, equals: .title)
        }
        row("Goal") {
          menu(store.goal(goalId)?.title ?? "None") {
            Button("None") { goalId = nil; milestoneId = nil }
            ForEach(store.goals) { g in Button(g.title) { goalId = g.id; milestoneId = nil } }
          }
          let ms = store.milestones.filter { $0.goalId == goalId && !$0.isDone }.sorted { $0.order < $1.order }
          if goalId != nil, !ms.isEmpty {
            menu(ms.first { $0.id == milestoneId }?.title ?? "No milestone") {
              Button("No milestone") { milestoneId = nil }
              ForEach(ms) { m in Button(m.title) { milestoneId = m.id } }
            }
          }
        }
        row("Due") {
          DSSwitch(isOn: $hasDue)
          if hasDue { DatePicker("", selection: $due, displayedComponents: .date).labelsHidden().fixedSize() }
          Spacer(minLength: 0)
        }
        MoreOptions {
          VStack(alignment: .leading, spacing: 10) {
            field {
              TextField("Notes", text: $notes, axis: .vertical).textFieldStyle(.plain).font(Theme.Font.ui).lineLimit(2...5)
                .focused($focus, equals: .notes)
            }
            row("List") {
              let lists = TaskLists.all(store)
              menu(lists.first { $0.id == listId }?.name ?? "Unsorted") {
                Button("Unsorted") { listId = nil }
                ForEach(lists) { l in Button(l.name) { listId = l.id } }
              }
              TextField("Tags", text: $tagText).textFieldStyle(.plain).font(Theme.Font.ui).focused($focus, equals: .tags)
                .padding(.horizontal, 8).frame(height: 26)
                .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            row("Estimate") {
              menu(TimeFormat.duration(minutes: estimate)) {
                ForEach(NewTaskDraft.estimates, id: \.self) { m in Button(TimeFormat.duration(minutes: m)) { estimate = m; estimateTouched = true } }
              }
              Stepper("", value: Binding(get: { estimate }, set: { estimate = max(5, min(600, $0)); estimateTouched = true }), in: 5...600, step: 5)
                .labelsHidden()
              Spacer(minLength: 8)
              Text("Energy").font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted)
              menu(energy?.displayName ?? "Any") {
                Button("Any") { energy = nil }
                ForEach(EnergyTag.allCases, id: \.self) { e in Button(e.displayName) { energy = e } }
              }
            }
            VStack(alignment: .leading, spacing: 4) {
              ForEach(Array(subtasks.enumerated()), id: \.offset) { i, s in
                HStack(spacing: 8) {
                  Circle().strokeBorder(Theme.line2, lineWidth: 1.25).frame(width: 12, height: 12)
                  Text(s).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
                  Spacer()
                  IconButton("xmark", label: "Remove subtask", size: 18) { subtasks.remove(at: i) }
                }
              }
              HStack(spacing: 8) {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 12)
                TextField("Add subtask", text: $subtask).textFieldStyle(.plain).font(Theme.Font.ui).focused($focus, equals: .subtask)
                if !subtask.trimmingCharacters(in: .whitespaces).isEmpty {
                  Button("Add", action: addSubtask).buttonStyle(.ds(.ghost, size: .small)).keyboardShortcut(.return, modifiers: .command)
                }
              }
            }
            .padding(.top, 2)
          }
        }
        .padding(.top, 2)
      }
    } footer: {
      Spacer()
      Button("Cancel", action: close).buttonStyle(.ds(.secondary))
      Button("Add task", action: save).buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .onAppear {
      listId = seed.listId
      goalId = seed.goalId
      if let slot = seed.slot {
        estimate = max(5, Int(slot.duration / 60))
        estimateTouched = true
      }
    }
    .onChange(of: title) { _, t in
      if !estimateTouched, let m = TaskText.minutes(in: t) { estimate = m }
    }
    .onExitCommand(perform: close)
    .undoableDraft($goalId, "Goal").undoableDraft($milestoneId, "Milestone").undoableDraft($listId, "List")
    .undoableDraft($estimate, "Estimate").undoableDraft($hasDue, "Due date").undoableDraft($due, "Due date")
    .undoableDraft($energy, "Energy").undoableDraft($subtasks, "Subtasks")
  }

  private func field<C: View>(@ViewBuilder _ c: () -> C) -> some View {
    c().padding(.horizontal, 10).padding(.vertical, 8)
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
  }
  private func row<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
    HStack(spacing: 8) {
      Text(label).font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted).frame(width: 58, alignment: .leading)
      c()
    }
    .frame(minHeight: 28)
  }
  private func menu<C: View>(_ title: String, @ViewBuilder _ items: () -> C) -> some View {
    Menu { items() } label: {
      Text(title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
    }
    .menuStyle(.button).buttonStyle(.ds(.secondary, size: .small)).fixedSize()
  }

  private func addSubtask() {
    let s = subtask.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !s.isEmpty else { return }
    subtasks.append(s)
    subtask = ""
    focus = .subtask
  }

  private func save() {
    let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    addSubtask()
    var t = TaskItem(title: name, goalId: goalId, milestoneId: milestoneId,
                     notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                     subtasks: subtasks.map { Subtask(title: $0) }, estimateMinutes: max(5, estimate),
                     dueDate: hasDue ? due : nil, energy: energy, tags: NewTaskDraft.tags(tagText))
    t.listId = listId
    withAnimation(DS.animation(Theme.Motion.list)) { store.upsert(t, in: \.tasks) }
    if let slot = seed.slot {
      env.apply(.add, before: nil, after: Block(title: t.title, taskId: t.id, goalId: t.goalId, start: slot.start, end: slot.end),
                reason: "Schedule task")
    }
    close()
  }
  private func close() { ws.newTask = nil }
}

/// The "New task" header button.
struct NewTaskButton: View {
  var listId: UUID?
  var compact = false
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    if compact {
      IconButton("plus", label: "New task  ⌘N", size: 22) { ws.newTask = NewTaskSeed(listId: listId) }
    } else {
      Button { ws.newTask = NewTaskSeed(listId: listId) } label: { Label("New task", systemImage: "plus") }
        .buttonStyle(.ds(.secondary, size: .small)).help("New task  ⌘N")
    }
  }
}
