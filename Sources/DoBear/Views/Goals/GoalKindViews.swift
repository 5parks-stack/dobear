import AppKit
import Charts
import DoBearCore
import DoBearPlanner
import SwiftUI

// Goal kinds on the goal page: one card under the header whose content follows the kind (outcome, project, stretch,
// keep-up), plus the small popovers and sheets it opens. Standard goals show nothing here. Labels only, no helper text.

// MARK: - Store helpers

@MainActor enum GoalKindFlow {
  static func log(_ store: DataStore, goal: UUID) -> [GoalLogEntry] {
    store.data.goalLogList.filter { !$0.isDeleted && $0.goalId == goal }.sorted { $0.date > $1.date }
  }

  static func add(_ entry: GoalLogEntry, store: DataStore) {
    store.mutate { d in d.goalLogList.append(entry) }
    if entry.kind == .shipped {
      CompletionMoment.show("Project shipped", key: "shipment-\(entry.id)", big: true)
    }
  }

  static func remove(_ entry: GoalLogEntry, store: DataStore) {
    store.mutate { d in
      if let i = d.goalLogList.firstIndex(where: { $0.id == entry.id }) {
        d.goalLogList[i].deletedAt = AppClock.now; d.goalLogList[i].updatedAt = AppClock.now
      }
    }
  }

  static func update(goal id: UUID, store: DataStore, _ change: (inout Goal) -> Void) {
    store.mutate { d in
      guard let i = d.goals.firstIndex(where: { $0.id == id }) else { return }
      change(&d.goals[i]); d.goals[i].updatedAt = AppClock.now
    }
  }

  static func update(milestone id: UUID, store: DataStore, _ change: (inout Milestone) -> Void) {
    store.mutate { d in
      guard let i = d.milestones.firstIndex(where: { $0.id == id }) else { return }
      change(&d.milestones[i]); d.milestones[i].updatedAt = AppClock.now
    }
  }

  /// Rates a topic (or clears it) and counts the rating as a revision.
  static func rate(_ m: Milestone, _ value: Int?, store: DataStore) {
    update(milestone: m.id, store: store) { $0.confidence = value; $0.lastReviewedAt = value == nil ? $0.lastReviewedAt : AppClock.now }
  }

  /// Logs the final result: the goal counts as done everywhere (lists, Top Thing) until the result is undone.
  static func setResult(_ result: GoalResult?, goal id: UUID, store: DataStore) {
    let first = result?.hit == true && !store.data.goals.contains {
      !$0.isDeleted && $0.goalKind == .outcome && $0.result?.hit == true && $0.result?.noResult != true
    }
    update(goal: id, store: store) { g in
      g.result = result
      g.completedAt = result?.date
      g.autoCompleted = nil
    }
    if result?.hit == true, result?.noResult != true, store.goal(id)?.result?.hit == true {
      CompletionMoment.show(first ? "First outcome hit" : "Outcome hit", key: "outcome-\(id)", big: true)
    }
  }

  /// Adds tasks in one undo step.
  static func addTasks(_ tasks: [TaskItem], store: DataStore) {
    guard !tasks.isEmpty else { return }
    store.mutate { d in d.tasks.append(contentsOf: tasks) }
  }

  static func pause(_ goal: Goal, _ paused: Bool, store: DataStore) {
    update(goal: goal.id, store: store) { $0.pausedAt = paused ? AppClock.now : nil }
  }
}

// MARK: - Shared bits

/// Five dots: filled to the effective confidence, outlined up to the rated value when it has faded. Click to rate;
/// clicking the current rating clears it.
struct ConfidenceDots: View {
  let rated: Int?
  let effective: Int?
  var size: CGFloat = 9
  let set: (Int?) -> Void
  var body: some View {
    HStack(spacing: 3) {
      ForEach(1...5, id: \.self) { n in
        Button { set(rated == n ? nil : n) } label: {
          Circle()
            .fill(n <= (effective ?? 0) ? Theme.ink : Color.clear)
            .overlay(Circle().strokeBorder(n <= (rated ?? 0) ? Theme.ink2 : Theme.line2, lineWidth: 1.2))
            .frame(width: size, height: size)
            .padding(2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .help(rated == n ? "Clear" : "\(n) of 5")
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Confidence")
    .accessibilityValue(rated.map { "\($0) of 5" } ?? "Unrated")
    .accessibilityAdjustableAction { dir in
      let v = rated ?? 0
      switch dir {
      case .increment: set(min(5, v + 1))
      case .decrement: set(v <= 1 ? nil : v - 1)
      @unknown default: break
      }
    }
  }
}

/// One stat in a kind card: big number, small label.
struct KindStat: View {
  let value: String
  let label: String
  var tone: Color = Theme.ink
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(value).font(Theme.Font.number(20, .semibold)).foregroundStyle(tone).lineLimit(1).minimumScaleFactor(0.7)
      Text(label).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1)
    }
    .frame(minWidth: 90, alignment: .leading)
  }
}

/// Quiet banner with actions (stall, budget used, awaiting result).
struct KindBanner<Actions: View>: View {
  let text: String
  @ViewBuilder var actions: () -> Actions
  var body: some View {
    HStack(spacing: 10) {
      Text(text).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink).lineLimit(2)
      Spacer(minLength: 8)
      actions()
    }
    .padding(.horizontal, 14).padding(.vertical, 10)
    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
}

func kindShortDate(_ d: Date) -> String { TimeFormat.date(d) }

/// A log list row: date, text, optional detail; right-click to delete.
struct LogRow: View {
  let entry: GoalLogEntry
  var detail: String? = nil
  var trailing: String? = nil
  @EnvironmentObject var store: DataStore
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(kindShortDate(entry.date)).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted)
        .frame(width: 52, alignment: .leading)
      Text(entry.text.isEmpty ? "–" : entry.text).font(Theme.Font.bodyLarge).foregroundStyle(Theme.ink).lineLimit(1)
      if let detail { Text(detail).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1) }
      Spacer(minLength: 6)
      if let trailing { Text(trailing).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted) }
    }
    .padding(.vertical, 7)
    .contentShape(Rectangle())
    .contextMenu { Button("Delete") { GoalKindFlow.remove(entry, store: store) } }
  }
}

