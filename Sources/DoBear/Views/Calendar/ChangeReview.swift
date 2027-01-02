import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// The floating plan pill (`.pill` in 01-week) and its review sheet. Indigo only when the coach made the plan.
struct ChangeReview: View {
  let proposal: ChangeSet
  /// Docked: a full-width reserved strip at the bottom of the pane (flat, hairline on top). Otherwise an inline pill.
  var docked = false
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State var reviewing = false
  @State var selection: Set<UUID> = []
  // One checkbox owns the entire alternative, including both halves of a split.
  @State private var adjusted: [UUID: ChangeOp] = [:]
  @State private var alternatives: [UUID: [ChangeOp]] = [:]

  private var draft: ChangeSet {
    var result = proposal
    result.ops = proposal.ops.flatMap { alternatives[$0.id] ?? [adjusted[$0.id] ?? $0] }
    return result
  }

  // Restoring an original suggestion must never collide with a different preview.
  private var reservedPlan: ChangeSet {
    var result = proposal
    result.ops += Array(adjusted.values)
    result.ops += alternatives.values.flatMap { $0 }
    return result
  }

  private var chosenIDs: Set<UUID> {
    Set(proposal.ops.filter { selection.contains($0.id) }.flatMap { op in
      (alternatives[op.id] ?? [op]).map(\.id)
    })
  }

  var coach: Bool { proposal.source == .ai }
  var title: String {
    if proposal.includes != nil, !proposal.title.isEmpty { return proposal.title }
    return switch proposal.source {
    case .ai: proposal.title.isEmpty ? "Plan for this week" : proposal.title
    case .rule: proposal.restDay != nil ? "Rest day" : adds ? "Suggested plan" : "Suggested replan"
    case .user: proposal.title
    }
  }
  private var adds: Bool { proposal.ops.contains { $0.kind == .add } }
  var summary: String { proposal.summary.trimmingCharacters(in: .whitespacesAndNewlines) }
  /// Removals that unschedule a task (it shows in Unsorted again); the task itself is kept.
  static func isBackToInbox(_ op: ChangeOp) -> Bool { op.kind == .remove && ["Back to Unsorted", "Back to inbox"].contains(op.reason) }
  var inboxCount: Int { proposal.ops.filter(Self.isBackToInbox).count }
  var body: some View {
    VStack(spacing: 4) {
      capacityWarning(proposal, only: nil)
      if let title = repeatedMove {
        Text("“\(title)” keeps moving. Review has other times.")
          .font(Theme.Font.uiStrong).foregroundStyle(Theme.warnText).lineLimit(1)
      }
      // Reflows before truncating: drop the title (the mark stays), then the count words.
      ViewThatFits(in: .horizontal) {
        bar(showTitle: true, words: true)
        bar(showTitle: false, words: true)
        bar(showTitle: false, words: false)
        bar(showTitle: false, words: false, showSummary: false)
      }
    }
    .modifier(ProposalBarChrome(docked: docked))
    .sheet(isPresented: $reviewing) { reviewSheet }
  }

  private var repeatedMove: String? {
    guard proposal.source == .rule else { return nil }
    let input = env.plannerInput
    return proposal.ops.first { RepeatedMove.applies(to: $0, in: proposal, input: input) }?.after?.title
  }

  @ViewBuilder private func capacityWarning(_ proposal: ChangeSet, only ids: Set<UUID>?) -> some View {
    if !coach, let warning = WeeklyCapacity.warning(for: proposal, only: ids, input: env.plannerInput, data: store.data) {
      let week = TimeFormat.date(warning.weekStart)
      let buffer = TimeFormat.duration(minutes: warning.bufferMinutes)
      Label("Week of \(week): \(buffer) free", systemImage: "exclamationmark.triangle")
        .font(Theme.Font.uiStrong).foregroundStyle(Theme.warnText)
    }
  }

