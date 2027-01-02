import DoBearCore
import DoBearPlanner
import SwiftUI

/// In place of an empty Unscheduled list: one quiet line with the next free time, and what to do with it.
struct AllScheduledLine: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var adding = false
  @State private var title = ""
  @FocusState private var focused: Bool

  private struct Gap { var free: DateInterval?; var pull: ChangeSet? }

  /// The planner's own free time for the rest of today, and the task from later this week that fits it.
  private var gap: Gap {
    let day = env.currentWorkDay
    let week = env.calendar.dateInterval(of: .weekOfYear, for: day.start)
    let input = env.input(DateInterval(start: day.start, end: max(day.end, week?.end ?? day.end)))
    guard let free = PullForward.nextFree(input: input, day: day) else { return Gap() }
    return Gap(free: free, pull: PullForward.proposal(input: input, day: day, gap: free))
  }

  private var status: String {
    // Tasks due today without a block show under Anytime today, so "All scheduled" would be wrong.
    if !env.inbox.isEmpty { return "Nothing else unscheduled" }
    return store.tasks.contains { !$0.isDone } ? "All scheduled ✓" : "Nothing to schedule"
  }

  var body: some View {
    let gap = gap
    VStack(alignment: .leading, spacing: 8) {
      Text(status + (gap.free.map {
        " · Next free " + TimeFormat.duration(minutes: Int($0.duration / 60)) + " at " + TimeFormat.time($0.start)
      } ?? ""))
        .font(Theme.Font.ui).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
      if adding {
        TextField("Add a task", text: $title).focused($focused).fieldWell()
          .onSubmit(add)
          .onExitCommand { adding = false; title = "" }
          .onChange(of: focused) { _, now in if !now, title.trimmingCharacters(in: .whitespaces).isEmpty { adding = false } }
      } else {
        HStack(spacing: 6) {
          if let pull = gap.pull {
            Button("Pull work forward") { env.proposeChangeSet(pull) }.disabled(store.pendingChangeSet != nil)
          }
          Button("Add a task") { adding = true; DispatchQueue.main.async { focused = true } }
        }
        .buttonStyle(.ds(.secondary, size: .small))
      }
    }
    .padding(.vertical, 12)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func add() {
    let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    withAnimation(DS.animation(Theme.Motion.list)) { store.upsert(TaskItem(title: text), in: \.tasks) }
    title = ""
    adding = false
  }
}