// MARK: - The card

/// The kind's card on the goal page. Nothing for standard goals.
struct GoalKindCard: View {
  let goal: Goal
  let trajectory: Trajectory
  var edit: () -> Void = {}
  var body: some View {
    switch goal.goalKind {
    case .standard: EmptyView()
    case .outcome: OutcomeCard(goal: goal, trajectory: trajectory)
    case .project: ProjectCard(goal: goal, trajectory: trajectory, edit: edit)
    case .stretch: StretchCard(goal: goal)
    case .keepUp: KeepUpCard(goal: goal)
    }
  }
}

// MARK: - Outcome

struct OutcomeCard: View {
  let goal: Goal
  let trajectory: Trajectory
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var score = ""
  @State private var scoreTopic: UUID?
  @State private var planning = false
  @State private var logging = false

  var body: some View {
    let now = AppClock.now
    let phase = OutcomeTimeline.phase(goal: goal, milestones: store.milestones, now: now, calendar: env.calendar)
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          Text(phase == .resolved ? "Result" : phase == .awaitingResult ? "Awaiting result" : "Readiness")
            .font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          if phase != .resolved {
            Button("Log result") { logging = true }.buttonStyle(.ds(phase == .awaitingResult ? .primary : .secondary, size: .small))
              .popover(isPresented: $logging, arrowEdge: .bottom) { ResultPopover(goal: goal, exam: nil) { logging = false } }
          }
        }
        switch phase {
        case .preparing: preparing(now)
        case .awaitingResult: awaiting(now)
        case .resolved: resolved
        }
      }
    }
    .sheet(isPresented: $planning) { RevisionPlanSheet(goal: goal) }
  }

  // Preparing: readiness, scores, plan revision.
  @ViewBuilder private func preparing(_ now: Date) -> some View {
    let scores = Readiness.scores(goal: goal.id, log: store.data.goalLogList)
    let target = ScoreText.parse(goal.targetText ?? "")
    let next = OutcomeTimeline.nextEvent(goal: goal, milestones: store.milestones, now: now, calendar: env.calendar)
    FlowLayout(spacing: 24) {
      KindStat(value: trajectory.readiness.map { ScoreText.percentText($0 * 100) } ?? "–", label: "Ready")
      KindStat(value: trajectory.mockAverage.map(ScoreText.percentText) ?? scores.last?.text ?? "–",
               label: trajectory.mockAverage == nil ? (scores.isEmpty ? "No scores yet" : "Last score") : "Recent scores")
      if let t = goal.targetText, !t.isEmpty { KindStat(value: target.percent.map(ScoreText.percentText) ?? t, label: "Target") }
      if let next { KindStat(value: GoalPage.countdown(to: next, from: now, calendar: env.calendar), label: "Next exam") }
    }
    if scores.count >= 2 { scoreChart(scores, target: target.percent) }
    scoreEntry
    if !scores.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(scores.reversed().prefix(4))) { e in
          LogRow(entry: e, detail: e.milestoneId.flatMap { id in store.milestones.first { $0.id == id }?.title },
                 trailing: e.text.contains("/") || e.text.lowercased().contains("out of") ? e.value.map(ScoreText.percentText) : nil)
        }
      }
    }
    efficiency
    HStack(spacing: 8) {
      Button { planning = true } label: { Label("Plan revision", systemImage: "calendar.badge.plus") }
        .buttonStyle(.ds(.secondary))
        .disabled(next == nil)
        .help(next == nil ? "Add an exam date first" : "Plan revision")
      Spacer()
    }
  }

  private var scoreEntry: some View {
    let topics = OutcomeTimeline.topics(goal: goal.id, milestones: store.milestones)
    return HStack(spacing: 8) {
      TextField("Log a score, e.g. 72/90", text: $score).textFieldStyle(.plain).fieldWell().onSubmit(addScore)
      if !topics.isEmpty {
        Picker("Topic", selection: $scoreTopic) {
          Text("Whole paper").tag(UUID?.none)
          ForEach(topics) { Text($0.title.menuTitle(20)).tag(UUID?.some($0.id)) }
        }
        .dsMenu()
      }
      Button("Add", action: addScore).buttonStyle(.ds(.secondary)).disabled(ScoreText.parse(score).percent == nil)
    }
  }

  private func addScore() {
    guard let e = GoalLogEntry.score(score, goalId: goal.id, milestoneId: scoreTopic, date: AppClock.now) else { return }
    GoalKindFlow.add(e, store: store)
    if let id = scoreTopic { GoalKindFlow.update(milestone: id, store: store) { $0.lastReviewedAt = AppClock.now } }
    score = ""
  }

  private func scoreChart(_ scores: [GoalLogEntry], target: Double?) -> some View {
    let color = Theme.goal(goal.colorIndex).solid
    return Chart {
      ForEach(scores) { e in
        LineMark(x: .value("Day", e.date), y: .value("Score", e.value ?? 0)).foregroundStyle(color)
        PointMark(x: .value("Day", e.date), y: .value("Score", e.value ?? 0)).foregroundStyle(color)
      }
      if let target { RuleMark(y: .value("Target", target)).foregroundStyle(Theme.muted).lineStyle(.init(lineWidth: 1, dash: [3, 3])) }
    }
    .chartYScale(domain: 0...max(100, (scores.compactMap(\.value).max() ?? 100)))
    .frame(height: 110)
    .accessibilityLabel("Scores over time")
  }

  @ViewBuilder private var efficiency: some View {
    let e = StudyEfficiency.compute(goal: goal.id, sessions: store.sessions, tasks: store.tasks, log: store.data.goalLogList)
    if e.taggedSessions > 0 {
      VStack(alignment: .leading, spacing: 4) {
        Text("Study style").font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
        Text("Active \(TimeFormat.duration(hours: e.activeHours)), passive \(TimeFormat.duration(hours: e.passiveHours))")
          .font(Theme.Font.body).foregroundStyle(Theme.ink2)
        if e.hasEnoughData {
          Text(efficiencyLine(e)).font(Theme.Font.body).foregroundStyle(Theme.ink2)
        } else {
          Text(Self.missing(e))
            .font(Theme.Font.body).foregroundStyle(Theme.faint)
        }
      }
    }
  }

  private func efficiencyLine(_ e: StudyEfficiency) -> String {
    guard let active = e.perHourActive, let passive = e.perHourPassive else { return "Add study sessions of both kinds to compare." }
    if max(active, passive) <= 0 { return "Neither kind of study raised scores yet." }
    if abs(active - passive) < 0.05 { return "Active and passive study raised scores equally." }
    return active > passive ? "Active study raised scores more than passive." : "Passive study raised scores more than active."
  }

  /// "Add 2 more scores and 5 sessions".
  static func missing(_ e: StudyEfficiency) -> String {
    let scores = max(0, StudyEfficiency.minScores - e.scoreCount), sessions = max(0, StudyEfficiency.minTagged - e.taggedSessions)
    let parts = [scores > 0 ? "\(scores) more score\(scores == 1 ? "" : "s")" : nil,
                 sessions > 0 ? "\(sessions) \(scores > 0 ? "" : "more ")session\(sessions == 1 ? "" : "s")" : nil].compactMap { $0 }
    return parts.isEmpty ? "Add more scores" : "Add " + parts.joined(separator: " and ")
  }

  // Awaiting: ask for the result, offer the one-time clean-up.
  @ViewBuilder private func awaiting(_ now: Date) -> some View {
    let asking = GoalKindRules.resultAskDue(goal: goal, milestones: store.milestones, now: now, calendar: env.calendar)
    KindBanner(text: asking ? "Got your result?" : "Exams done. Log the result when it arrives.") {
      if let due = goal.resultDue { Text("Due " + kindShortDate(due)).font(Theme.Font.body).foregroundStyle(Theme.muted) }
      if asking {
        Button("Not yet") { GoalKindFlow.update(goal: goal.id, store: store) { $0.resultAskDismissedAt = AppClock.now } }
          .buttonStyle(.ds(.ghost, size: .small))
      }
    }
    if goal.cleanupHandledAt == nil {
      let plan = OutcomeCleanup.plan(goal: goal, data: store.data, now: now)
      if !plan.isEmpty { OutcomeCleanupView(goal: goal, plan: plan) }
    }
  }

  // Resolved: the verdict and what went into it.
  @ViewBuilder private var resolved: some View {
    if let r = goal.result {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(r.noResult == true ? "No result" : r.verdict).font(.system(size: 26, weight: .bold))
          .foregroundStyle(r.hit == false ? Theme.badText : r.hit == true ? Theme.okText : Theme.ink)
        if !r.text.isEmpty && r.noResult != true { Text(r.text).font(Theme.Font.number(22, .semibold)).foregroundStyle(Theme.ink) }
        Spacer()
        Menu {
          Button("Change") { logging = true }
          Button("Undo result") { GoalKindFlow.setResult(nil, goal: goal.id, store: store) }
        } label: { Image(systemName: "ellipsis").foregroundStyle(Theme.ink2) }
          .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("More").accessibilityLabel("More")
          .popover(isPresented: $logging, arrowEdge: .bottom) { ResultPopover(goal: goal, exam: nil) { logging = false } }
      }
      let e = StudyEfficiency.compute(goal: goal.id, sessions: store.sessions, tasks: store.tasks, log: store.data.goalLogList)
      FlowLayout(spacing: 24) {
        if let t = goal.targetText, !t.isEmpty { KindStat(value: t, label: "Target") }
        if let p = goal.prediction, !p.isEmpty { KindStat(value: p, label: "Expected") }
        KindStat(value: TimeFormat.duration(hours: trajectory.totalHours), label: "Studied")
        KindStat(value: "\(e.scoreCount)", label: e.scoreCount == 1 ? "Practice score" : "Practice scores")
      }
      if let line = predictionLine(r) { Text(line).font(Theme.Font.body).foregroundStyle(Theme.ink2) }
    }
  }

  private func predictionLine(_ r: GoalResult) -> String? {
    guard let p = goal.prediction.map({ ScoreText.parse($0) })?.percent, let got = r.percent else { return nil }
    let d = got - p
    if abs(d) < 0.5 { return "As expected." }
    return "You got \(ScoreText.percentText(got)), \(ScoreText.percentText(abs(d)).replacingOccurrences(of: "%", with: "")) \(d > 0 ? "above" : "below") your guess."
  }
}

