import DoBearAI
import DoBearCore
import SwiftUI

// MARK: - Nudge card

/// A rule nudge: the goal's dot, the title, the evidence and one button for what the title promises. Everything else
/// is in the ··· menu. Title and evidence are deterministic, so AI off reads the same.
struct CoachNudgeCard: View {
  let nudge: Nudge
  var coach: Bool
  /// Position in the Noticed list, for the staggered entrance.
  var index = 0
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var proactive = CoachProactive.shared
  @State private var hovering = false

  /// "Book 12:55 PM" (or "Book Fri 9:00 AM" on another day) for the slot the detail quotes; else the action's title.
  static func label(_ action: NudgeAction, _ nudge: Nudge) -> String {
    guard action == .bookSlot, let slot = nudge.slot else { return action.title }
    let sameDay = AppCalendar.current.isDate(slot.start, inSameDayAs: AppClock.now)  // lint:ok label only
    return "Book " + (sameDay ? TimeFormat.time(slot.start) : TimeFormat.dayTime(slot.start))
  }

  var body: some View {
    let goal = store.goal(nudge.goalID ?? nudge.taskID.flatMap { store.task($0)?.goalId })
    HStack(alignment: .top, spacing: 10) {
      if let goal { GoalDot(goal: goal).padding(.top, 5).accessibilityHidden(true) }
      VStack(alignment: .leading, spacing: 4) {
        Text(nudge.title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
          .onTapGesture {
            if let id = nudge.taskID { Workspace.shared.openTask(id, env: env) }
            else if let id = nudge.blockID { NoteLinks.open(.block(id), env: env) }
            else if let id = nudge.habitID { env.openHabit(id) }
            else if let goal { Workspace.shared.detail = .goal(goal.id) }
            else { env.go(.week); env.selectedDate = AppClock.now }
          }
        let ai = store.settings.ai
        let wording = ai.enabled && ReminderCopy.permits(nudge.kind, mode: ai.reminderWording ?? Defaults.reminderWording)
          ? proactive.phrasing[nudge.id].flatMap { ReminderCopy.verified($0, for: nudge) } : nil
        Text(wording ?? nudge.detail).font(Theme.Font.ui).foregroundStyle(Theme.muted)
          .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(nudge.detail)
        HStack(spacing: 4) {
          // "Done" and "I’m on it" sit beside the other likely answer; everything else has one button.
          let shown = [.missedBlock, .lateStart].contains(nudge.kind) ? 2 : 1
          ForEach(nudge.actions.prefix(shown), id: \.self) { action in
            Button(Self.label(action, nudge)) { proactive.perform(action, nudge, env: env) }
              .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          }
          if nudge.actions.count > shown || store.settings.ai.enabled {
            Menu {
              ForEach(nudge.actions.dropFirst(shown), id: \.self) { action in
                Button(Self.label(action, nudge)) { proactive.perform(action, nudge, env: env) }
              }
              if store.settings.ai.enabled { Button("Chat about this") { proactive.chat(about: nudge, env: env) } }
              Button("Dismiss") { proactive.dismiss(nudge) }
            } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24).contentShape(Rectangle()) }
              .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
              .foregroundStyle(Theme.muted).accessibilityLabel("More for \(nudge.title)")
          }
        }.padding(.top, 2)
      }
      Spacer(minLength: 0)
      IconButton("xmark", label: "Dismiss", size: 20) { proactive.dismiss(nudge) }.opacity(hovering ? 1 : 0)
    }
    .padding(.horizontal, 18).padding(.vertical, 8)
    .background(Theme.surface)
    .onHover { hovering = $0 }
  }
}

// MARK: - What’s changed

struct CoachCatchUpCard: View {
  var close: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var proactive = CoachProactive.shared
  @EnvironmentObject var store: DataStore

  var body: some View {
    let s = proactive.catchUp(env)
    let fixes = proactive.nudges(env)
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text("Since \(env.calendar.isDate(s.since, inSameDayAs: AppClock.now) ? TimeFormat.time(s.since) : TimeFormat.dayAtTime(s.since))").font(Theme.Font.captionStrong)
          .foregroundStyle(Theme.accentText)
        Spacer()
        IconButton("xmark", label: "Close", size: 20) { proactive.lastLooked = AppClock.now; close() }
      }
      if s.isQuiet { Text("No changes since \(TimeFormat.time(s.since)).").font(Theme.Font.ui) }
      ForEach(s.lines, id: \.self) { Text($0).font(Theme.Font.ui).foregroundStyle(Theme.ink2) }
      HStack(spacing: 6) {
        if !s.missedBlocks.isEmpty || fixes.contains(where: { $0.actions.contains(.replan) }) {
          Button("Replan today") {
            close()
            proactive.perform(.replan, nil, env: env)
          }.buttonStyle(.ds(.secondary, size: .small))
        }
        if store.settings.ai.enabled {
          Button("Suggest changes with Coach") {
            close()
            proactive.suggestChanges(env: env)
          }.buttonStyle(.ds(.accent, size: .small)).disabled(env.coachChat.runner.busy)
        }
      }
    }
    .padding(12)
    .background(Theme.accentSurface.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
  }
}

// MARK: - ChangeSet card with "why" per change

