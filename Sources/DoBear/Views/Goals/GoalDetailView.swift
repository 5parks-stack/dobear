import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Goal page (option A), shown full page in the Goals area: header with progress against pace, why, next step,
/// milestones with their tasks inline, an analytics card, then recent sessions, history, notes and journal. `onBack` adds "‹ Goals" (also Esc and ⌘[).
struct GoalDetailView: View {
  @ObservedObject private var composer = GoalComposerState.shared
  let goalId: UUID
  var onBack: (() -> Void)? = nil
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var editing: Goal?

  init(goalId: UUID, onBack: (() -> Void)? = nil) {
    self.goalId = goalId
    self.onBack = onBack
  }

  var body: some View {
    Group {
      if let goal = store.goal(goalId), !goal.isDeleted {
        page(goal)
      } else {
        ContentUnavailableView("Goal not found", systemImage: "target")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.canvas)
    .flatSurfaces(false)
    .background {
      if let onBack {
        Group {
          // Escape goes back only when no task is being typed; while typing it closes the composer.
          if !composer.active { Button("Back", action: onBack).keyboardShortcut(.escape, modifiers: []) }
          Button("Back", action: onBack).keyboardShortcut("[", modifiers: .command)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
      }
    }
    .onExitCommand { if !composer.active { onBack?() } }
    .onDisappear { composer.active = false }
    .sheet(item: $editing) { GoalEditor(goal: $0) }
  }

  private func page(_ goal: Goal) -> some View {
    let t = GoalMetrics.trajectory(goal, env: env)
    let marks = MilestoneRules.ordered(store.milestones, goal: goal.id)
    return ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if let onBack {
          Button(action: onBack) {
            HStack(spacing: 5) {
              Image(systemName: "chevron.left").font(Theme.Font.chevron)
              Text("Goals").font(Theme.Font.bodyLarge)
            }
            .foregroundStyle(Theme.ink2)
            .padding(.horizontal, 6).frame(height: 26)
            .contentShape(Rectangle())
          }
          .buttonStyle(RowButtonStyle(radius: 6))
          .help("Back to Goals  Esc")
          .padding(.leading, -6)
        }
        GoalPageHeader(goal: goal, trajectory: t, edit: { editing = goal }, archived: { onBack?() })
        GoalKindCard(goal: goal, trajectory: t, edit: { editing = goal })
        GoalWhyCard(goal: goal)
        // Only this goal's own work (the suggester can fall back to unrelated overdue tasks), and nothing for goals
        // that take no more planned work (finished, paused, outcomes past their exams).
        if !goal.isCompleted, !OutcomeTimeline.blocksPlanning(goal: goal, milestones: store.milestones, now: AppClock.now, calendar: env.calendar),
           let next = TopThingLogic.suggest(env, onlyGoal: goal.id), let task = store.task(next.taskId), task.goalId == goal.id {
          GoalNextStepBar(goal: goal, task: task)
        }
        GoalMilestonesCard(goal: goal, marks: marks).id(goal.id)
        if goal.goalKind == .standard || goal.goalKind == .project { GoalAnalyticsCard(goal: goal, marks: marks) }
        GoalPageLowerCards(goal: goal)
      }
      .padding(.horizontal, 32).padding(.top, onBack == nil ? 28 : 18).padding(.bottom, 32)
      .frame(maxWidth: 1040).frame(maxWidth: .infinity)
    }
  }
}

// MARK: - Header

/// Icon chip and title, one quiet metadata line, the "…" menu, and the progress bar with the pace marker.
struct GoalPageHeader: View {
  let goal: Goal
  let trajectory: Trajectory
  let edit: () -> Void
  let archived: () -> Void
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment

  /// The goal's purpose when it fits on the metadata line; longer text lives in "Why this goal".
  private var purpose: String? {
    let w = goal.whyText.trimmingCharacters(in: .whitespacesAndNewlines)
    return !w.isEmpty && w.count <= 32 && !w.contains("\n") ? w : nil
  }