/// Typed result with Hit / Missed when it can't be compared automatically. `exam` = one paper; nil = the goal.
struct ResultPopover: View {
  let goal: Goal
  let exam: Milestone?
  let done: () -> Void
  @EnvironmentObject var store: DataStore
  @State private var text = ""
  @State private var hit: Bool?
  var body: some View {
    let auto = ScoreText.hit(result: ScoreText.parse(text), target: ScoreText.parse(goal.targetText ?? ""))
    VStack(alignment: .leading, spacing: 12) {
      Text(exam?.title ?? "Result").font(Theme.Font.section)
      TextField("82%, 72/90 or A", text: $text).textFieldStyle(.plain).fieldWell().frame(width: 220).onSubmit(save)
      if exam == nil, !(goal.targetText ?? "").isEmpty, auto == nil, !text.trimmingCharacters(in: .whitespaces).isEmpty {
        SegmentedPills(values: [true, false], selection: Binding(get: { hit ?? true }, set: { hit = $0 })) { $0 ? "Hit" : "Missed" }
      }
      HStack(spacing: 8) {
        if exam == nil {
          Button("No result") {
            GoalKindFlow.setResult(GoalResult(text: "", noResult: true, date: AppClock.now), goal: goal.id, store: store)
            done()
          }
          .buttonStyle(.ds(.ghost, size: .small))
        } else if exam?.result != nil {
          Button("Clear") { GoalKindFlow.update(milestone: exam!.id, store: store) { $0.result = nil }; done() }
            .buttonStyle(.ds(.ghost, size: .small))
        }
        Spacer()
        Button("Save", action: save).buttonStyle(.ds(.primary, size: .small)).keyboardShortcut(.defaultAction)
          .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
    .padding(16).frame(width: 260).doBearAppearance()
    .onAppear {
      text = (exam == nil ? goal.result : exam?.result)?.text ?? ""
      hit = exam == nil ? goal.result?.hit : exam?.result?.hit
    }
  }

  private func save() {
    let t = text.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return }
    let needsChoice = !(goal.targetText ?? "").isEmpty
    let r = ScoreText.result(t, target: goal.targetText, date: AppClock.now, hit: needsChoice ? (hit ?? true) : nil)
    if let exam {
      GoalKindFlow.update(milestone: exam.id, store: store) { $0.result = r; $0.isDone = true }
    } else {
      GoalKindFlow.setResult(r, goal: goal.id, store: store)
    }
    done()
  }
}

/// The one-time "exams are over" clean-up. Nothing happens without a tick; one undo reverses it.
struct OutcomeCleanupView: View {
  let goal: Goal
  let plan: OutcomeCleanup
  @EnvironmentObject var store: DataStore
  @State private var blocks = true
  @State private var tasks = false
  @State private var windows = true
  @State private var habits = false
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Tidy up").font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink)
      if !plan.futureBlocks.isEmpty { toggle("Remove \(count(plan.futureBlocks.count, "future block"))", $blocks) }
      if !plan.openTasks.isEmpty { toggle("Delete \(count(plan.openTasks.count, "unfinished task"))", $tasks) }
      if !plan.protectedWindows.isEmpty { toggle("Free \(count(plan.protectedWindows.count, "protected time"))", $windows) }
      if !plan.habits.isEmpty { toggle("Archive \(count(plan.habits.count, "linked habit"))", $habits) }
      HStack(spacing: 8) {
        Spacer()
        Button("Keep everything") { GoalKindFlow.update(goal: goal.id, store: store) { $0.cleanupHandledAt = AppClock.now } }
          .buttonStyle(.ds(.ghost, size: .small))
        Button("Tidy up") {
          store.mutate { d in
            OutcomeCleanup.apply(plan, goal: goal.id, removeBlocks: blocks, deleteTasks: tasks, releaseWindows: windows,
                                 archiveHabits: habits, to: &d, now: AppClock.now)
          }
        }
        .buttonStyle(.ds(.secondary, size: .small))
        .disabled(!(blocks || tasks || windows || habits))
      }
    }
    .padding(14)
    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }
  private func toggle(_ title: String, _ on: Binding<Bool>) -> some View {
    Toggle(isOn: on) { Text(title).font(Theme.Font.ui) }.toggleStyle(CheckToggleStyle())
  }
  private func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