  private func bar(showTitle: Bool, words: Bool, showSummary: Bool = true) -> some View {
    let counts = proposal.counts
    return HStack(spacing: 12) {
      Group {
        if coach { CoachMark(size: 16, mood: .for(context: .changeReview)) } else if proposal.source == .rule && proposal.restDay == nil {
          Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.muted)
        }
      }
      if showTitle { Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(1).fixedSize() }
      if showSummary, !summary.isEmpty {
        // One line; the full rationale shows on hover.
        Text(summary).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
          .frame(maxWidth: 360, alignment: .leading).help(summary)
      }
      HStack(spacing: 10) {
        if counts.added > 0 { count(counts.added, "added", words: words) }
        if counts.moved > 0 { count(counts.moved, "moved", words: words) }
        if counts.removed - inboxCount > 0 { count(counts.removed - inboxCount, "removed", words: words) }
        if inboxCount > 0 { count(inboxCount, "to Unsorted", words: words) }
      }
      HStack(spacing: 6) {
        Button("Review") {
          adjusted = [:]
          alternatives = [:]
          selection = []  // nothing ticked: the owner picks; the bar's Keep keeps everything
          reviewing = true
        }
        .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
        Button("Discard") {
          reviewing = false
          store.propose(nil)
        }
        .buttonStyle(.ds(.secondary, size: .small))
        .fixedSize()
        .keyboardShortcut(.cancelAction)
        Button("Keep") { env.accept(proposal, kept: true) }.buttonStyle(.ds(coach ? .accent : .primary, size: .small)).fixedSize()
          .keyboardShortcut(env.screen == .coach ? nil : KeyboardShortcut(.return, modifiers: .command))
      }
    }
  }

  private func count(_ n: Int, _ label: String, words: Bool = true) -> some View {
    HStack(spacing: 3) {
      Text(words ? "\(n)" : (label == "added" ? "+\(n)" : label == "removed" || label == "to Unsorted" ? "−\(n)" : "↕\(n)"))
        .font(Theme.Font.number(12, .semibold)).foregroundStyle(Theme.ink)
      if words { Text(label).font(Theme.Font.body).foregroundStyle(Theme.muted) }
    }
    .fixedSize()
    .help("\(n) \(label)")
  }

  private func slotLabel(_ block: Block) -> String {
    TimeFormat.day(block.start) + " "
      + CalendarTileTime.range(block.start, block.end)
  }

  @ViewBuilder private func moveGuidance(_ op: ChangeOp) -> some View {
    if adjusted[op.id] != nil {
      Button("Use original time") { adjusted[op.id] = nil }.buttonStyle(.ds(.ghost, size: .small))
    } else if let replacement = alternatives[op.id] {
      Button(replacement.count == 2 ? "Undo split preview" : "Use original time") {
        alternatives[op.id] = nil
      }.buttonStyle(.ds(.ghost, size: .small))
    } else if op.kind == .move, let options = RepeatedMove.options(for: op, in: reservedPlan, input: env.plannerInput) {
      HStack(spacing: 8) {
        Text("Moved \(options.count) times").font(Theme.Font.uiStrong).foregroundStyle(Theme.warnText)
        if !options.betterTime.isEmpty {
          alternativeButton("Find a better time", op, options.betterTime)
        }
        if !options.split.isEmpty {
          alternativeButton("Split in two", op, options.split)
        }
        if options.betterTime.isEmpty && options.split.isEmpty {
          Text("No other time fits").font(Theme.Font.body).foregroundStyle(Theme.muted)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func alternativeButton(_ title: String, _ op: ChangeOp, _ changes: [ChangeOp]) -> some View {
    Button(title) {
      alternatives[op.id] = changes
      selection.insert(op.id)
    }
    .buttonStyle(.ds(.secondary, size: .small))
    .help(changes.compactMap(\.after).map(slotLabel).joined(separator: "\n"))
  }

  /// Q5 Not placed (with the Q9 split question) and Q14 either/or swaps for this plan.
  @ViewBuilder private var decisionRows: some View {
    let unplaced = NotPlaced.items(parked: (proposal.notPlaced ?? []) + (proposal.splitQuestions ?? []).filter { id in
      !proposal.ops.contains { $0.after?.taskId == id } }, tasks: store.tasks, blocks: store.blocks,
      goals: store.goals, milestones: store.milestones, now: AppClock.now, leavePastEventsAlone: store.settings.planner.leavePastEventsAlone)
    let swaps = (proposal.alternatives ?? []).filter { alt in proposal.ops.contains { $0.after?.taskId == alt.chosen } }
    let placedQuestions = (proposal.splitQuestions ?? []).filter { id in proposal.ops.contains { $0.after?.taskId == id } }
    if !unplaced.isEmpty || !swaps.isEmpty || !placedQuestions.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        ForEach(swaps, id: \.chosen) { ChoiceSwapRow(proposal: proposal, alternative: $0) }
        ForEach(placedQuestions, id: \.self) { id in
          if let t = store.task(id), t.splitChoice == nil {
            VStack(alignment: .leading, spacing: 4) {
              Text(t.title + " will be late unless you split it").font(Theme.Font.body).foregroundStyle(Theme.muted)
              SplitQuestionRow(taskId: id)
            }
          }
        }
        if !unplaced.isEmpty { NotPlacedList(items: unplaced, splitQuestions: Set(proposal.splitQuestions ?? [])) }
      }
      .padding(.top, 10)
    }
  }

  private var reviewSheet: some View {
    SheetChrome(title: title, eyebrow: proposal.restDay != nil ? "Rest" : coach ? "Coach" : adds ? "Plan" : "Replan", width: 500, close: { reviewing = false }) {
      capacityWarning(draft, only: selection.isEmpty ? nil : chosenIDs)
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Array(proposal.ops.enumerated()), id: \.element.id) { index, op in
            let preview = alternatives[op.id] ?? [adjusted[op.id] ?? op]
            let block = preview.first?.after ?? op.before
            let inbox = Self.isBackToInbox(op)
            VStack(alignment: .leading, spacing: 0) {
              Toggle(
                isOn: Binding(
                  get: { selection.contains(op.id) },
                  set: { enabled in
                    let ids = proposal.ops.filter { $0.id == op.id || (op.linkedSplit != nil && $0.linkedSplit == op.linkedSplit) }.map(\.id)
                    if enabled { selection.formUnion(ids) } else { selection.subtract(ids) }
                  })
              ) {
                HStack(alignment: .top, spacing: 10) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(block?.title ?? "Block").font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
                    if inbox, let b = op.before {
                      Text("Was " + TimeFormat.day(b.start) + " "
                        + CalendarTileTime.range(b.start, b.end))
                        .font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(2)
                    } else {
                      Text(preview.count == 2 ? "Split into two blocks" : preview[0].reason.replacingOccurrences(of: "inbox", with: "Unsorted")).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                  }
                  Spacer()
                  VStack(alignment: .trailing, spacing: 2) {
                    StatusPill(text: inbox ? "Back to Unsorted" : op.label,
                               tone: op.kind == .remove && !inbox ? .bad : coach ? .coach : .neutral)
                    ForEach(preview.compactMap(\.after)) { b in
                      Text(slotLabel(b))
                        .font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.muted)
                    }
                  }
                }
              }
              .toggleStyle(CheckToggleStyle())
              .padding(.top, 10)
              .padding(.bottom, 6)
              HStack {
                if alternatives[op.id] == nil, ManualPlanEditor.editable(op), let block {
                  ProposalTimeControl(block: block, plan: draft, excluded: Set(alternatives.values.flatMap { $0 }.map(\.id))) { edits in
                    for edit in edits { adjusted[edit.id] = edit; selection.insert(edit.id) }
                  }
                }
                moveGuidance(op)
              }.padding(.bottom, 6)
            }
            .overlay(alignment: .bottom) { if index < proposal.ops.count - 1 { Hairline() } }
            .dsReveal(index)
          }
        }
      }
      .frame(height: proposal.ops.isEmpty ? 0 : 280)
      decisionRows
    } footer: {
      let all = Set(proposal.ops.map(\.id))
      if !all.isEmpty {
        Button(selection == all ? "Deselect all" : "Select all") {
          // While typing, ⌘A selects the text, not the proposals.
          if TypingKeys.isShortcut, TypingKeys.forward(#selector(NSText.selectAll(_:))) { return }
          selection = selection == all ? [] : all
        }
        .buttonStyle(.ds(.ghost))
        .keyboardShortcut("a", modifiers: .command)
      }
      Button("Cancel") { reviewing = false }.buttonStyle(.ds(.secondary))
      Button("Keep \(selection.count)") {
        let input = env.plannerInput
        for op in proposal.ops where selection.contains(op.id) && alternatives[op.id] != nil {
          guard RepeatedMove.applies(to: op, in: proposal, input: input) else {
            alternatives[op.id] = nil
            selection.remove(op.id)
            env.notice = "This task changed. Review the move again."
            return
          }
        }
        reviewing = false
        env.accept(draft, only: chosenIDs, partial: selection.isDisjoint(with: alternatives.keys) && selection.isDisjoint(with: adjusted.keys), kept: true)
      }
      .buttonStyle(.ds(coach ? .accent : .primary))
      .disabled(selection.isEmpty && proposal.restDay == nil)
      .keyboardShortcut(.defaultAction)
    }
  }
}