  var body: some View {
    let t = trajectory
    let palette = Theme.goal(goal.colorIndex)
    VStack(alignment: .leading, spacing: 16) {
      HStack(alignment: .top, spacing: 16) {
        GoalIconChip(goal: goal, size: 52)
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            Text(goal.title).font(.system(size: 26, weight: .bold)).tracking(-0.5).foregroundStyle(Theme.ink)
              .lineLimit(2).fixedSize(horizontal: false, vertical: true).help(goal.title)
            if goal.isPrivate { Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(Theme.faint) }
          }
          metaLine(t)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        menu
      }
      VStack(alignment: .leading, spacing: 7) {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          if let headline = t.pageHeadline {
            Text(headline).font(Theme.Font.number(13, .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
          } else {
            Text(Percent.text(t.progressFraction))
              .font(Theme.Font.number(13, .semibold)).foregroundStyle(Theme.ink)
            Text(GoalKindRules.weeklyAmount(goal: goal, milestones: store.milestones) == nil ? "done" : "done this week").font(Theme.Font.body).foregroundStyle(Theme.muted)
          }
          Spacer()
          if t.showsPace {
            HStack(spacing: 5) {
              RoundedRectangle(cornerRadius: 1).fill(Theme.ink).frame(width: 2, height: 10)
              Text("Plan " + Percent.text(t.expectedFraction))
            }
            .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
          }
        }
        ProgressTrack(value: t.progressFraction, expected: t.showsPace ? t.expectedFraction : nil, color: palette.solid, height: 8, track: Theme.surface3)
      }
      .padding(.leading, 68)
    }
  }

  private func metaLine(_ t: Trajectory) -> some View {
    let planned = max(t.plannedHours, goal.weeklyHours ?? 0)
    let hours = planned > 0
      ? TimeFormat.progress(doneHours: t.doneHours, plannedHours: planned) + " this week"
      : SupportHours.label(t.doneHours)
    return HStack(spacing: 10) {
      GoalPaceChip(t: t)
      // Projects show the week's hours in their own card, and standard goals in Progress.
      if goal.goalKind != .project && goal.goalKind != .standard {
        Text(hours).font(Theme.Font.body).foregroundStyle(Theme.muted).monospacedDigit().lineLimit(1).fixedSize()
        Circle().fill(Theme.faint).frame(width: 3, height: 3)
      }
      PriorityPill(priority: goal.priority)
      if let purpose { Text(purpose).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1) }
    }
  }

  private var menu: some View {
    Menu {
      if goal.goalKind == .outcome {
        if goal.result != nil { Button("Undo result") { GoalKindFlow.setResult(nil, goal: goal.id, store: store) } }
      } else {
        Button(goal.isCompleted ? "Reopen" : "Mark done") { Actions.setGoal(goal, done: !goal.isCompleted, store: store) }
      }
      if !goal.isCompleted {   // every goal type can be paused (paused goals take no new planned work)
        Button(goal.isPaused ? "Resume" : "Pause") { GoalKindFlow.pause(goal, !goal.isPaused, store: store) }
      }
      Button("Edit", action: edit)
      Divider()
      Button("Archive") {
        var g = goal
        g.archived = true
        g.updatedAt = Date()
        store.upsert(g, in: \.goals)
        archived()
      }
    } label: {
      MoreIcon()
    }
    .iconMenu()
    .accessibilityLabel("More")
    .help("More")
  }
}

// MARK: - Why

/// "Why this goal": the goal's why, edited inline. With AI on, "Draft" proposes 2–3 sentences to review.
struct GoalWhyCard: View {
  let goal: Goal
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @StateObject private var runner = CoachRunner()
  @State private var editing = false
  @State private var text = ""
  @State private var suggestion: String?

