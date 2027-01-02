import Combine
import DoBearCore
import DoBearFocus
import SwiftUI

/// Bug 2 (round 7c): ticking off the focused task or block anywhere (Today, the calendar, the menu bar,
/// the inspector) ends the session cleanly. The engine records it and fires `ended`, which closes
/// every focus window and shows the result card once.
@MainActor enum FocusCompletionWatcher {
  private static weak var installed: AppEnvironment?

  static func install(_ env: AppEnvironment) {
    guard installed !== env else { return }
    installed = env
    // Raw data (with tombstones) so a deleted block is seen; this runs off `body`, once per mutation.
    env.store.$data
      // A tick queued before Undo and Start must never end the next session.
      .compactMap { [weak env] data -> UUID? in
        guard let session = env?.engine.session,
              FocusEngine.workDone(session, blocks: data.blocks, tasks: data.tasks) else { return nil }
        return session.id
      }
      .receive(on: RunLoop.main)
      .sink { [weak env] id in
        guard let env else { return }
        if env.engine.session?.id == id {
          env.engine.endBecauseWorkDone()
        }
      }
      .store(in: &env.observers)
    // Closing windows and the result card happen once in `FocusPanels.sessionEnded` (via `engine.ended`).
    env.engine.ended
      .receive(on: RunLoop.main)
      .sink { [weak env] session in
        guard let env else { return }
        TimeRuleFlow.sessionEnded(session, env: env)
      }
      .store(in: &env.observers)
  }
}

@MainActor enum TimeRuleFlow {
  /// A session ended (any path). Cancelled sessions are tombstoned and count for nothing.
  static func sessionEnded(_ ended: FocusSession, env: AppEnvironment) {
    let d = env.store.data
    let s = d.sessions.first { $0.id == ended.id } ?? ended
    guard !s.isDeleted, s.end != nil else { return }
    let data = env.store.data
    let taskId = s.taskId ?? s.blockId.flatMap { id in data.blocks.first { $0.id == id }?.taskId }
    guard let taskId, let task = data.tasks.first(where: { $0.id == taskId }),
      !task.isDone else { return }
    if let updated = TimeCredit.recordingParts(s, task: task, data: data), TaskParts.remaining(updated) != nil {
      env.store.mutate { d in _ = TimeCredit.bankingParts(s, in: &d, now: AppClock.now) }
      env.mirror([])
      return
    }
    guard TaskParts.allocatedMinutes(task) == nil,
          let updated = TimeCredit.recordingFocus(s, task: task, blocks: data.blocks, sessions: data.sessions)
    else { return }
    // Partial progress is bookkeeping of what happened, not a user action: not its own undo step.
    env.store.mutate(undoable: false) { d in
      if let i = d.tasks.firstIndex(where: { $0.id == updated.id }) { var t = updated; t.updatedAt = AppClock.now; d.tasks[i] = t }
    }
  }


}

struct InterruptedReview: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore

  var body: some View {
    if let session = store.data.interruptedSessions?.first {
      InterruptedRow(session: session).id(session.id)
    }
  }
}

struct InterruptedRow: View {
  let session: FocusSession
  @EnvironmentObject var env: AppEnvironment
  @State private var minutes: Int
  init(session: FocusSession) {
    self.session = session
    _minutes = State(initialValue: Int(TimeCredit.workSeconds(session) / 60))
  }
  var body: some View {
    PromptCard(title: "Interrupted focus", close: later) {
      Text(session.title)
      HStack(spacing: 6) {
        Text("Logged")
        TextField("Minutes", value: $minutes, format: .number).frame(width: 54)
          .multilineTextAlignment(.trailing).foregroundStyle(Theme.ink)
        Text("min")
      }.font(Theme.Font.body).foregroundStyle(Theme.muted)
    } footer: {
      Button("Later", action: later).buttonStyle(.ds(.ghost, size: .small)).keyboardShortcut(.cancelAction)
      Button("Discard") { resolve(false) }.buttonStyle(.ds(.secondary, size: .small))
      Button("Log focus") { resolve(true) }.buttonStyle(.ds(.primary, size: .small))
        .disabled(minutes <= 0 || Double(minutes) * 60 > AppClock.now.timeIntervalSince(session.start))
    }
  }
  private func later() { env.reviewingInterrupted = false }
  private func resolve(_ save: Bool) {
    var value = session
    value.updatedAt = AppClock.now
    if minutes != Int(TimeCredit.workSeconds(session) / 60) {
      value.pomodoro = nil
      value.pausedSeconds = 0
      value.end = value.start.addingTimeInterval(Double(minutes) * 60)
    }
    env.store.mutate(undoable: false) { d in
      d.interruptedSessions?.removeAll { $0.id == session.id }
      if !save {
        value.deletedAt = value.updatedAt
        d.activity[session.id] = nil
      }
      d.sessions.append(value)
    }
    if save { TimeRuleFlow.sessionEnded(value, env: env) }
    if env.store.data.interruptedSessions?.isEmpty == true { env.reviewingInterrupted = false }
  }
}