extension ChangeOp {
  var label: String { pinsOnly.map { $0 ? "Pin" : "Unpin" } ?? kind.label }
}

extension ChangeOpKind {
  var label: String {
    switch self {
    case .add: "Add"
    case .move: "Move"
    case .remove: "Remove"
    case .edit: "Edit"
    }
  }
}

/// Proposal bar chrome: a docked full-width strip, or a floating pill.
struct ProposalBarChrome: ViewModifier {
  let docked: Bool
  func body(content: Content) -> some View {
    if docked {
      content
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .frame(minHeight: 52)
        .background(Theme.surface)
        .overlay(alignment: .top) { Hairline() }
    } else {
      content.padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .floating(radius: 12)
    }
  }
}

/// Only edits the review draft. Keep still owns the single calendar transaction.
struct ProposalTimeControl: View {
  let block: Block
  let plan: ChangeSet
  var excluded: Set<UUID> = []
  let apply: ([ChangeOp]) -> Void
  @EnvironmentObject private var env: AppEnvironment
  @State private var presented = false
  @State private var start = Date()
  @State private var end = Date()
  @State private var issue: String?

  private var day: DateInterval { env.calendar.dateInterval(of: .day, for: block.start)! }
  private var editablePlan: ChangeSet {
    var result = plan
    // A split preview must remain an indivisible pair. Keep it in conflict detection.
    for i in result.ops.indices where excluded.contains(result.ops[i].id) {
      result.ops[i].after?.isPinned = true
    }
    return result
  }

