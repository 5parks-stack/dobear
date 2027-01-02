import DoBearCore
import DoBearPlanner
import SwiftUI

/// Round 7b screens: lists, waiting/either-or/after tasks, filter popover, linked notes.
@MainActor enum R7bDemo {
  static func seed(_ store: DataStore) {
    guard (store.data.taskLists ?? []).isEmpty else { return }
    let now = AppClock.now
    let shopping = TaskList(name: "Shopping", colorIndex: 2, symbol: "cart", order: 0)
    let chain = TaskList(name: "Chain deal", colorIndex: 5, symbol: "scissors", order: 1)
    var draft = TaskItem(title: "Price the chain deal", estimateMinutes: 45, tags: ["chain"]); draft.listId = chain.id
    var sign = TaskItem(title: "Sign the chain agreement", estimateMinutes: 15); sign.listId = chain.id
    sign.dependsOn = [draft.id]; sign.conditionNote = "the owner accepts the price"
    var review = TaskRules.markWaiting(TaskItem(title: "Pilot in three branches", subtasks: [Subtask(title: "Choose the branches", isDone: true), Subtask(title: "Import their clients", isDone: true), Subtask(title: "Train the staff")], tags: ["chain"]), on: "the chain’s client list", until: nil)
    review.listId = chain.id
    let (gym, run) = TaskRules.linkChoice(TaskItem(title: "Gym: pull day", estimateMinutes: 60), TaskItem(title: "Run by the river", estimateMinutes: 60))
    var coffee = TaskItem(title: "Buy coffee beans", estimateMinutes: 10, tags: ["flat"]); coffee.listId = shopping.id
    var done = TaskItem(title: "Order business cards", estimateMinutes: 10); done.listId = shopping.id; done.completedAt = now.addingTimeInterval(-3600)
    store.mutate(undoable: false) { d in
      d.taskLists = [shopping, chain]
      d.tasks += [draft, sign, review, gym, run, coffee, done]
      d.notes = (d.notes ?? []) + [Note(text: "# Chain deal\n- [ ] Price for twelve branches\n- [x] Start date", taskId: draft.id, subjectTitle: draft.title, now: AppClock.now)]
    }
  }

  static func render(_ env: AppEnvironment, _ render: (String, AnyView) throws -> Void) throws {
    let store = env.store
    seed(store)
    let d = UserDefaults.standard
    let ws = Workspace.shared
    ws.taskQuery = "is:open"
    d.set("tasks", forKey: TasksPrefs.mode); d.set("", forKey: TasksPrefs.list); d.set("none", forKey: TasksPrefs.group)
    env.screen = .tasks
    try render("r7b-tasks", AnyView(RootView()))
    d.set("list", forKey: TasksPrefs.group)
    try render("r7b-tasks-grouped", AnyView(RootView()))
    d.set("none", forKey: TasksPrefs.group)
    d.set("notes", forKey: TasksPrefs.mode)
    try render("r7b-notes", AnyView(RootView()))
    d.set("tasks", forKey: TasksPrefs.mode)
    var sort = SearchSortBox()
    try render("r7b-filter-popover", AnyView(FilterPopover(sort: Binding(get: { sort.value }, set: { sort.value = $0 }), chips: .constant(["is:overdue", "#chain"]))
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12)).fixedSize()))
    if let t = store.tasks.first(where: { $0.title == "Sign the chain agreement" }) {
      try render("r7b-task-detail", AnyView(TaskDetailView(task: t)))
    }
    if let n = store.notes.first(where: { $0.text.hasPrefix("# Chain deal") }) {
      try render("r7b-note-links", AnyView(NoteEditorSheet(note: n)))
    }
    if let t = store.tasks.first(where: { $0.title == "Pilot in three branches" }) {
      try render("r7b-waiting-sheet", AnyView(WaitingSheet(task: t) {}))
    }
    env.screen = .week
  }
}

private struct SearchSortBox { var value: SearchSort = .due }
