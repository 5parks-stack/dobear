import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI

extension FeedbackRating {
  var title: String {
    switch self {
    case .workedWell: "Worked well"
    case .okay: "Okay"
    case .didntWork: "Didn’t work"
    }
  }
  var symbol: String {
    switch self {
    case .workedWell: "hand.thumbsup"
    case .okay: "minus"
    case .didntWork: "hand.thumbsdown"
    }
  }
  /// "minus" has no filled version.
  var filledSymbol: String { self == .okay ? symbol : symbol + ".fill" }
  var tone: Tone {
    switch self {
    case .workedWell: .ok
    case .okay: .neutral
    case .didntWork: .warn
    }
  }
}

enum FeedbackTags {
  static let groups: [(FeedbackTagGroup, String, [String])] = [
    (.timeOfDay, "Time of day", SessionQualityRating.timesOfDay),
    (.environment, "Environment", ["Desk", "Home", "Office", "Café", "Phone away", "Headphones", "Quiet"]),
    (.approach, "Approach", ["Timeboxed", "Broke it down", "First thing", "Batched", "With someone", "Deadline", "Music"]),
  ]
}

/// "How did it feel?": one tap, saved on the task. Insights ranks work by it and energy-aware planning places it.
struct EnergyRow: View {
  @Binding var energy: EnergyTag?
  var body: some View {
    HStack(spacing: 6) {
      Text("How did it feel?").font(Theme.Font.ui).foregroundStyle(Theme.ink2)
      Spacer(minLength: 8)
      ForEach(EnergyTag.allCases, id: \.self) { e in
        Button { energy = energy == e ? nil : e } label: {
          Chip(text: e.displayName, symbol: energy == e ? "checkmark" : nil, style: energy == e ? .selected : .outlined)
        }
        .buttonStyle(RowButtonStyle(radius: 12))
        .accessibilityAddTraits(energy == e ? .isSelected : [])
      }
    }
  }
  static func save(_ energy: EnergyTag?, taskId: UUID, store: DataStore) {
    guard let task = store.task(taskId), task.energy != energy else { return }
    store.mutate { d in
      if let i = d.tasks.firstIndex(where: { $0.id == taskId }) { d.tasks[i].energy = energy; d.tasks[i].updatedAt = AppClock.now }
    }
  }
}

/// "How did it go?" Opened only from an "Add feedback" affordance; never on its own.
struct FeedbackCard: View {
  let target: FeedbackTarget
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @Environment(\.dismiss) private var dismiss
  @State var rating: FeedbackRating?
  @State var note = ""
  @State var tags: Set<String> = []
  @State private var energy: EnergyTag?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 3) {
          Text("How did it go?").font(Theme.Font.title).tracking(-0.2)
          Text(target.title).font(Theme.Font.ui).foregroundStyle(Theme.muted).lineLimit(1)
        }
        Spacer()
        IconButton("xmark", label: "Close", size: 24) { close() }
      }
      HStack(spacing: 8) {
        ForEach(FeedbackRating.allCases, id: \.self) { r in
          let on = rating == r
          Button {
            withAnimation(DS.animation(Theme.Motion.snappy)) { rating = r }
          } label: {
            VStack(spacing: 6) {
              Image(systemName: on ? r.filledSymbol : r.symbol).font(.system(size: 16, weight: .medium))
              Text(r.title).font(Theme.Font.uiMedium)
            }
            .foregroundStyle(on ? r.tone.text : Theme.ink2)
            .frame(maxWidth: .infinity).frame(height: 64)
            .background(on ? r.tone.surface : Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(on ? r.tone.solid.opacity(0.6) : Theme.line, lineWidth: on ? 1.5 : 1))
          }
          .buttonStyle(CardButtonStyle(radius: 10))
          .accessibilityAddTraits(on ? .isSelected : [])
        }
      }
      TextField(rating == .didntWork ? "What got in the way?" : "What made it work?", text: $note, axis: .vertical)
        .textFieldStyle(.plain).font(Theme.Font.bodyLarge).lineLimit(1...3)
        .padding(10)
        .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      if store.task(target.taskId) != nil { EnergyRow(energy: $energy) }
      VStack(alignment: .leading, spacing: 10) {
        ForEach(FeedbackTags.groups, id: \.0) { _, title, options in
          VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
            FlowLayout(spacing: 6) {
              ForEach(options, id: \.self) { tag in
                let on = tags.contains(tag)
                Button {
                  if on { tags.remove(tag) } else { tags.insert(tag) }
                } label: {
                  Chip(text: tag, symbol: on ? "checkmark" : nil, style: on ? .selected : .outlined)
                }
                .buttonStyle(RowButtonStyle(radius: 12))
              }
            }
          }
        }
      }
      HStack {
        Spacer()
        Button("Cancel") { close() }.buttonStyle(.ds(.secondary)).keyboardShortcut(.cancelAction)
        Button("Save") { save() }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction).disabled(rating == nil)
      }
    }
    .padding(20)
    .frame(width: 440)
    .background(Theme.surface)
    .onExitCommand { close() }.draftForm()
    .onAppear {
      if let id = target.existing, let f = store.feedback.first(where: { $0.id == id }) {
        rating = f.rating
        note = f.note
        tags = Set(f.tags)
      } else if tags.isEmpty {
        tags = [SessionQualityRating.timeOfDay(workedAt, calendar: AppCalendar.current)]
      }
      energy = store.task(target.taskId)?.energy
    }
  }

  /// When the work was done, so the time of day needs no answer.
  private var workedAt: Date {
    store.sessions.first { $0.id == target.sessionId }?.start ?? store.block(target.blockId)?.start
      ?? store.task(target.taskId)?.completedAt ?? AppClock.now
  }

  private func close() {
    ws.feedback = nil
    dismiss()
  }

  private func save() {
    guard let rating else { return }
    var f = store.feedback.first { $0.id == target.existing }
      ?? TaskFeedback(
        taskId: target.taskId, blockId: target.blockId, sessionId: target.sessionId, goalId: target.goalId,
        title: target.title, titleKey: TitleKey.make(target.title), rating: rating, date: AppClock.now)
    f.rating = rating
    f.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    let order = FeedbackTags.groups.flatMap(\.2)
    f.tags = tags.sorted { (order.firstIndex(of: $0) ?? 99) < (order.firstIndex(of: $1) ?? 99) }
    // A session's exact 1–5 stars survive only if they still fit the broad rating picked here.
    SessionQualityRating.reconcile(&f)
    store.upsert(f, in: \.feedbackList)
    if let id = target.taskId { EnergyRow.save(energy, taskId: id, store: store) }
    close()
  }
}

