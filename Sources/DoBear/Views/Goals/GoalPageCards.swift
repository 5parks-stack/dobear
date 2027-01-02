import DoBearCore
import DoBearPlanner
import SwiftUI

// Goal page (option A), lower row: recent focus sessions, history, notes and journal, as calm white cards below
// Milestones and Progress. Two columns when there is room, stacked otherwise.

/// The four cards in a two-column row (stacked when narrow).
struct GoalPageLowerCards: View {
  let goal: Goal
  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .top, spacing: 16) {
        left.frame(minWidth: 360, maxWidth: .infinity, alignment: .topLeading)
        right.frame(minWidth: 360, maxWidth: .infinity, alignment: .topLeading)
      }
      VStack(alignment: .leading, spacing: 16) {
        left
        right
      }
    }
  }
  private var left: some View {
    VStack(alignment: .leading, spacing: 16) {
      GoalSessionsCard(goalId: goal.id)
      GoalHistoryCard(goalId: goal.id)
    }
  }
  private var right: some View {
    VStack(alignment: .leading, spacing: 16) {
      GoalNotesCard(goal: goal)
      GoalJournalCard(goalId: goal.id)
    }
  }
}

/// Card title in the goal page's style.
struct GoalCardTitle: View {
  let title: String
  var count: Int? = nil
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
      if let count, count > 0 {
        Text("\(count)").font(Theme.Font.number(13, .regular)).foregroundStyle(Theme.faint)
      }
      Spacer()
    }
  }
}

/// The goal's most recent finished focus sessions: title, day and focused minutes.
struct GoalSessionsCard: View {
  @EnvironmentObject var env: AppEnvironment
  let goalId: UUID
  var limit = 5
  @EnvironmentObject var store: DataStore
  var body: some View {
    let recent = Self.sessions(goalId, store: store).prefix(limit)
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 0) {
        GoalCardTitle(title: "Recent sessions").padding(.bottom, 8)
        if recent.isEmpty {
          Text("None yet").font(Theme.Font.bodyLarge).foregroundStyle(Theme.faint).padding(.vertical, 6)
        }
        ForEach(Array(recent.enumerated()), id: \.element.id) { i, s in
          if i > 0 { Hairline() }
          row(s).contentShape(Rectangle()).onTapGesture {
            if let id = s.taskId { Workspace.shared.openTask(id, env: env) }
            else if let id = s.blockId { NoteLinks.open(.block(id), env: env) }
            else { env.go(.week); env.selectedDate = s.start }
          }
        }
      }
    }
  }

  private func row(_ s: FocusSession) -> some View {
    let minutes = Int((TimeCredit.workSeconds(s) / 60).rounded())
    return HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(goalShortDay(s.start)).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted)
        .frame(width: 84, alignment: .leading)
      Text(store.liveTitle(taskId: s.taskId, fallback: s.title)).font(Theme.Font.bodyLarge).foregroundStyle(Theme.ink)
        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
      Text(TimeFormat.duration(hours: Double(minutes) / 60)).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted)
    }
    .padding(.vertical, 10)
  }

  /// Finished, live sessions for the goal (by the session's goal, its task's or its block's), newest first.
  static func sessions(_ goalId: UUID, store: DataStore) -> [FocusSession] {
    store.sessions.filter { s in
      guard s.end != nil, !s.isDeleted, s.credited != true else { return false }
      return (s.goalId ?? store.task(s.taskId)?.goalId ?? store.block(s.blockId)?.goalId) == goalId
    }
    .sorted { $0.start > $1.start }
  }
}

/// Goal history: status changes, milestone completions and applied suggestions, newest first. Shows the latest five;
/// "Show all" opens the rest.
struct GoalHistoryCard: View {
  let goalId: UUID
  @EnvironmentObject var store: DataStore
  @State private var expanded = false

  private enum Row: Identifiable {
    case entry(GoalStatusEntry), applied(AppliedSuggestion)
    var id: UUID { switch self { case .entry(let e): e.id; case .applied(let a): a.id } }
    var date: Date { switch self { case .entry(let e): e.date; case .applied(let a): a.date } }
  }

