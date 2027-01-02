import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// The proposal bar for every pending ChangeSet. Plain block plans use `ChangeReview`; a plan that carries
/// coach edits gets the same bar and sheet with one row per block op and per edit (before → after, reason).
/// Each row can be unticked; Keep applies the ticked ones as a single undo step.
struct ProposalReview: View {
  let proposal: ChangeSet
  var docked = false
  /// Opens the review sheet at once (Review was already pressed on the card).
  var reviewing = false
  var body: some View {
    if (proposal.edits ?? []).isEmpty {
      ChangeReview(proposal: proposal, docked: docked, reviewing: reviewing)
    } else {
      EditProposalReview(proposal: proposal, docked: docked, reviewing: reviewing)
    }
  }
}

struct EditProposalReview: View {
  let proposal: ChangeSet
  let docked: Bool
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State var reviewing = false
  @State private var selection: Set<UUID> = []
  @State private var adjusted: [UUID: ChangeOp] = [:]
  private var draft: ChangeSet {
    var copy = proposal
    copy.ops = proposal.ops.map { adjusted[$0.id] ?? $0 }
    return copy
  }
  private var edits: [EditOp] { proposal.edits ?? [] }
  private var all: Set<UUID> { Set(proposal.ops.map(\.id) + edits.map(\.id)) }
  var showSheet = false
  private var defaults: Set<UUID> {
    CoachProposalText.defaultSelection(proposal)
  }

  @ViewBuilder var body: some View {
    if showSheet { sheet.onAppear { selection = defaults } }
    else { bar }
  }

  private var bar: some View {
    HStack(spacing: 12) {
      CoachMark(size: 16, mood: .for(context: .planReview))
      Text(proposal.title.isEmpty ? "Suggested changes" : proposal.title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
        .lineLimit(1)
      Text("\(all.count) \(all.count == 1 ? "change" : "changes") to review").font(Theme.Font.body).foregroundStyle(Theme.muted).fixedSize()
      Spacer(minLength: 0)
      // Nothing ticked, as in Replan: the owner picks, and the bar's Keep keeps everything.
      Button("Review") { adjusted = [:]; selection = []; reviewing = true }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      Button("Discard") { reviewing = false; store.propose(nil) }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
        .keyboardShortcut(.cancelAction)
      Button("Keep") { env.accept(proposal, only: defaults, kept: true) }.disabled(defaults.isEmpty).buttonStyle(.ds(.accent, size: .small)).fixedSize()
        .keyboardShortcut(env.screen == .coach ? nil : KeyboardShortcut(.return, modifiers: .command))
    }
    .modifier(ProposalBarChrome(docked: docked))
    .sheet(isPresented: $reviewing) { sheet }
  }

  private func toggle(_ id: UUID) -> Binding<Bool> {
    let group = proposal.ops.first { $0.id == id }?.linkedSplit
    let ids = Set(proposal.ops.filter { group != nil && $0.linkedSplit == group }.map(\.id)).union([id])
    return Binding(get: { selection.contains(id) }, set: { on in
      if on { selection.formUnion(ids) } else { selection.subtract(ids) }
      // A milestone in a new area needs that area. A new task can do without either.
      guard let edit = edits.first(where: { $0.id == id }) else { return }
      var linked = edits.filter { on ? edit.builds(on: $0) : $0.kind != .create && $0.builds(on: edit) }
      linked += linked.flatMap { a in edits.filter { on ? a.builds(on: $0) : $0.kind != .create && $0.builds(on: a) } }
      if on { selection.formUnion(linked.map(\.id)) } else { selection.subtract(linked.map(\.id)) }
    })
  }

  private var sheet: some View {
    SheetChrome(title: proposal.title.isEmpty ? "Suggested changes" : proposal.title, eyebrow: "Coach", width: 520,
                close: { reviewing = false }) {
      ScrollView {
        VStack(spacing: 0) {
          // Removals and shorter estimates first: they need the most judgement.
          ForEach(Array(CoachProposalText.ordered(draft).enumerated()), id: \.element.id) { index, item in
            if let parts = CoachProposalText.parts(from: item, in: draft) {
              CoachWorkHeading(parts: parts, showsTitle: parts.first?.groupTitle != proposal.title)
                .padding(.top, index == 0 ? 2 : 14).padding(.bottom, 4)
            }
            switch item {
            case .block(let op):
              let block = op.after ?? op.before
              row(id: op.id, title: block?.title ?? "Block", pill: op.label, bad: op.kind == .remove,
                  change: CoachEditText.blockChange(op), reason: CoachProposalText.reason(op), index: index)
              if let block = op.after, ManualPlanEditor.editable(op) {
                HStack {
                  ProposalTimeControl(block: block, plan: draft) { edits in
                    for edit in edits { adjusted[edit.id] = edit; selection.insert(edit.id) }
                  }
                  if adjusted[op.id] != nil {
                    Button("Use original time") { adjusted[op.id] = nil }.buttonStyle(.ds(.ghost, size: .small))
                  }
                  Spacer()
                }.padding(.vertical, 4)
              }
            case .edit(let e):
              row(id: e.id, title: e.subject, pill: e.kind.label, bad: e.kind == .drop,
                  change: e.kind == .estimate ? TimeFormat.duration(minutes: store.task(e.taskId)?.estimateMinutes ?? 0) + " → " + TimeFormat.duration(minutes: e.minutes ?? 0) : CoachProposalText.change(e), reason: CoachProposalText.reason(e), index: index)
            }
          }
        }
      }
      .frame(height: 320)
    } footer: {
      Button(selection == all ? "Deselect all" : "Select all") {
        // While typing, ⌘A selects the text, not the proposals.
        if TypingKeys.isShortcut, TypingKeys.forward(#selector(NSText.selectAll(_:))) { return }
        selection = selection == all ? [] : all
      }
      .buttonStyle(.ds(.ghost))
      .keyboardShortcut("a", modifiers: .command)
      Button("Cancel") { reviewing = false }.buttonStyle(.ds(.secondary))
      Button("Keep \(selection.count)") {
        reviewing = false
        env.accept(draft, only: selection, partial: selection.isDisjoint(with: adjusted.keys), kept: true)
      }
      .buttonStyle(.ds(.accent))
      .disabled(selection.isEmpty)
      .keyboardShortcut(.defaultAction)
    }
  }

  private func row(id: UUID, title: String, pill: String, bad: Bool, change: String, reason: String?, index: Int) -> some View {
    Toggle(isOn: toggle(id)) {
      HStack(alignment: .top, spacing: 10) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(1)
          Text(change).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(2)
          if let reason { Text(reason).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(2) }
        }
        Spacer()
        StatusPill(text: pill, tone: bad ? .bad : .coach)
      }
    }
    .toggleStyle(CheckToggleStyle())
    .padding(.vertical, 10)
    .overlay(alignment: .bottom) { Hairline() }
    .dsReveal(index)
  }
}