/// "Last time: 'Did it before lunch, phone in other room — worked well'" plus "See all N".
struct LastTimeLine: View {
  let title: String
  var goalId: UUID?
  var compact = false
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    let history = FeedbackRecall.history(title: title, goalId: goalId, in: store.feedback)
    if let last = FeedbackRecall.recall(title: title, goalId: goalId, feedback: store.feedback, sessions: store.sessions) {
      HStack(alignment: .firstTextBaseline, spacing: 6) {
        Image(systemName: last.rating?.symbol ?? "text.bubble").font(.system(size: 10, weight: .semibold))
          .foregroundStyle(last.rating?.tone.solid ?? Theme.muted)
        (Text("Last time: ").foregroundStyle(Theme.muted)
          + Text("“" + last.text + "”").italic().foregroundStyle(Theme.ink2))
          .font(compact ? Theme.Font.body : Theme.Font.ui)
          .lineLimit(compact ? 2 : 3)
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 4)
        if history.count > 1 || (!compact && !history.isEmpty) {
          Button("See all \(history.count)") { ws.history = HistoryTarget(title: title, goalId: goalId) }
            .buttonStyle(.plain).font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted).pointerStyle(.link)
            .fixedSize()
        }
      }
      .padding(.horizontal, 10).padding(.vertical, 8)
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
  }
}

/// History section for task and event detail views.
struct HistorySection: View {
  let title: String
  var goalId: UUID?
  var taskId: UUID?
  var blockId: UUID?
  var done: Bool
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    let history = FeedbackRecall.history(title: title, goalId: goalId, in: store.feedback, includeGoal: false)
    let allowed = Workspace.feedbackAllowed(store)
    if !history.isEmpty || (done && allowed) {
      VStack(alignment: .leading, spacing: 6) {
        HStack {
          Text("History").font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
          Spacer()
          if history.count > 2 {
            Button("See all \(history.count)") { ws.history = HistoryTarget(title: title, goalId: goalId) }
              .buttonStyle(.plain).font(Theme.Font.caption).foregroundStyle(Theme.muted)
          }
        }
        ForEach(history.prefix(2)) { FeedbackRow(feedback: $0, compact: true) }
        if done && allowed {
          Button {
            ws.feedback = FeedbackTarget(title: title, taskId: taskId, blockId: blockId, goalId: goalId)
          } label: {
            Label("Add feedback", systemImage: "text.bubble").font(Theme.Font.bodyMedium)
          }
          .buttonStyle(.ds(.ghost, size: .small))
        }
      }
    }
  }
}

struct FeedbackRow: View {
  let feedback: TaskFeedback
  var compact = false
  var showTitle = false
  var body: some View {
    HStack(alignment: .top, spacing: 8) {
      Image(systemName: feedback.rating.filledSymbol).font(.system(size: 10)).foregroundStyle(feedback.rating.tone.solid)
        .frame(width: 18, height: 18)
        .background(feedback.rating.tone.surface, in: Circle())
      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(showTitle ? feedback.title : feedback.rating.title).font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink)
          Text(TimeFormat.date(feedback.date)).font(Theme.Font.number(11, .regular))
            .foregroundStyle(Theme.faint)
        }
        if !feedback.note.isEmpty {
          Text(feedback.note).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(compact ? 2 : nil)
        }
        if !feedback.tags.isEmpty {
          Text(feedback.tags.joined(separator: " · ")).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
      }
      Spacer(minLength: 0)
    }
  }
}