  var body: some View {
    let rows = (GoalHistory.entries(goal: goalId, in: store.data.goalHistory ?? []).map(Row.entry)
      + AppliedSuggestions.recent(store, limit: 20, goal: goalId).map(Row.applied))
      .sorted { $0.date > $1.date }
    let shown = rows.prefix(expanded ? 30 : 5)
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 0) {
        GoalCardTitle(title: "History").padding(.bottom, 8)
        if rows.isEmpty {
          Text("Nothing yet").font(Theme.Font.bodyLarge).foregroundStyle(Theme.faint).padding(.vertical, 6)
        }
        ForEach(Array(shown.enumerated()), id: \.element.id) { i, row in
          if i > 0 { Hairline() }
          switch row {
          case .entry(let e): line(e)
          case .applied(let a): AppliedSuggestionCard(suggestion: a, compact: true).padding(.vertical, 6)
          }
        }
        if rows.count > 5 {
          Button(expanded ? "Show less" : "Show all \(rows.count)") {
            withAnimation(DS.animation(Theme.Motion.surface)) { expanded.toggle() }
          }
          .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          .padding(.top, 10)
        }
      }
    }
  }

  private func line(_ e: GoalStatusEntry) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(TimeFormat.date(e.date))
        .font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted)
        .frame(width: 52, alignment: .leading)
      StatusPill(text: e.status.label, tone: Self.tone(e.status))
      Text(e.note).font(Theme.Font.bodyLarge).foregroundStyle(Theme.ink2).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(e.note)
    }
    .padding(.vertical, 10)
  }

  static func tone(_ s: GoalHistoryStatus) -> Tone {
    switch s {
    case .ahead, .onPace, .done, .milestone: .ok
    case .behind, .atRisk: .warn
    case .notStarted: .neutral
    }
  }
}

/// Notes linked to the goal (pinned first, then newest), each opening the editor, and a one-line "Add a note".
struct GoalNotesCard: View {
  let goal: Goal
  var limit = 5
  @EnvironmentObject var store: DataStore
  @State private var draft = ""

  var body: some View {
    let notes = store.notes.filter { $0.links.contains(.goal(goal.id)) }
      .sorted { ($0.pinned ? 0 : 1, $1.updatedAt) < ($1.pinned ? 0 : 1, $0.updatedAt) }
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 0) {
        GoalCardTitle(title: "Notes", count: notes.count > limit ? notes.count : nil).padding(.bottom, 8)
        ForEach(Array(notes.prefix(limit).enumerated()), id: \.element.id) { i, n in
          if i > 0 { Hairline() }
          NoteLine(note: n, showDate: true).padding(.vertical, 9)
        }
        if !notes.isEmpty { Hairline() }
        HStack(spacing: 6) {
          Image(systemName: "plus").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 14)
          TextField("Add a note", text: $draft).textFieldStyle(.plain).font(Theme.Font.bodyLarge).onSubmit(add)
        }
        .padding(.vertical, 10)
      }
    }
  }

  private func add() {
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    withAnimation(DS.animation(Theme.Motion.list)) {
      store.upsert(Note(text: text, subjectTitle: goal.title, goalId: goal.id), in: \.noteList)
    }
    draft = ""
  }
}

/// Journal entries linked to the goal (newest three) and the composer, inside one card.
struct GoalJournalCard: View {
  let goalId: UUID
  var limit = 3
  @EnvironmentObject var store: DataStore
  var body: some View {
    let items = Journal.items(store).filter { $0.goalIds.contains(goalId) }
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 0) {
        GoalCardTitle(title: "Journal").padding(.bottom, 4)
        ForEach(Array(items.prefix(limit).enumerated()), id: \.element.id) { i, item in
          if i > 0 { Hairline() }
          JournalEntryRow(entry: item, compact: true).padding(.horizontal, -14)
        }
        JournalComposer(goalId: goalId, placeholder: "Add to journal…").padding(.top, items.isEmpty ? 6 : 10)
      }
    }
  }
}