/// Review the proposed revision tasks, untick any, add the rest as ordinary tasks.
struct RevisionPlanSheet: View {
  let goal: Goal
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @Environment(\.dismiss) var dismiss
  @State private var drafts: [RevisionPlanner.Draft] = []
  @State private var skipped: Set<UUID> = []
  @State private var minutes = 60

  var body: some View {
    SheetChrome(title: "Revision plan", width: 560, close: { dismiss() }, draft: true) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          Text("Session length").font(Theme.Font.ui).foregroundStyle(Theme.ink2)
          SegmentedPills(values: [45, 60, 90], selection: $minutes) { TimeFormat.duration(minutes: $0) }
          Spacer()
          Text("\(TimeFormat.duration(hours: Double(goal.weeklyHours ?? 5))) a week").font(Theme.Font.body).foregroundStyle(Theme.muted)
        }
        if drafts.isEmpty {
          Text("Nothing to add").font(Theme.Font.bodyLarge).foregroundStyle(Theme.faint).padding(.vertical, 12)
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(drafts) { d in
              HStack(spacing: 10) {
                Toggle(isOn: Binding(get: { !skipped.contains(d.id) }, set: { on in if on { skipped.remove(d.id) } else { skipped.insert(d.id) } })) {
                  Text(d.title).font(Theme.Font.bodyLarge).lineLimit(1)
                }
                .toggleStyle(CheckToggleStyle())
                Spacer(minLength: 6)
                Text(d.reason).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1)
                Text(TimeFormat.duration(minutes: d.minutes)).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted).lineLimit(1).frame(width: 84, alignment: .trailing)
                Text(goalShortDay(d.due)).font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.ink2).frame(width: 86, alignment: .trailing)
              }
              .padding(.vertical, 6)
              Hairline()
            }
          }
        }
        .frame(height: 320)
      }
    } footer: {
      Spacer()
      Button("Cancel") { dismiss() }.buttonStyle(.ds(.secondary))
      Button(drafts.count - skipped.count == 1 ? "Add 1 task" : "Add \(drafts.count - skipped.count) tasks") {
        let chosen = drafts.filter { !skipped.contains($0.id) }
        GoalKindFlow.addTasks(RevisionPlanner.tasks(chosen, goal: goal, now: AppClock.now), store: store)
        dismiss()
      }
      .buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
      .disabled(drafts.count == skipped.count)
    }
    .onAppear(perform: refresh)
    .onChange(of: minutes) { _, _ in refresh() }
  }

  private func refresh() {
    drafts = RevisionPlanner.propose(goal: goal, milestones: store.milestones, tasks: store.tasks, sessions: store.sessions,
                                     now: AppClock.now, calendar: env.calendar, sessionMinutes: minutes)
    skipped = []
  }
}