struct CoachChangeSetCard: View {
  let plan: ChangeSet
  var discard: () -> Void
  /// nil: propose it in the shared bar.
  var review: (() -> Void)?
  @EnvironmentObject var env: AppEnvironment
  @State private var why = true
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        CoachMark(mood: .for(context: .proposalReady))
        Text(plan.title).font(Theme.Font.uiStrong)
        let n = plan.ops.count + (plan.edits ?? []).count
        Text("\(n) \(n == 1 ? "change" : "changes") to review").font(Theme.Font.caption).foregroundStyle(Theme.muted)
        Spacer()
        Button(why ? "Hide why" : "Why?") { why.toggle() }.buttonStyle(.ds(.ghost, size: .small))
        Button("Discard") { discard() }.buttonStyle(.ds(.ghost, size: .small))
        Button("Review") {
          if let review { review() } else { env.proposeCoachPlan(plan); discard() }
        }.buttonStyle(.ds(.accent, size: .small))
      }
      // Removals and shorter estimates first: they need the most judgement.
      ForEach(CoachProposalText.ordered(plan), id: \.id) { item in
        if let parts = CoachProposalText.parts(from: item, in: plan) {
          CoachWorkHeading(parts: parts, showsTitle: parts.first?.groupTitle != plan.title)
        }
        switch item {
        case .block(let op):
          if let block = op.after ?? op.before {
            VStack(alignment: .leading, spacing: 2) {
              HStack(spacing: 6) {
                Text(op.label).font(Theme.Font.micro).foregroundStyle(Theme.accentText)
                  .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.accentSurface, in: Capsule())
                Text(block.title).font(Theme.Font.bodyMedium)
                Spacer()
              }
              Text(CoachEditText.blockChange(op)).font(Theme.Font.caption).foregroundStyle(Theme.ink2).lineLimit(2)
              if why, let reason = CoachProposalText.reason(op) { Text(reason).font(Theme.Font.caption).foregroundStyle(Theme.muted) }
            }
          }
        case .edit(let e):
          VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
              Text(e.kind.label).font(Theme.Font.micro).foregroundStyle(Theme.accentText)
                .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.accentSurface, in: Capsule())
              Text(e.subject).font(Theme.Font.bodyMedium).lineLimit(1)
              Spacer()
            }
            Text(CoachProposalText.change(e)).font(Theme.Font.caption).foregroundStyle(Theme.ink2).lineLimit(2)
            if why, let reason = CoachProposalText.reason(e) { Text(reason).font(Theme.Font.caption).foregroundStyle(Theme.muted) }
          }
        }
      }
    }
    .padding(12)
    .background(Theme.suggestedFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.suggestedLine, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
  }
}

// MARK: - ⌘K / ⌘J command bar

struct CoachCommandBar: View {
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var proactive = CoachProactive.shared
  @State private var text = ""
  @FocusState private var focused: Bool

  private var matches: [CoachCapability] {
    let q = text.trimmingCharacters(in: .whitespaces)
    return q.isEmpty ? CoachCapability.allCases : CoachCapability.allCases.filter { $0.title.localizedCaseInsensitiveContains(q) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        CoachMark(size: 18, mood: .for(context: .chatIdle))
        TextField("Ask about your week…", text: $text).textFieldStyle(.plain).font(Theme.Font.bodyLarge)
          .focused($focused).onSubmit(submit)
        Text("esc").font(Theme.Font.micro).foregroundStyle(Theme.faint)
      }.padding(14)
      Divider().overlay(Theme.line)
      VStack(alignment: .leading, spacing: 2) {
        ForEach(matches) { c in
          Button { run(c) } label: {
            HStack(spacing: 10) {
              Image(systemName: c.symbol ?? "circle").opacity(c.symbol == nil ? 0 : 1).frame(width: 18).foregroundStyle(Theme.accent)
              Text(c.title).font(Theme.Font.ui).foregroundStyle(Theme.ink)
              Spacer()
            }.padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
          }.buttonStyle(RowButtonStyle())
        }
        if !text.isEmpty {
          Button(action: submit) {
            HStack(spacing: 10) {
              Image(systemName: "arrow.up.circle.fill").frame(width: 18).foregroundStyle(Theme.accent)
              Text("Ask “\(text)”").font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
              Spacer()
              Text("↩").foregroundStyle(Theme.faint)
            }.padding(.horizontal, 10).frame(height: 30).contentShape(Rectangle())
          }.buttonStyle(RowButtonStyle())
        }
      }.padding(6)
    }
    .frame(width: 520)
    .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous).strokeBorder(Theme.line2))
    .shadow(color: .black.opacity(0.25), radius: 30, y: 12)
    .onAppear { focused = true }
    .onExitCommand { proactive.commandBarOpen = false }
  }

  private func submit() {
    let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if q.isEmpty, let first = matches.first { return run(first) }
    guard !q.isEmpty else { return }
    if matches.count == 1, matches[0].title.caseInsensitiveCompare(q) == .orderedSame { return run(matches[0]) }
    proactive.pendingQuestion = q
    close()
  }
  private func run(_ c: CoachCapability) {
    proactive.pendingCapability = c
    close()
  }
  private func close() {
    text = ""
    proactive.commandBarOpen = false
    env.screen = .coach
  }
}

/// Attach once at the window root: ⌘J opens the command bar when the coach is on (⌘K is global search).
struct CoachCommandBarHost: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var proactive = CoachProactive.shared
  func body(content: Content) -> some View {
    content
      // ⌘J (Navigate › Ask the coach) opens the coach bar.
      .overlay(alignment: .top) {
        if proactive.commandBarOpen && store.settings.ai.enabled {
          ZStack(alignment: .top) {
            Theme.scrim.opacity(0.4).ignoresSafeArea().onTapGesture { proactive.commandBarOpen = false }
            CoachCommandBar().padding(.top, 90)
          }
        }
      }
      .onAppear { proactive.attach(env) }
  }
}

extension View {
  func coachCommandBar() -> some View { modifier(CoachCommandBarHost()) }
}


/// Noticed cards rise in one after another (the shared staggered reveal: no overshoot, Reduce Motion fades only).
struct NoticedEntrance: ViewModifier {
  var index: Int
  func body(content: Content) -> some View { content.dsReveal(index) }
}