  var body: some View {
    let why = goal.whyText.trimmingCharacters(in: .whitespacesAndNewlines)
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 10) {
          Text("Why this goal").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          if !editing {
            Button("Edit") { text = why; editing = true }.buttonStyle(.ds(.secondary, size: .small))
            if store.settings.ai.enabled && !goal.isPrivate {
              Button { draft() } label: {
                HStack(spacing: 6) {
                  CoachMark(size: 15, mood: runner.busy ? .for(context: .thinking) : .warm, animating: runner.busy)
                  Text("Draft with Coach")
                }
              }
              .buttonStyle(.ds(.secondary))
              .disabled(runner.busy)
            }
          }
        }
        if editing {
          TextField("Why it matters", text: $text, axis: .vertical)
            .lineLimit(2...6)
            .padding(.vertical, 8)
            .fieldWell(height: 60)
          HStack(spacing: 8) {
            Spacer()
            Button("Cancel") { editing = false }.buttonStyle(.ds(.secondary)).keyboardShortcut(.cancelAction)
            Button("Save") { save(text); editing = false }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
          }
        } else if why.isEmpty {
          Text("Not written yet").font(Theme.Font.bodyLarge).foregroundStyle(Theme.faint)
        } else {
          Text(why).font(Theme.Font.bodyLarge).lineSpacing(3).foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        if runner.busy {
          HStack(spacing: 6) {
            Text("Drafting…").font(Theme.Font.body)
          }
          .foregroundStyle(Theme.accentText)
        }
        if let suggestion { suggestionBox(suggestion) }
      }
    }
    .modifier(CoachRunnerPresentation(runner: runner))
    // Escape closes the field first, not the page. Leaving the page keeps what was typed.
    .onChange(of: editing) { GoalComposerState.shared.active = editing }
    .onDisappear { if editing, text != why { save(text) } }
    .keepsTyping(goal.id, value: text) { if editing { save(text) } }
  }

  private func suggestionBox(_ s: String) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Draft").font(Theme.Font.captionStrong).foregroundStyle(Theme.accentText)
      Text(s).font(Theme.Font.bodyLarge).lineSpacing(3).foregroundStyle(Theme.ink)
        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      HStack(spacing: 8) {
        Spacer()
        Button("Dismiss") { suggestion = nil }.buttonStyle(.ds(.secondary, size: .small))
        Button("Edit") { text = s; suggestion = nil; editing = true }.buttonStyle(.ds(.secondary, size: .small))
        Button("Use") { save(s); suggestion = nil }.buttonStyle(.ds(.secondary, size: .small))
      }
    }
    .padding(14)
    .background(Theme.suggestedFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.suggestedLine.opacity(0.6)))
  }

  private func save(_ value: String) {
    guard var g = store.goal(goal.id) else { return }
    let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
    g.why = v.isEmpty ? nil : v
    if v.isEmpty { g.notes = "" }
    g.updatedAt = Date()
    store.upsert(g, in: \.goals)
  }

  /// Coach draft through the ContextGateway (preview, privacy filters and the request log apply). Never saved
  /// until the user picks Use.
  private func draft() {
    suggestion = nil
    let words = "Draft 2–3 short sentences, first person and in my voice, on why my goal \"\(goal.title)\" matters to me. "
      + "Use what you know about this season and my other goals. Put only those sentences in message; no ops and no edits."
    runner.prepare(.coachChat, env: env, words: words, goalID: goal.id) { result in
      let text = result.message.trimmingCharacters(in: .whitespacesAndNewlines)
      suggestion = text.isEmpty ? nil : text
    }
  }
}

// MARK: - Next step

