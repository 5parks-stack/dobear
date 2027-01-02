import DoBearCore
import DoBearPlanner
import SwiftUI

struct TaskPartRows: View {
  let task: TaskItem
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment

  /// The Tasks row already shows the progress line in its meta row.
  var showsHeader = true

  var body: some View {
    // Owner parts only; the system split (Progress so far / Remaining) is reported in the progress line's minutes.
    let parts = SubtaskPromotion.userParts(task)
    if !task.subtasks.isEmpty, showsHeader || !parts.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        if showsHeader, let line = TaskFlow.progressLine(task, store: store) {
          Text(line.text).font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
        }
        ForEach(parts) { part in
          Button {
            Actions.setPartDone(!part.isDone, taskId: task.id, partId: part.id, store: store)
          } label: {
            Label(part.title, systemImage: part.isDone ? "checkmark.square.fill" : "square")
              .strikethrough(part.isDone).foregroundStyle(part.isDone ? Theme.muted : Theme.ink2)
              .font(Theme.Font.ui).lineLimit(1)
          }
          .buttonStyle(.plain)
          .partDrag(task: task, part: part)
          .contextMenu {
            if !part.isDone, let minutes = part.estimateMinutes, minutes > 0 {
              Button("Start focus") {
                let now = AppClock.now
                var block = store.blocks.first { $0.subtaskId == part.id && $0.completedAt == nil && $0.end > now }
                  ?? Block(title: task.title, taskId: task.id, goalId: task.goalId, start: now,
                           end: now.addingTimeInterval(Double(minutes) * 60))
                TaskParts.link(&block, to: part, of: task)
                env.startFocus(block: block)
              }
            }
            if SubtaskPromotion.canPromote(partId: part.id, of: task) {
              Button("Make into task") { TaskFlow.makeTask(fromPart: part.id, taskId: task.id, store: store, env: env) }
            }
          }
        }
      }
    }
  }
}

extension View {
  /// An open part drags onto the calendar (and Today's drop areas) like a whole task, as "Task › Part".
  func partDrag(task: TaskItem, part: Subtask) -> some View { modifier(PartDragSource(task: task, part: part)) }
}

private struct PartDragSource: ViewModifier {
  let task: TaskItem
  let part: Subtask
  @EnvironmentObject var store: DataStore
  func body(content: Content) -> some View {
    if PartDrop.draggable(part, of: task) {
      let title = TaskParts.title(task, part: part)
      content
        .onDrag {
          CalendarDrag.shared.begin(TaskDragPayload.part(task.id, part.id), title: title, minutes: PartDrop.minutes(part),
                                    goalIndex: store.goal(task.goalId)?.colorIndex ?? 7)
        } preview: {
          Text(title).font(Theme.Font.uiMedium).padding(.horizontal, 12).frame(height: 30).floating(radius: 8)
            .shadow(color: .black.opacity(0.22), radius: 14, y: 8)
        }
        .pointerStyle(.grabIdle)
    } else {
      content
    }
  }
}