  var body: some View {
    // Read here so the popover is rebuilt with the times set below. Without this it can open at the current time.
    let _ = (start, end)
    Button {
      start = block.start
      end = block.end
      issue = nil
      presented = true
    } label: { Text("Edit time") }
    .buttonStyle(.ds(.ghost, size: .small))
    .popover(isPresented: $presented) {
      let rows = ManualPlanEditor.sorted(editablePlan, in: env.input(day))
      VStack(alignment: .leading, spacing: 12) {
        Text(block.title).font(.headline).lineLimit(2)
        DatePicker("Start", selection: Binding(get: { start }, set: {
          end = $0.addingTimeInterval(end.timeIntervalSince(start))
          start = $0
        }), displayedComponents: [.date, .hourAndMinute])
        DatePicker("End", selection: $end, displayedComponents: [.date, .hourAndMinute])
        if rows.count > 1 {
          HStack {
            Button("Move earlier") { change(-1) }.disabled(rows.first?.id == block.id)
            Button("Move later") { change(1) }.disabled(rows.last?.id == block.id)
          }.help("Swap with the next task")
        }
        if let issue { Text(issue).foregroundStyle(Theme.warnText).fixedSize(horizontal: false, vertical: true) }
        HStack {
          Spacer()
          Button("Cancel") { presented = false }
          Button("Apply") { change(nil) }.buttonStyle(.ds(.primary, size: .small))
        }
      }.frame(width: 292).padding(16)
    }
  }

  private func change(_ direction: Int?) {
    let target = env.calendar.dateInterval(of: .day, for: start)!
    let range = direction == nil ? DateInterval(start: min(day.start, target.start), end: max(day.end, target.end, end)) : day
    var input = env.liveInput(range)
    input.preferences.freezeHorizonMinutes = 0
    do {
      let result: ChangeSet
      if let direction {
        result = try ManualPlanEditor.move(editablePlan, id: block.id, by: direction, input: input)
      } else {
        result = try ManualPlanEditor.retime(editablePlan, id: block.id, start: start, end: end, input: input)
      }
      apply(result.ops.filter { !excluded.contains($0.id) && !plan.ops.contains($0) })
      presented = false
    } catch ManualPlanEditor.Problem.invalidDuration {
      issue = "Make it at least 5 min."
    } catch ManualPlanEditor.Problem.missing {
      issue = "Your calendar changed. Make a new plan."
    } catch {
      issue = "That time isn’t free."
    }
  }
}