/// A calm, neutral bar with the suggested next task and "Make Top Thing".
struct GoalNextStepBar: View {
  let goal: Goal
  let task: TaskItem
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let isTop = TopThingLogic.current(env)?.id == task.id
    HStack(spacing: 14) {
      Text("Next step").font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.muted)
      Hairline(vertical: true).frame(height: 22)
      (Text(GoalPage.taskTitle(task.title, goalTitle: goal.title)).foregroundStyle(Theme.ink)
        + Text("  " + TimeFormat.duration(minutes: TaskRules.remainingMinutes(task))).foregroundStyle(Theme.muted))
        .font(Theme.Font.bodyLargeStrong).lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
      if isTop {
        HStack(spacing: 5) {
          Image(systemName: "star.fill").font(Theme.Font.topThingStar).foregroundStyle(Theme.topThingText)
          Text("Top Thing today").font(Theme.Font.body).foregroundStyle(Theme.muted)
        }
      } else {
        Button("Make Top Thing") { TopThingLogic.set(task.id, env: env) }.buttonStyle(.ds(.secondary, size: .large)).fixedSize()
      }
    }
    .padding(.horizontal, 18).padding(.vertical, 12)
    .surface()
  }
}

// MARK: - Milestones

/// One card: each milestone expands inline to its tasks. Shared due date in the header, pinned milestones last.
struct GoalMilestonesCard: View {
  let goal: Goal
  let marks: [Milestone]
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var expanded: Set<UUID> = []
  @State private var seeded = false
  @State private var addingTo: UUID? {
    didSet { GoalComposerState.shared.active = addingTo != nil }
  }
  @State private var draftTitle = ""
  @State private var startError = false
  @FocusState private var typing: Bool
  @AppStorage("focus.lastMinutes") private var lastMinutes = 25
  @AppStorage("focus.lastPresetId") private var lastPreset = ""

  private func addButton(_ milestone: Milestone? = nil) -> some View {
    let target = milestone?.id ?? Self.otherID
    let add = {
      addingTo = target
      typing = true
    }
    return Group {
      if milestone == nil { Button(action: add) { Label("Add task", systemImage: "plus") }.buttonStyle(.ds(.secondary)) }
      else { IconButton("plus", label: "Add task", action: add) }
    }
    .help("Add a task to " + (milestone?.title ?? goal.title))
    .disabled(store.safeMode != nil)
  }

  @ViewBuilder private func composer(_ milestone: Milestone? = nil) -> some View {
    let target = milestone?.id ?? Self.otherID
    if addingTo == target {
      let title = draftTitle.trimmingCharacters(in: .whitespacesAndNewlines)
      HStack(spacing: 10) {
        TextField("Task title", text: $draftTitle)
          .focused($typing).onAppear { typing = true }
          // Return adds the task and keeps the field open for the next one; starting work is an explicit button.
          .onSubmit { saveTask(title, milestone, start: false, keepOpen: true) }
          .onExitCommand { cancelTask() }
        Button("Add") { saveTask(title, milestone, start: false) }
          .disabled(title.isEmpty)
        Button("Start working") { saveTask(title, milestone, start: true) }
          .buttonStyle(.ds(.primary)).disabled(title.isEmpty)
        IconButton("xmark", label: "Cancel") { cancelTask() }
      }.padding(.bottom, 10)
    }
  }

  private func cancelTask() {
    addingTo = nil
    draftTitle = ""
  }