// MARK: - Project

struct ProjectCard: View {
  let goal: Goal
  let trajectory: Trajectory
  let edit: () -> Void
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var shipped = ""
  @State private var wrapping = false
  @AppStorage("goalKind.stallDismissed") private var stallDismissed = ""

  var body: some View {
    let now = AppClock.now
    let log = GoalKindFlow.log(store, goal: goal.id).filter { $0.kind == .shipped }
    let stalled = GoalKindRules.projectStalled(goal: goal, blocks: store.blocks, sessions: store.sessions, tasks: store.tasks, now: now)
      && !dismissedRecently(now)
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          Text("Project").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          if !goal.isCompleted {
            Button(goal.isPaused ? "Resume" : "Pause") { GoalKindFlow.pause(goal, !goal.isPaused, store: store) }
              .buttonStyle(.ds(.ghost, size: .small))
            Button("Finish goal") { wrapping = true }.buttonStyle(.ds(.secondary, size: .small))
          } else {
            Button("Reopen") { Actions.setGoal(goal, done: false, store: store) }.buttonStyle(.ds(.ghost, size: .small))
          }
        }
        if goal.isPaused {
          KindBanner(text: "Paused") {
            Button("Resume") { GoalKindFlow.pause(goal, false, store: store) }.buttonStyle(.ds(.secondary, size: .small))
          }
        } else if stalled {
          KindBanner(text: "No work for 3 weeks") {
            Button("Dismiss") { stallDismissed = goal.id.uuidString + "|" + String(now.timeIntervalSince1970) }
              .buttonStyle(.ds(.ghost, size: .small))
            Button("Pause") { GoalKindFlow.pause(goal, true, store: store) }.buttonStyle(.ds(.secondary, size: .small))
            Button("Finish goal") { wrapping = true }.buttonStyle(.ds(.secondary, size: .small))
          }
        } else if trajectory.budgetUsed && !goal.isCompleted {
          KindBanner(text: "Time budget used") {
            Button("+5 h") { GoalKindFlow.update(goal: goal.id, store: store) { $0.targetHours = ($0.targetHours ?? 0) + 5 } }
              .buttonStyle(.ds(.secondary, size: .small))
            Button("Edit goal", action: edit).buttonStyle(.ds(.ghost, size: .small))
            Button("Finish goal") { wrapping = true }.buttonStyle(.ds(.secondary, size: .small))
          }
        }
        FlowLayout(spacing: 24) {
          KindStat(value: TimeFormat.duration(hours: trajectory.doneHours), label: goal.weeklyHours.map { "of \(TimeFormat.duration(hours: $0)) this week" } ?? "This week")
          KindStat(value: TimeFormat.duration(hours: trajectory.totalHours), label: goal.targetHours.map { "of \(TimeFormat.duration(hours: $0)) budget" } ?? "Total")
          KindStat(value: "\(log.count)", label: "Shipped")
        }
        HStack(spacing: 8) {
          TextField("Shipped…", text: $shipped).textFieldStyle(.plain).fieldWell().onSubmit(addShipped)
          Button("Add", action: addShipped).buttonStyle(.ds(.secondary)).disabled(shipped.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        if !log.isEmpty {
          VStack(alignment: .leading, spacing: 0) { ForEach(log.prefix(5)) { LogRow(entry: $0) } }
        }
      }
    }
    .sheet(isPresented: $wrapping) { WrapUpSheet(goal: goal) }
  }

  private func dismissedRecently(_ now: Date) -> Bool {
    let parts = stallDismissed.split(separator: "|")
    guard parts.count == 2, parts[0] == goal.id.uuidString, let t = Double(parts[1]) else { return false }
    return now.timeIntervalSince1970 - t < 21 * 86400
  }

  private func addShipped() {
    let text = shipped.trimmingCharacters(in: .whitespaces)
    guard !text.isEmpty else { return }
    GoalKindFlow.add(GoalLogEntry(goalId: goal.id, kind: .shipped, date: AppClock.now, text: text), store: store)
    shipped = ""
  }
}