/// "See all N": every note the user left for this title (and goal).
struct FeedbackHistorySheet: View {
  let target: HistoryTarget
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    let history = FeedbackRecall.history(title: target.title, goalId: target.goalId, in: store.feedback)
    let key = TitleKey.make(target.title)
    SheetChrome(title: target.title, eyebrow: "History · \(history.count)", width: 480, close: { ws.history = nil }) {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          let counts = Dictionary(grouping: history, by: \.rating).mapValues(\.count)
          HStack(spacing: 6) {
            ForEach(FeedbackRating.allCases, id: \.self) { r in
              if let n = counts[r] { StatusPill(text: "\(n) \(r.title.lowercased())", tone: r.tone) }
            }
          }
          .padding(.bottom, 10)
          ForEach(history) { f in
            FeedbackRow(feedback: f, showTitle: f.titleKey != key)
              .padding(.vertical, 10)
              .overlay(alignment: .bottom) { Hairline() }
              .contextMenu {
                Button("Edit") {
                  ws.history = nil
                  ws.feedback = FeedbackTarget(title: f.title, taskId: f.taskId, goalId: f.goalId, existing: f.id)
                }
                Button("Delete", role: .destructive) { store.trash(f.id, in: \.feedbackList, what: "Feedback") }
              }
          }
        }
      }
      .frame(height: 340)
    } footer: {
      Spacer()
    }
  }
}

/// The hover-only "Add feedback" icon on a done calendar tile.
struct DoneTileFeedback: View {
  let item: CalendarItem
  let hovering: Bool
  let height: CGFloat
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    if hovering, item.done, height >= 34, let b = item.block, Workspace.feedbackAllowed(store) {
      Button {
        ws.feedback = FeedbackTarget(title: b.title, taskId: b.taskId, blockId: b.id, goalId: b.goalId)
      } label: {
        Image(systemName: "text.bubble").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink2)
          .frame(width: 20, height: 20)
          .background(Theme.surface, in: Circle())
      }
      .buttonStyle(.plain).padding(4)
      .help("Add feedback").accessibilityLabel("Add feedback")
      .transition(.opacity)
    }
  }
}

/// Session result footer: how it felt, a note, and more detail on the same card. Everything saves as it is entered.
struct SessionNoteFooter: View {
  let session: FocusSession
  var details = false
  /// Shows the tags on this card.
  var showDetails: (() -> Void)? = nil
  @EnvironmentObject var store: DataStore
  @State private var note = ""
  @State private var saved = false
  var body: some View {
    let allowed = Workspace.feedbackAllowed(store, session: true)
    let record = SessionQualityRating.record(sessionId: session.id, in: store.feedback)
    VStack(alignment: .leading, spacing: 12) {
      if allowed, let task = store.task(session.taskId) {
        EnergyRow(energy: Binding(get: { task.energy }, set: { EnergyRow.save($0, taskId: task.id, store: store) }))
      }
      HStack(spacing: 8) {
        TextField("Add a note for next time", text: $note).textFieldStyle(.plain).font(Theme.Font.ui)
          .padding(.horizontal, 10).frame(height: 30)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
          .onSubmit(save)
          .onChange(of: note) { saved = false }
        if saved { Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.ok).accessibilityLabel("Saved") }
        if allowed, !details, let showDetails {
          Button("Add details") { save(); showDetails() }
            .buttonStyle(.ds(.ghost, size: .small)).disabled(record == nil)
        }
      }
      if allowed, details, let record {
        ForEach(FeedbackTags.groups.filter { $0.0 != .timeOfDay }, id: \.0) { _, title, options in
          VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
            FlowLayout(spacing: 6) {
              ForEach(options, id: \.self) { tag in
                let on = record.tags.contains(tag)
                Button {
                  store.mutate { SessionQualityRating.toggle(tag, sessionId: session.id, in: &$0.feedbackList, now: AppClock.now) }
                } label: { Chip(text: tag, symbol: on ? "checkmark" : nil, style: on ? .selected : .outlined) }
                .buttonStyle(RowButtonStyle(radius: 12))
                .accessibilityAddTraits(on ? .isSelected : [])
              }
            }
          }
        }
      }
    }
    .onAppear { note = store.sessions.first { $0.id == session.id }?.note ?? session.note ?? "" }
    .keepsTyping(session.id, value: note, save: save)
    .onDisappear(perform: save)
  }
  private func save() {
    let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let current = store.data.sessions.first(where: { $0.id == session.id }), (current.note ?? "") != text else { return }
    store.mutate { d in
      if let i = d.sessions.firstIndex(where: { $0.id == session.id }) {
        d.sessions[i].note = text.isEmpty ? nil : text
        d.sessions[i].updatedAt = AppClock.now
      }
      SessionQualityRating.noteChanged(from: current.note, to: text, sessionId: session.id, in: &d.feedbackList, now: AppClock.now)
    }
    saved = true
  }
}