  private func saveTask(_ title: String, _ milestone: Milestone?, start: Bool, keepOpen: Bool = false) {
    guard !title.isEmpty, store.safeMode == nil, addingTo == (milestone?.id ?? Self.otherID) else { return }
    let prefs = store.settings.focus
    let pomo = prefs.usePomodoro == true ? (prefs.pomodoro ?? .classic) : nil
    let minutes = pomo.map { max(1, $0.totalMinutes) } ?? min(480, max(5, lastMinutes))
    let task = TaskItem(title: title, goalId: goal.id, milestoneId: milestone?.id,
                        estimateMinutes: start ? minutes : 30)
    store.upsert(task, in: \.tasks)
    expanded.insert(milestone?.id ?? Self.otherID)
    if keepOpen { draftTitle = ""; typing = true } else { cancelTask() }
    guard start else { return }
    guard env.engine.session == nil else { startError = true; return }
    let preset = prefs.presets.first { $0.id.uuidString == lastPreset } ?? prefs.presets.first
    if prefs.defaultBlocking != .off,
       preset?.hasTargets(excluding: Bundle.main.bundleIdentifier, sitesEnabled: !DemoWorkspace.enabled) != true {
      let now = AppClock.now
      env.startFocus(block: Block(title: title, taskId: task.id, goalId: goal.id,
                                  start: now, end: now.addingTimeInterval(Double(minutes) * 60)))
      return
    }
    var session = FocusSession(title: title, taskId: task.id, goalId: goal.id,
      plannedMinutes: minutes, blocking: prefs.defaultBlocking, locked: false,
      blockedApps: preset?.apps ?? [], blockedDomains: preset?.domains ?? [], sound: prefs.defaultSound)
    session.pomodoro = pomo
    FocusCompletionWatcher.install(env)
    env.engine.start(session, preferences: prefs)
    guard env.engine.session?.id == session.id else { startError = true; return }
    if prefs.showFloatingWidget { env.panels.widget() }
  }

  private static let otherID = UUID()

