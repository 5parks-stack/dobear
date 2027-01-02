import DoBearCore
import DoBearPlanner
import SwiftUI

/// The detail view for anything search or a list opens.
struct ItemDetailSheet: View {
  let target: DetailTarget
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    Group {
      switch target {
      case .task(let id):
        if let t = store.linkedTask(id) { TaskDetailView(task: t) } else { missing }
      case .block(let id):
        if let b = store.blocks.first(where: { $0.id == id }) { BlockInspector(block: b) { ws.detail = nil } } else { missing }
      case .event(let id):
        if let e = env.events.first(where: { $0.id == id }) {
          EventInspector(event: e, hidden: e.isPrivate || store.settings.ai.privateCalendarIds.contains(e.calendarId)) { ws.detail = nil }
        } else { missing }
      case .goal(let id):
        if let g = store.linkedGoal(id) { GoalEditor(goal: g) } else { missing }
      case .milestone(let id):
        if let m = store.milestones.first(where: { $0.id == id }), let g = store.linkedGoal(m.goalId) { GoalEditor(goal: g) } else { missing }
      case .note(let id):
        if let n = store.notes.first(where: { $0.id == id }) {
          Color.clear.frame(width: 1, height: 1).onAppear { ws.detail = nil; DispatchQueue.main.async { ws.noteEditor = n } }
        } else { missing }
      case .journal(let id):
        if let r = store.reflections.first(where: { $0.id == id }) {
          Color.clear.frame(width: 1, height: 1).onAppear { ws.detail = nil; DispatchQueue.main.async { ws.journalEditor = r } }
        } else { missing }
      case .feedback(let id):
        if let f = store.feedback.first(where: { $0.id == id }) {
          FeedbackHistorySheet(target: HistoryTarget(title: f.title, goalId: f.goalId))
        } else { missing }
      }
    }
    .background(Theme.surface)
    .onExitCommand { ws.detail = nil }
  }
  private var missing: some View {
    EmptyState(symbol: "questionmark", title: "Not found").frame(width: 300).padding()
  }
}

/// A task opened from search or a list: the Tasks inspector as a sheet.
struct TaskDetailView: View {
  let task: TaskItem
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    TaskPanel(task: task, width: 520) { ws.detail = nil }
      .frame(height: 620).background(Theme.surface).doBearAppearance()
  }
}