/// Three short answers, saved as a goal note, then the project is done.
struct WrapUpSheet: View {
  let goal: Goal
  @EnvironmentObject var store: DataStore
  @Environment(\.dismiss) var dismiss
  @State private var built = ""
  @State private var learned = ""
  @State private var differently = ""
  var body: some View {
    SheetChrome(title: "Finish goal", width: 480, close: { dismiss() }, draft: true) {
      VStack(alignment: .leading, spacing: 12) {
        field("What you built", $built)
        field("What you learned", $learned)
        field("What you’d do differently", $differently)
      }
    } footer: {
      Spacer()
      Button("Cancel") { dismiss() }.buttonStyle(.ds(.secondary))
      Button("Finish goal") {
        let lines = [("Built", built), ("Learned", learned), ("Next time", differently)]
          .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
          .map { "\($0.0): \($0.1.trimmingCharacters(in: .whitespacesAndNewlines))" }
        if !lines.isEmpty {
          store.upsert(Note(text: (["Wrap-up"] + lines).joined(separator: "\n"), subjectTitle: goal.title, goalId: goal.id), in: \.noteList)
        }
        GoalKindFlow.update(goal: goal.id, store: store) { $0.completedAt = AppClock.now; $0.autoCompleted = nil; $0.pausedAt = nil }
        dismiss()
        if store.goal(goal.id)?.isCompleted == true {
          CompletionMoment.show("Project complete", key: "goal-\(goal.id)", big: true)
        }
      }
      .buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
    }
  }
  private func field(_ title: String, _ text: Binding<String>) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      SectionHeader(title: title)
      TextField("", text: text, axis: .vertical).lineLimit(1...4).fieldWell()
    }
  }
}

// MARK: - Stretch

struct StretchCard: View {
  let goal: Goal
  @EnvironmentObject var store: DataStore
  @State private var logging = false
  var body: some View {
    let attempts = GoalKindFlow.log(store, goal: goal.id).filter { $0.kind == .attempt }
    let week = attempts.filter { $0.date > AppClock.now.addingTimeInterval(-7 * 86400) }.count
    let steps = MilestoneRules.ordered(store.milestones, goal: goal.id)
    let gap = GoalKindRules.discomfortGap(goal: goal.id, log: store.data.goalLogList)
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          Text("Attempts").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          Button { logging = true } label: { Label("Log attempt", systemImage: "plus") }
            .buttonStyle(.ds(.primary, size: .small))
            .popover(isPresented: $logging, arrowEdge: .bottom) { AttemptPopover(goal: goal) { logging = false } }
        }
        FlowLayout(spacing: 24) {
          KindStat(value: "\(attempts.count)", label: "Attempts")
          KindStat(value: goal.targetValue.map { "\(week) of \(Int($0))" } ?? "\(week)", label: "This week")
          if !steps.isEmpty { KindStat(value: "\(min(steps.count, steps.filter(\.isDone).count + 1)) of \(steps.count)", label: "Step") }
          if let gap { KindStat(value: String(format: "%+.1f", gap), label: gap >= 0 ? "Easier than feared" : "Harder than feared") }
        }
        if !attempts.isEmpty {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(attempts.prefix(5)) { e in
              LogRow(entry: e, detail: e.note,
                     trailing: [e.outcome?.label, e.before.flatMap { b in e.after.map { "\(b)→\($0)" } }].compactMap { $0 }.joined(separator: " · "))
            }
          }
        }
      }
    }
  }
}

/// Step, how it went, expected and actual discomfort, note. Two taps minimum (outcome + Save).
struct AttemptPopover: View {
  let goal: Goal
  let done: () -> Void
  @EnvironmentObject var store: DataStore
  @State private var step: UUID?
  @State private var outcome: AttemptOutcome = .yes
  @State private var before: Int?
  @State private var after: Int?
  @State private var note = ""
  var body: some View {
    let steps = MilestoneRules.ordered(store.milestones, goal: goal.id)
    VStack(alignment: .leading, spacing: 12) {
      Text("Attempt").font(Theme.Font.section)
      if !steps.isEmpty {
        Picker("Step", selection: $step) {
          Text("No step").tag(UUID?.none)
          ForEach(steps) { Text($0.title.menuTitle()).tag(UUID?.some($0.id)) }
        }
        .dsMenu()
      }
      SegmentedPills(values: AttemptOutcome.allCases, selection: $outcome) { $0.label }
      HStack { Text("Expected").font(Theme.Font.ui).frame(width: 70, alignment: .leading); ConfidenceDots(rated: before, effective: before) { before = $0 } }
      HStack { Text("Actual").font(Theme.Font.ui).frame(width: 70, alignment: .leading); ConfidenceDots(rated: after, effective: after) { after = $0 } }
      TextField("Note", text: $note).textFieldStyle(.plain).fieldWell()
      HStack { Spacer(); Button("Save", action: save).buttonStyle(.ds(.primary, size: .small)).keyboardShortcut(.defaultAction) }
    }
    .padding(16).frame(width: 300).doBearAppearance()
    .onAppear { step = steps.first { !$0.isDone }?.id }
  }
  private func save() {
    let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
    let title = step.flatMap { id in store.milestones.first { $0.id == id }?.title } ?? outcome.label
    GoalKindFlow.add(GoalLogEntry(goalId: goal.id, milestoneId: step, kind: .attempt, date: AppClock.now, text: title,
                                  outcome: outcome, before: before, after: after, note: trimmed.isEmpty ? nil : trimmed), store: store)
    if outcome == .yes, let id = step, let m = store.milestones.first(where: { $0.id == id }), !m.isDone {
      Actions.setMilestone(m, done: true, store: store)
    }
    done()
  }
}

// MARK: - Keep up

/// A keep-up check-in as a small popover, for places outside the goal page (Today's For today, the daily review).
struct CheckInPopover: View {
  let goal: Goal
  let done: () -> Void
  @EnvironmentObject var store: DataStore
  @State private var value = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(goal.title).font(Theme.Font.section).lineLimit(2)
      TextField(goal.unit ?? "Value", text: $value).textFieldStyle(.plain).fieldWell().frame(width: 160).onSubmit(save)
      HStack {
        Spacer()
        Button("Check in", action: save).buttonStyle(.ds(.primary, size: .small)).keyboardShortcut(.defaultAction)
          .disabled(number == nil)
      }
    }
    .padding(16).frame(width: 220).doBearAppearance()
  }
  private var number: Double? { Amount.typed(value) }
  private func save() {
    guard let n = number else { return }
    GoalKindFlow.add(GoalLogEntry(goalId: goal.id, kind: .checkIn, date: AppClock.now,
                                  text: GoalKindRules.number(n) + (goal.unit.map { " " + $0 } ?? ""), value: n), store: store)
    done()
  }
}