  var body: some View {
    let common = GoalPage.commonDueDay(marks, calendar: env.calendar)
    let regular = marks.filter { !$0.isPinned }
    let pinned = marks.filter(\.isPinned)
    let ids = Set(marks.map(\.id))
    let loose = store.tasks.filter { $0.goalId == goal.id && ($0.milestoneId.map { !ids.contains($0) } ?? true) && $0.skippedFor == nil }
    let chevrons = !loose.isEmpty || regular.contains { m in let l = tasks(m); return !l.isEmpty && mirror(m, l) == nil }
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .firstTextBaseline) {
          Text(goal.goalKind == .outcome && regular.contains { !OutcomeTimeline.isTopic($0) } ? "Preparation and topics" : goal.goalKind.milestoneLabel).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          if let common {
            Text((pinned.isEmpty ? "Due " : "Revision due ") + TimeFormat.date(common))
              .font(Theme.Font.number(13, .regular)).foregroundStyle(Theme.muted)
          }
          addButton()
        }
        .padding(.bottom, 8)
        .alert("Task saved. Focus couldn’t start.", isPresented: $startError) {
          Button("OK") {}
        } message: { Text("Check for an active focus session.") }
        composer()
        if marks.isEmpty && loose.isEmpty && addingTo == nil {
          Text(goal.goalKind == .outcome ? "No topics yet" : goal.goalKind == .stretch ? "No steps yet" : "No milestones yet")
            .font(Theme.Font.bodyLarge).foregroundStyle(Theme.faint).padding(.vertical, 6)
        }
        ForEach(Array(regular.enumerated()), id: \.element.id) { i, m in
          milestoneRow(m, common: common, chevron: chevrons)
          if i < regular.count - 1 || !loose.isEmpty { Hairline().padding(.leading, chevrons ? 26 : 0) }
        }
        if !loose.isEmpty { looseRow(loose) }
        if !pinned.isEmpty {
          Hairline().padding(.top, regular.isEmpty && loose.isEmpty ? 0 : 6)
          ForEach(pinned) { pinnedRow($0) }
        }
      }
    }
    .onAppear {
      guard !seeded else { return }
      seeded = true
      if let first = marks.first(where: { m in !m.isDone && !m.isPinned && mirror(m, tasks(m)) == nil && !tasks(m).isEmpty }) {
        expanded.insert(first.id)
      }
    }
  }

  private func tasks(_ m: Milestone) -> [TaskItem] {
    store.tasks.filter { $0.milestoneId == m.id && $0.skippedFor == nil }
  }

  private func toggle(_ id: UUID) {
    withAnimation(DS.animation(Theme.Motion.snappy)) {
      if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }
  }

  /// A milestone whose only task just repeats its title: shown as one row, the check completes the task.
  private func mirror(_ m: Milestone, _ list: [TaskItem]) -> TaskItem? {
    guard list.count == 1, let t = list.first else { return nil }
    let a = GoalPage.taskTitle(t.title, goalTitle: goal.title).lowercased(), b = GoalPage.milestoneTitle(m).lowercased()
    return a == b ? t : nil
  }

  private func milestoneRow(_ m: Milestone, common: Date?, chevron: Bool) -> some View {
    let all = tasks(m)
    let single = mirror(m, all)
    let list = single == nil ? all : []
    let open = expanded.contains(m.id)
    let done = m.isDone || single?.isDone == true
    let day = m.dueDate.map { env.calendar.startOfDay(for: $0) }
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        if chevron {
          Image(systemName: "chevron.right").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 16)
            .opacity(list.isEmpty ? 0 : 1)
        }
        if goal.goalKind == .outcome && OutcomeTimeline.isTopic(m) {
          Text(GoalPage.milestoneTitle(m)).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink)
            .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
          TopicConfidence(topic: m)
        } else {
        MilestoneCheck(done: done) {
          if let single, !m.isDone || single.isDone { Actions.setDone(!single.isDone, task: single, store: store) }
          else { Actions.setMilestone(m, done: !m.isDone, store: store) }
        }.progressMotion(done, duration: 0.18)
        Text(GoalPage.milestoneTitle(m)).font(Theme.Font.bodyLargeStrong)
          .foregroundStyle(done ? Theme.muted : Theme.ink).strikethrough(done, color: Theme.muted)
          .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
        if m.discovered == true { GreyPill(text: "Discovered").fixedSize() }
        }
        if m.autoCompleted == true { AutoBadge().fixedSize() }
        if let due = m.dueDate, day != common {
          Text(TimeFormat.date(due))
            .font(Theme.Font.number(12.5, .regular))
            .foregroundStyle(!m.isDone && due < env.calendar.startOfDay(for: env.todayWorkDay) ? Theme.badText : Theme.muted)
        }
        if let single, !single.isDone {
          Text(TimeFormat.duration(minutes: TaskRules.remainingMinutes(single))).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
            .frame(minWidth: 64, alignment: .trailing)
        }
        if !open && !list.isEmpty {
          let done = list.filter(\.isDone).count
          Text(done > 0 ? "\(done) of \(list.count) tasks" : list.count == 1 ? "1 task" : "\(list.count) tasks")
            .font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted)
            .frame(minWidth: 64, alignment: .trailing)
        }
        if !m.isDone { addButton(m) }
      }
      .padding(.vertical, 11)
      .contentShape(Rectangle())
      .onTapGesture { if !list.isEmpty { toggle(m.id) } }
      .onDrag {
        guard let single else { return NSItemProvider() }
        return CalendarDrag.shared.begin("task:" + single.id.uuidString, title: single.title,
                                         minutes: max(5, TaskRules.remainingMinutes(single)), goalIndex: goal.colorIndex)
      }
      .contextMenu {
        Button(m.isDone ? "Mark not done" : "Mark done") { Actions.setMilestone(m, done: !m.isDone, store: store) }
        Button("Pin") { var c = m; c.isPinned = true; c.updatedAt = Date(); store.upsert(c, in: \.milestones) }
      }
      composer(m)
      if open {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(list) { GoalTaskRow(task: $0, colorIndex: goal.colorIndex, milestones: marks, goalTitle: goal.title) }
        }
        .padding(.leading, chevron ? 52 : 28).padding(.bottom, 8)
      }
    }
  }

  private func looseRow(_ list: [TaskItem]) -> some View {
    let open = expanded.contains(Self.otherID)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "chevron.right").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
          .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 16)
        Text("Other tasks").font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink2)
          .frame(maxWidth: .infinity, alignment: .leading)
        if !open {
          Text(list.count == 1 ? "1 task" : "\(list.count) tasks").font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted)
        }
      }
      .padding(.vertical, 11)
      .contentShape(Rectangle())
      .onTapGesture { toggle(Self.otherID) }
      if open {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(list) { GoalTaskRow(task: $0, colorIndex: goal.colorIndex, milestones: marks, goalTitle: goal.title) }
        }
        .padding(.leading, 26).padding(.bottom, 8)
      }
    }
  }

  /// A pinned milestone (the exam): pin, title and date, its tasks always shown.
  private func pinnedRow(_ m: Milestone) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: m.isDone ? "checkmark" : "flag").font(.system(size: 12, weight: .semibold))
          .foregroundStyle(m.isDone ? Theme.okText : Theme.ink2).frame(width: 16)
        Text(GoalPage.milestoneTitle(m)).font(Theme.Font.bodyLargeStrong)
          .foregroundStyle(m.isDone ? Theme.muted : Theme.ink).strikethrough(m.isDone, color: Theme.muted)
          .frame(maxWidth: .infinity, alignment: .leading)
        if let due = m.dueDate {
          Text(goalShortDay(due)).font(Theme.Font.number(13, .medium)).foregroundStyle(Theme.ink2)
        }
        if goal.goalKind == .outcome && (m.result != nil || goal.result == nil) { ExamResultChip(goal: goal, exam: m) }
        if !m.isDone { addButton(m) }
      }
      .padding(.top, 14).padding(.bottom, 6)
      .contentShape(Rectangle())
      .contextMenu {
        Button(m.isDone ? "Mark not done" : "Mark done") { Actions.setMilestone(m, done: !m.isDone, store: store) }
        Button("Unpin") { var c = m; c.isPinned = false; c.updatedAt = Date(); store.upsert(c, in: \.milestones) }
      }
      composer(m)
      VStack(alignment: .leading, spacing: 0) {
        ForEach(tasks(m)) { GoalTaskRow(task: $0, colorIndex: goal.colorIndex, milestones: marks, goalTitle: goal.title) }
      }
      .padding(.leading, 26)
    }
  }
}