/// Above the parts of one piece of work: its name (unless the card already says it), goal, total and tags.
struct CoachWorkHeading: View {
  let parts: [EditOp]
  let showsTitle: Bool
  @EnvironmentObject private var store: DataStore
  var body: some View {
    VStack(alignment: .leading, spacing: 3) {
      if showsTitle, let title = parts.first?.groupTitle {
        Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
      }
      if let goal = store.goal(parts.first?.goalId) {
        HStack(spacing: 6) {
          GoalDot(color: Theme.goal(goal.colorIndex).solid, size: 7)
          Text(goal.title).font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink2).lineLimit(1)
        }
      }
      Text(CoachProposalText.partsLine(parts)).font(Theme.Font.body).foregroundStyle(Theme.muted)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

enum CoachEditText {
  static func blockChange(_ op: ChangeOp) -> String {
    func when(_ b: Block) -> String {
      TimeFormat.day(b.start) + " " + CalendarTileTime.range(b.start, b.end)
    }
    if let pin = op.pinsOnly, let b = op.after { return when(b) + (pin ? ", stays put" : ", can move") }
    switch op.kind {
    case .add: return op.after.map { "New, " + when($0) + ($0.isPinned ? ", pinned" : "") } ?? ""
    case .remove: return op.before.map { when($0) + " → removed" } ?? ""
    case .move, .edit:
      return [op.before.map(when), op.after.map(when)].compactMap { $0 }.joined(separator: " → ")
    }
  }
}

extension AppEnvironment {
  /// Proposes a coach plan in the shared bar. A proposed rest day also takes the deterministic rest-day moves
  /// (`RestDay.propose`) for blocks the coach didn't already move, so the day really clears.
  func proposeCoachPlan(_ plan: ChangeSet, whole: Bool = false) {
    var plan = plan
    for e in plan.edits ?? [] where e.kind == .restDay {
      guard let day = e.date else { continue }
      let start = calendar.startOfDay(for: day)
      let rest = RestDay.propose(day: start, input: input(DateInterval(start: start, end: calendar.date(byAdding: .day, value: 8, to: start)!)))
      let moved = Set(plan.ops.compactMap { $0.before?.id })
      plan.ops += rest.changeSet.ops.filter { op in op.before.map { !moved.contains($0.id) } ?? false }
    }
    store.propose(plan, whole: whole)
  }
}