struct KeepUpCard: View {
  let goal: Goal
  @EnvironmentObject var store: DataStore
  @State private var value = ""
  var body: some View {
    let checks = GoalKindRules.checkIns(goal: goal.id, log: store.data.goalLogList)
    let unit = goal.unit ?? ""
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 14) {
        HStack(alignment: .firstTextBaseline) {
          Text("Check-ins").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          Text(bandText).font(Theme.Font.body).foregroundStyle(Theme.muted)
        }
        HStack(spacing: 8) {
          TextField(unit.isEmpty ? "Value" : unit, text: $value).textFieldStyle(.plain).fieldWell().frame(width: 140).onSubmit(add)
          Button("Check in", action: add).buttonStyle(.ds(.secondary)).disabled(number == nil)
          Spacer()
        }
        if checks.count >= 2 { chart(checks) }
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(checks.reversed().prefix(5))) { e in
            let ok = GoalKindRules.inBand(e.value ?? 0, goal: goal)
            LogRow(entry: e, trailing: ok ? "In range" : "Out of range")
          }
        }
      }
    }
  }
  private var number: Double? { Amount.typed(value) }
  private var bandText: String {
    let u = goal.unit.map { " " + $0 } ?? ""
    switch (goal.bandMin, goal.bandMax) {
    case let (lo?, hi?): return "\(GoalKindRules.number(lo))–\(GoalKindRules.number(hi))\(u)"
    case let (lo?, nil): return "At least \(GoalKindRules.number(lo))\(u)"
    case let (nil, hi?): return "At most \(GoalKindRules.number(hi))\(u)"
    default: return ""
    }
  }
  private func add() {
    guard let n = number else { return }
    GoalKindFlow.add(GoalLogEntry(goalId: goal.id, kind: .checkIn, date: AppClock.now, text: GoalKindRules.number(n) + (goal.unit.map { " " + $0 } ?? ""),
                                  value: n), store: store)
    value = ""
  }
  private func chart(_ checks: [GoalLogEntry]) -> some View {
    let color = Theme.goal(goal.colorIndex).solid
    return Chart {
      if let lo = goal.bandMin, let hi = goal.bandMax {
        RectangleMark(yStart: .value("Min", lo), yEnd: .value("Max", hi)).foregroundStyle(Theme.okSurface.opacity(0.6))
      }
      ForEach(checks.suffix(12)) { e in
        LineMark(x: .value("Day", e.date), y: .value("Value", e.value ?? 0)).foregroundStyle(color)
        PointMark(x: .value("Day", e.date), y: .value("Value", e.value ?? 0)).foregroundStyle(color)
      }
    }
    .frame(height: 100)
    .accessibilityLabel("Check-ins over time")
  }
}

// MARK: - Focus result row

/// On the focus result card: Active/Passive for outcome goals, a "Learned" line for projects. Optional, never required.
struct SessionKindRow: View {
  let session: FocusSession
  @ObservedObject var store: DataStore
  @State private var learned = ""
  /// Its own, because the note on the same card is kept by the session.
  @State private var typingID = UUID()
  @State private var saved = false

  private var goal: Goal? {
    let id = session.goalId ?? store.task(session.taskId)?.goalId ?? store.block(session.blockId)?.goalId
    return id.flatMap { store.goal($0) }
  }

  var body: some View {
    if let goal {
      switch goal.goalKind {
      case .outcome:
        HStack(spacing: 10) {
          Text("Study").font(Theme.Font.ui).foregroundStyle(Theme.ink2)
          Spacer()
          ForEach(StudyMode.allCases, id: \.self) { mode in
            let on = current == mode
            Button(mode.label) { set(on ? nil : mode) }
              .buttonStyle(.ds(on ? .primary : .secondary, size: .small))
          }
        }
      case .project:
        HStack(spacing: 8) {
          TextField("Learned…", text: $learned).textFieldStyle(.plain).fieldWell().onSubmit { save(goal) }
          if saved { Image(systemName: "checkmark").foregroundStyle(Theme.okText) }
        }
        // Closing the card without Return keeps the line.
        .keepsTyping(typingID, value: learned) { save(goal) }
        .onDisappear { save(goal) }
      default: EmptyView()
      }
    }
  }

  private var current: StudyMode? { store.data.sessions.first { $0.id == session.id }?.studyMode }

  private func set(_ mode: StudyMode?) {
    store.mutate { d in
      if let i = d.sessions.firstIndex(where: { $0.id == session.id }) { d.sessions[i].studyMode = mode; d.sessions[i].updatedAt = AppClock.now }
    }
  }

  private func save(_ goal: Goal) {
    let text = learned.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    store.upsert(Note(text: "Learned: " + text, subjectTitle: goal.title, goalId: goal.id, sessionId: session.id), in: \.noteList)
    learned = ""
    saved = true
  }
}

// MARK: - Weekly review

/// Weekly review: one quick row per goal that isn't a standard goal and was touched this week (keep-up goals always,
/// outcomes awaiting a result always). Every write is immediate and optional.
struct GoalKindReviewCard: View {
  let period: DateInterval
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment

  var body: some View {
    let rows = goals
    if !rows.isEmpty {
      Card(padding: 16) {
        VStack(alignment: .leading, spacing: 12) {
          SectionHeader(title: "Goal check-ins")
          ForEach(rows) { GoalKindReviewRow(goal: $0, period: period) }
        }
      }
    }
  }