/// The milestone's square check (same look as task checks, a touch larger).
struct MilestoneCheck: View {
  let done: Bool
  let action: () -> Void
  var body: some View {
    Button {
      withAnimation(DS.animation(Theme.Motion.snappy)) { action() }
    } label: {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(done ? Theme.ink : Theme.surface)
        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(done ? Theme.ink : Theme.line2, lineWidth: 1.2))
        .overlay {
          if done { Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.onInk) }
        }
        .frame(width: 18, height: 18)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain).pointerStyle(.link)
    .accessibilityLabel(done ? "Mark not done" : "Mark done")
  }
}

/// Task row on the goal page: check, title (goal prefix stripped for display), remaining estimate; drag to the calendar.
struct GoalTaskRow: View {
  let task: TaskItem
  let colorIndex: Int
  var milestones: [Milestone] = []
  var goalTitle: String? = nil
  @EnvironmentObject var store: DataStore
  @State private var customProgress = false
  var body: some View {
    let title = goalTitle.map { GoalPage.taskTitle(task.title, goalTitle: $0) } ?? task.title
    HStack(spacing: 8) {
      Toggle(isOn: Binding(get: { task.isDone }, set: { Actions.setDone($0, task: task, store: store) })) {
        Text(title).font(Theme.Font.bodyLarge).strikethrough(task.isDone)
          .foregroundStyle(task.isDone ? Theme.muted : Theme.ink).lineLimit(1)
      }
      .toggleStyle(CheckToggleStyle())
      if TaskRules.isPartlyDone(task) { PartialBadge(progress: TaskRules.progressFraction(task)) }
      Spacer(minLength: 8)
      if !task.isDone {
        Text(TimeFormat.duration(minutes: TaskRules.remainingMinutes(task))).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted)
          .fixedSize()
      }
    }
    .help(task.title)
    .contextMenu {
      Button(task.isDone ? "Mark not done" : "Mark done") { Actions.toggle(task, store: store) }
      PartlyDoneMenu(task: task, custom: $customProgress)
      if !milestones.isEmpty {
        Menu("Milestone") {
          Button("None") { var t = task; t.milestoneId = nil; TaskFlow.save([t], store: store) }
          ForEach(milestones) { m in
            Button(m.title) { var t = task; t.milestoneId = m.id; t.goalId = m.goalId; TaskFlow.save([t], store: store) }
          }
        }
      }
    }
    .popover(isPresented: $customProgress, arrowEdge: .bottom) { ProgressPopover(task: task) }
    .padding(.vertical, 6)
    .contentShape(Rectangle())
    .onDrag {
      CalendarDrag.shared.begin("task:" + task.id.uuidString, title: task.title, minutes: max(5, TaskRules.remainingMinutes(task)), goalIndex: colorIndex)
    }
    .taskSwipeActions(task)
  }
}