  private var goals: [Goal] { Self.goals(store: store, period: period, calendar: env.calendar) }

  static func goals(store: DataStore, period: DateInterval, calendar: Calendar) -> [Goal] {
    let now = AppClock.now
    // A goal left behind in a season that was over before this week isn't kept up any more.
    let over = Set(store.data.seasons.filter { !$0.isDeleted && $0.end <= period.start }.map(\.id))
    return store.goals.filter { g in
      guard g.goalKind != .standard, !g.isPaused, !(g.isCompleted && g.goalKind != .outcome) else { return false }
      switch g.goalKind {
      case .keepUp: return !(g.seasonId.map(over.contains) ?? false)
      case .outcome:
        let phase = OutcomeTimeline.phase(goal: g, milestones: store.milestones, now: now, calendar: calendar)
        if phase == .awaitingResult { return true }
        return phase == .preparing && !GoalKindReviewRow.touchedTopics(g, store: store, period: period).isEmpty
      case .project, .stretch:
        return Analytics.goalHours(goal: g.id, blocks: store.blocks, sessions: store.sessions, tasks: store.tasks, in: period) > 0
          || store.data.goalLogList.contains { $0.goalId == g.id && !$0.isDeleted && period.includes($0.date) }
      case .standard: return false
      }
    }
  }
}

struct GoalKindReviewRow: View {
  let goal: Goal
  let period: DateInterval
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var text = ""
  @State private var typingID = UUID()
  @State private var popover = false

  static func touchedTopics(_ g: Goal, store: DataStore, period: DateInterval) -> [Milestone] {
    OutcomeTimeline.topics(goal: g.id, milestones: store.milestones).filter { m in
      Readiness.lastTouched(m, tasks: store.tasks, sessions: store.sessions).map(period.contains) ?? false
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        GoalDot(goal: goal)
        Text(goal.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(1)
        Spacer()
        trailing
      }
      if goal.goalKind == .outcome {
        ForEach(Self.touchedTopics(goal, store: store, period: period)) { m in
          HStack {
            Text(m.title).font(Theme.Font.ui).foregroundStyle(Theme.ink2).lineLimit(1)
            Spacer()
            ConfidenceDots(rated: m.confidence, effective: m.confidence) { GoalKindFlow.rate(m, $0, store: store) }
          }
          .padding(.leading, 28)
        }
      }
    }
  }

  @ViewBuilder private var trailing: some View {
    switch goal.goalKind {
    case .outcome:
      if OutcomeTimeline.phase(goal: goal, milestones: store.milestones, now: AppClock.now, calendar: env.calendar) == .awaitingResult {
        Button("Log result") { popover = true }.buttonStyle(.ds(.secondary, size: .small))
          .popover(isPresented: $popover, arrowEdge: .bottom) { ResultPopover(goal: goal, exam: nil) { popover = false } }
      }
    case .keepUp:
      TextField(goal.unit ?? "Value", text: $text).textFieldStyle(.plain).fieldWell().frame(width: 100).onSubmit(checkIn)
      Button("Check in", action: checkIn).buttonStyle(.ds(.secondary, size: .small)).disabled(number == nil)
    case .project:
      TextField("Shipped…", text: $text).textFieldStyle(.plain).fieldWell().frame(width: 200).onSubmit(ship)
        // There is no button, so leaving the review keeps the line.
        .keepsTyping(typingID, value: text, save: ship)
        .onDisappear(perform: ship)
    case .stretch:
      let n = store.data.goalLogList.filter { $0.goalId == goal.id && !$0.isDeleted && $0.kind == .attempt && period.includes($0.date) }.count
      Text("\(n) attempt\(n == 1 ? "" : "s")").font(Theme.Font.body).foregroundStyle(Theme.muted)
      Button("Log attempt") { popover = true }.buttonStyle(.ds(.secondary, size: .small))
        .popover(isPresented: $popover, arrowEdge: .bottom) { AttemptPopover(goal: goal) { popover = false } }
    case .standard: EmptyView()
    }
  }

  private var number: Double? { Amount.typed(text) }
  private func checkIn() {
    guard let n = number else { return }
    GoalKindFlow.add(GoalLogEntry(goalId: goal.id, kind: .checkIn, date: AppClock.now,
                                  text: GoalKindRules.number(n) + (goal.unit.map { " " + $0 } ?? ""), value: n), store: store)
    text = ""
  }

  private func ship() {
    let t = text.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty else { return }
    GoalKindFlow.add(GoalLogEntry(goalId: goal.id, kind: .shipped, date: AppClock.now, text: t), store: store)
    text = ""
  }
}

// MARK: - Paste a list

/// Adds one milestone per non-empty line on the clipboard (bullets and numbering stripped).
@MainActor enum MilestonePaste {
  static func lines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map { line in
      var s = line.trimmingCharacters(in: .whitespaces)
      while let c = s.first, "-•*–·".contains(c) { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) }
      if let r = s.range(of: #"^\d+[\.\)]\s*"#, options: .regularExpression) { s.removeSubrange(r) }
      return s
    }
    .filter { !$0.isEmpty }
  }

  static func paste(into goal: Goal, store: DataStore) -> Int {
    guard let text = NSPasteboard.general.string(forType: .string) else { return 0 }
    let titles = lines(text)
    guard !titles.isEmpty else { return 0 }
    let start = store.milestones.filter { $0.goalId == goal.id }.count
    let now = AppClock.now
    store.mutate { d in
      if !d.goals.contains(where: { $0.id == goal.id }) { d.goals.append(goal) }
      for (i, t) in titles.enumerated() { d.milestones.append(Milestone(goalId: goal.id, title: t, order: start + i, now: now)) }
    }
    return titles.count
  }
}