/// "Wed 9 Dec" (no comma).
func goalShortDay(_ d: Date) -> String {
  TimeFormat.day(d)
}

/// Outcome topic: confidence dots (faded dots stay outlined) and when it was last worked on.
struct ConfidencePrompt: View {
  let topic: Milestone
  let rating: Int
  let close: () -> Void
  @EnvironmentObject var store: DataStore

  var body: some View {
    PromptCard(title: "Readiness check", close: close) {
      Text("Still confident in \(topic.title)?")
    } footer: {
      Button("Not sure") { GoalKindFlow.rate(topic, max(1, rating - 1), store: store); close() }
        .buttonStyle(.ds(.secondary, size: .small))
      Button("Yes") { GoalKindFlow.rate(topic, rating, store: store); close() }
        .buttonStyle(.ds(.primary, size: .small))
    }
  }
}

struct TopicConfidence: View {
  @State private var checking = false
  let topic: Milestone
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let now = AppClock.now
    let last = Readiness.lastTouched(topic, tasks: store.tasks, sessions: store.sessions)
    let eff = Readiness.effective(topic, lastTouched: last, now: now, calendar: env.calendar)
    if let rating = eff, Readiness.needsCheck(topic, lastTouched: last, now: now, calendar: env.calendar) {
      Button("Still confident in \(topic.title)?") { checking = true }
        .buttonStyle(.ds(.secondary, size: .small))
        .popover(isPresented: $checking) {
          ConfidencePrompt(topic: topic, rating: rating, close: { checking = false })
        }
    }
    HStack(spacing: 8) {
      if let last {
        Text(GoalPage.countdown(to: last, from: now, calendar: env.calendar).replacingOccurrences(of: "Today", with: "today"))
          .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
      } else if topic.confidence == nil {
        Text("Unrated").font(Theme.Font.body).foregroundStyle(Theme.faint)
      }
      ConfidenceDots(rated: topic.confidence, effective: eff) { GoalKindFlow.rate(topic, $0, store: store) }
    }
    .fixedSize()
  }
}

/// Outcome exam row: its own result once logged, or "Log result" after the exam day.
struct ExamResultChip: View {
  let goal: Goal
  let exam: Milestone
  @State private var open = false
  var body: some View {
    let past = (exam.dueDate ?? .distantFuture) < AppClock.now
    Group {
      if let r = exam.result {
        Button { open = true } label: { GreyPill(text: r.text.isEmpty ? r.verdict : r.text) }.buttonStyle(.plain)
      } else if past {
        Button("Log result") { open = true }.buttonStyle(.ds(.secondary, size: .small))
      }
    }
    .popover(isPresented: $open, arrowEdge: .bottom) { ResultPopover(goal: goal, exam: exam) { open = false } }
  }
}


/// Whether a goal page's inline task composer is open, so Escape closes it instead of leaving the page.
@MainActor final class GoalComposerState: ObservableObject {
  static let shared = GoalComposerState()
  @Published var active = false
}
