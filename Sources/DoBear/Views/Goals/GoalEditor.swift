import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Goal setup and editing: why, done-definition, measure and target, weekly hours, Must/Worth, area,
/// window inside the season, obstacles with an if/then plan, private, colour, and weighted milestones.
struct GoalEditor: View {
  @State var goal: Goal
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @Environment(\.dismiss) var dismiss
  @State var milestone = ""
  @State private var examTitle = ""
  @State private var examDate = AppClock.now
  /// Days are saved as midnight; with a time of day they would count as a deadline at that minute.
  private static var today: Date { AppCalendar.today(now: AppClock.now) }
  @State private var proposal: WeightProposal?
  @State private var coachNote: String?
  @StateObject private var runner = CoachRunner()
  @State private var moreOpen: Bool?
  /// The goal, its milestones and its tasks as they were on opening. Milestones save as they are added, so Cancel puts them back.
  @State private var before: AppData?
  /// Weights still in their chips, without Return. Save keeps them; Cancel doesn't.
  @State var typedWeights = TypedWeights()
  final class TypedWeights { var values: [UUID: Double?] = [:] }
  var isNew: Bool { store.goal(goal.id) == nil }
  var season: Season? { store.data.seasons.first { $0.id == goal.seasonId } }

  var body: some View {
    let editing = (before ?? store.data).goals.contains { $0.id == goal.id }
    SheetChrome(title: editing ? "Edit goal" : "New goal", width: 580, close: cancel) {
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          HStack(spacing: 10) {
            GoalSymbolPicker(goal: $goal)
            TextField("Name the goal", text: $goal.title)
              .textFieldStyle(.plain).font(.system(size: 20, weight: .semibold))
          }
          FormRow("Type", divider: false) {
            SegmentedPills(values: GoalKind.allCases, selection: Binding(get: { goal.goalKind }, set: { goal.kind = $0 == .standard ? nil : $0 })) {
              $0.displayName
            }
          }
          // Only what this kind needs to work; everything else is under More options.
          VStack(spacing: 0) { essentialRows }
          if goal.goalKind == .outcome { exams }
          if goal.goalKind != .keepUp { milestones }
          MoreOptions(isOpen: $moreOpen) {
            VStack(alignment: .leading, spacing: 20) {
              colours
              VStack(alignment: .leading, spacing: 10) {
                labelled("Why it matters") {
                  TextField("", text: text(\.why, fallback: goal.notes), prompt: Text("Because…"), axis: .vertical)
                    .lineLimit(1...4).fieldWell()
                }
                labelled("Done looks like") {
                  TextField("", text: text(\.doneDefinition), prompt: Text(donePrompt), axis: .vertical)
                    .lineLimit(1...3).fieldWell()
                }
              }
              obstacles
              VStack(spacing: 0) {
                FormRow("Priority") {
                  SegmentedPills(values: GoalPriority.allCases, selection: $goal.priority) { $0.displayName }
                }
                if goal.goalKind == .standard {
                  FormRow("Measure") {
                    SegmentedPills(values: GoalMeasure.allCases, selection: Binding(get: { goal.measure }, set: { goal.progressMeasure = $0 })) {
                      switch $0 { case .milestones: "Milestones"; case .count: "Count"; case .hours: "Hours" }
                    }
                  }
                  if goal.measure == .count {
                    FormRow("Target") {
                      HStack(spacing: 6) {
                        TextField("0", value: $goal.progressValue, format: .number).frame(width: 52).fieldWell()
                          .multilineTextAlignment(.trailing)
                        Text("of").foregroundStyle(Theme.muted)
                        TextField("12", value: $goal.targetValue, format: .number).frame(width: 52).fieldWell()
                          .multilineTextAlignment(.trailing)
                        TextField("unit", text: Binding(get: { goal.unit ?? "" }, set: { goal.unit = $0.isEmpty ? nil : $0 }))
                          .frame(width: 90).fieldWell()
                      }
                    }
                  }
                  if goal.measure == .hours {
                    FormRow("Target hours") {
                      TextField("40", value: $goal.targetHours, format: .number).frame(width: 60).fieldWell().multilineTextAlignment(.trailing)
                    }
                  }
                }
                moreKindRows
                if !Self.weeklyHoursIsEssential(goal.goalKind) { hoursAWeek }
                WeekRhythmRows(goal: $goal)
                FormRow("Area") {
                  Picker("Area", selection: $goal.areaId) {
                    Text("None").tag(UUID?.none)
                    ForEach(store.settings.areas) { Text($0.name.menuTitle()).tag(UUID?.some($0.id)) }
                  }
                  .dsMenu()
                }
                FormRow("Window") { window }
                FormRow("Private") { DSSwitch(isOn: $goal.isPrivate) }
                FormRow("Support area", divider: false) { DSSwitch(isOn: $goal.isSupportArea) }
              }
              if goal.goalKind == .standard { MilestoneAutoCompleteToggle(compact: true) }
            }
          }
          if !isNew { RelatedJournalEntries(goalId: goal.id, limit: 4) }
        }
        .padding(.bottom, 4)
      }
      .frame(height: 520)
    } footer: {
      if !isNew {
        Button("Archive") {
          goal.archived = true
          save()
        }
        .buttonStyle(.ds(.ghost))
      }
      Spacer()
      Button("Cancel", action: cancel).buttonStyle(.ds(.secondary))
      Button("Save") { save() }
        .buttonStyle(.ds(.primary))
        .keyboardShortcut(.defaultAction)
        .disabled(goal.title.trimmingCharacters(in: .whitespaces).isEmpty)
    }
    .onExitCommand(perform: cancel)
    .onAppear {
      if before == nil { before = store.data }
      if moreOpen == nil { moreOpen = FormPrefs.showAll || (!isNew && usesMoreFields) }
      if isNew { goal.colorIndex = Self.freshColour(store.goals) }
      // Older planners have goals that are private only in Settings › Coach.
      if store.settings.ai.privateGoalIds.contains(goal.id) { goal.isPrivate = true }
    }
    .sheet(item: $proposal) { WeightProposalSheet(proposal: $0) }
    .modifier(CoachRunnerPresentation(runner: runner))
  }

  /// New goals take the least-used colour so they're told apart without picking one.
  static func freshColour(_ goals: [Goal]) -> Int {
    let used = Dictionary(grouping: goals.filter { !$0.archived }, by: \.colorIndex).mapValues(\.count)
    return (0..<8).min { (used[$0] ?? 0, $0) < (used[$1] ?? 0, $1) } ?? 0
  }

  private var colours: some View {
    HStack(spacing: 8) {
      ForEach(0..<8, id: \.self) { i in
        Button {
          withAnimation(DS.animation(Theme.Motion.snappy)) { goal.colorIndex = i }
        } label: {
          Circle().fill(Theme.goal(i).solid).frame(width: 18, height: 18)
            .padding(3)
            .overlay(Circle().strokeBorder(goal.colorIndex == i ? Theme.ink : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.plain).pointerStyle(.link).accessibilityLabel(Theme.goalColorNames[i])
      }
      ColorPicker("Custom…", selection: Binding(
        get: { Theme.goal(goal.colorIndex).solid },
        set: { goal.colorIndex = GoalColour.custom($0.hexValue) }), supportsOpacity: false)
        .font(GoalColour.customHex(goal.colorIndex) != nil ? Theme.Font.uiStrong : Theme.Font.uiMedium)
        .foregroundStyle(GoalColour.customHex(goal.colorIndex) != nil ? Theme.ink : Theme.muted)
        .fixedSize().padding(.leading, 6)
    }
  }

  private var window: some View {
    let lo = season?.start ?? .distantPast, hi = season?.end ?? .distantFuture
    return HStack(spacing: 6) {
      DatePicker("Start", selection: Binding(get: { goal.startDate ?? lo.clamped(Self.today, hi) }, set: { goal.startDate = $0 }),
                 in: lo...hi, displayedComponents: .date).labelsHidden().datePickerStyle(.field).fixedSize()
      Text("–").foregroundStyle(Theme.muted)
      DatePicker("End", selection: Binding(get: { goal.endDate ?? hi.clamped(lo, hi) }, set: { goal.endDate = $0 }),
                 in: lo...hi, displayedComponents: .date).labelsHidden().datePickerStyle(.field).fixedSize()
    }
  }

  private var obstacles: some View {
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(title: "If–then plans")
      ForEach(Array((goal.obstacles ?? []).enumerated()), id: \.element.id) { i, item in
        IfThenRow(obstacle: Binding(
          get: { (goal.obstacles ?? []).indices.contains(i) ? goal.obstacles![i] : item },
          set: { if (goal.obstacles ?? []).indices.contains(i) { goal.obstacles![i] = $0 } }
        )) { goal.obstacles?.remove(at: i) }
      }
      Button { goal.obstacles = (goal.obstacles ?? []) + [.newPlan()] } label: { Label("Add if–then plan", systemImage: "plus") }
        .buttonStyle(.ds(.ghost, size: .small))
    }
  }

  private var milestones: some View {
    let marks = MilestoneRules.ordered(store.milestones, goal: goal.id).filter { goal.goalKind != .outcome || OutcomeTimeline.isTopic($0) }
    let weights = MilestoneRules.effectiveWeights(marks)
    let total = MilestoneRules.total(marks)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        SectionHeader(title: goal.goalKind.milestoneLabel)
        Spacer()
        if NSPasteboard.general.string(forType: .string)?.contains(where: \.isNewline) == true {
          Button("Paste list") { store.upsert(goal, in: \.goals); _ = MilestonePaste.paste(into: goal, store: store) }
            .buttonStyle(.ds(.ghost, size: .small))
        }
      }
      if !marks.isEmpty && showDetail {
        HStack(spacing: 8) {
          Text("Weights \(Int(total.rounded()))%").font(Theme.Font.number(12, .semibold))
            .foregroundStyle(total > 100.5 ? Theme.bad : Theme.muted)
            .help(total > 100.5 ? "Over 100%" : "Total")
          if total > 100.5 { Image(systemName: "exclamationmark.triangle").font(.system(size: 10)).foregroundStyle(Theme.bad) }
          Spacer()
          Button("Balance") { store.mutate { d in for i in d.milestones.indices where d.milestones[i].goalId == goal.id { d.milestones[i].weight = nil } } }
            .buttonStyle(.ds(.ghost, size: .small))
          // Offline proposal from task estimates; the coach variant plugs in here.
          Button("Suggest") {
            proposal = WeightProposal(goalId: goal.id, weights: MilestoneRules.proposeFromEstimates(marks, tasks: store.tasks), byCoach: false)
          }
          .buttonStyle(.ds(.ghost, size: .small))
          if env.coach.isEnabled && !goal.isPrivate {
            Button { askCoach() } label: { HStack(spacing: 5) { CoachMark(size: 11); Text("Ask Coach") } }
              .help("Draft weights with Coach")
              .buttonStyle(.ds(.secondary, size: .small))
              .disabled(runner.busy || isNew)
          }
        }
      }
      if let coachNote { Text(coachNote).font(Theme.Font.caption).foregroundStyle(Theme.muted) }
      ForEach(marks) { m in milestoneRow(m, weight: weights[m.id] ?? 0) }
      HStack(spacing: 10) {
        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 16)
        TextField(addPrompt, text: $milestone).textFieldStyle(.plain).onSubmit(addMilestone)
      }
      .padding(.vertical, 6)
    }
  }

  private func addMilestone() {
    let title = milestone.trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else { return }
    let order = MilestoneRules.ordered(store.milestones, goal: goal.id).filter { goal.goalKind != .outcome || OutcomeTimeline.isTopic($0) }.count
    store.upsert(goal, in: \.goals)
    var m = Milestone(goalId: goal.id, title: title, order: order)
    if !isNew && GoalKindRules.isDiscovered(goal: goal, now: AppClock.now) { m.discovered = true }
    store.upsert(m, in: \.milestones)
    milestone = ""
  }

  private func milestoneRow(_ m: Milestone, weight: Double) -> some View {
    HStack(spacing: 10) {
      if goal.goalKind == .outcome {
        Text(m.title).font(Theme.Font.ui)
        ConfidenceDots(rated: m.confidence, effective: m.confidence) { GoalKindFlow.rate(m, $0, store: store) }
      } else {
      Toggle(isOn: Binding(get: { m.isDone }, set: { Actions.setMilestone(m, done: $0, store: store) })) {
        HStack(spacing: 6) {
          Text(m.title).font(Theme.Font.ui).strikethrough(m.isDone)
          if m.autoCompleted == true { AutoBadge() }
          if m.discovered == true { GreyPill(text: "Discovered") }
        }
      }
      .toggleStyle(CheckToggleStyle())
      }
      Spacer(minLength: 4)
      if showDetail {
      WeightChip(value: weight, isSet: m.weight != nil, typing: { typedWeights.values[m.id] = $0 }) { v in var c = m; c.weight = v; store.upsert(c, in: \.milestones) }
      DatePicker("Due", selection: Binding(get: { m.dueDate ?? Self.today }, set: { var c = m; c.dueDate = $0; store.upsert(c, in: \.milestones) }),
                 displayedComponents: .date)
        .labelsHidden().datePickerStyle(.field).fixedSize()
      IconButton(m.isPinned ? "pin.fill" : "pin", label: m.isPinned ? "Unpin" : "Pin", size: 24) {
        var c = m; c.isPinned.toggle(); store.upsert(c, in: \.milestones)
      }
      }
    }
    .padding(.vertical, 4)
  }

  /// Coach proposal through the ContextGateway; shown for review, never applied silently.
  private func askCoach() {
    store.upsert(goal, in: \.goals)
    let id = goal.id
    coachNote = nil
    runner.prepare(.suggestMilestoneWeights, env: env, goalID: id) { result in
      guard !result.milestoneWeights.isEmpty else { coachNote = "No suggestions."; return }
      coachNote = nil
      proposal = WeightProposal(goalId: id, weights: result.milestoneWeights, byCoach: true)
    }
  }

  private var donePrompt: String {
    switch goal.goalKind {
    case .standard: "12 videos published"
    case .outcome: "An A in the final"
    case .project: "A working app on my phone"
    case .stretch: "Spoke up in 5 meetings"
    case .keepUp: "Sleep 7–8 hours"
    }
  }

  private var addPrompt: String {
    switch goal.goalKind {
    case .outcome: "Add a topic"
    case .stretch: "Add a step"
    default: "Add a milestone"
    }
  }

  /// Weekly hours drive planning for plain goals and projects; other kinds keep it under More options.
  static func weeklyHoursIsEssential(_ kind: GoalKind) -> Bool { kind == .standard || kind == .project }

  private var hoursAWeek: some View {
    FormRow("Hours a week") {
      TextField("5", value: $goal.weeklyHours, format: .number).frame(width: 60).fieldWell().multilineTextAlignment(.trailing)
        .disabled((goal.weekRhythm?.sessions ?? 0) > 0)
        .help((goal.weekRhythm?.sessions ?? 0) > 0 ? "Set by its sessions" : "")
    }
  }

  /// The one or two rows each kind needs to work.
  @ViewBuilder private var essentialRows: some View {
    switch goal.goalKind {
    case .standard:
      hoursAWeek
    case .outcome:
      FormRow("Target") {
        TextField("80%, 72/90 or A", text: optionalText(\.targetText)).frame(width: 140).fieldWell()
      }
    case .project:
      hoursAWeek
      FormRow("Time budget") {
        HStack(spacing: 6) {
          TextField("40", value: $goal.targetHours, format: .number).frame(width: 60).fieldWell().multilineTextAlignment(.trailing)
          Text("hours").foregroundStyle(Theme.muted)
        }
      }
    case .stretch:
      EmptyView()
    case .keepUp:
      FormRow("Range") {
        HStack(spacing: 6) {
          TextField("min", value: $goal.bandMin, format: .number).frame(width: 60).fieldWell().multilineTextAlignment(.trailing)
          Text("–").foregroundStyle(Theme.muted)
          TextField("max", value: $goal.bandMax, format: .number).frame(width: 60).fieldWell().multilineTextAlignment(.trailing)
          TextField("unit", text: Binding(get: { goal.unit ?? "" }, set: { goal.unit = $0.isEmpty ? nil : $0 })).frame(width: 80).fieldWell()
        }
      }
    }
  }

  /// Optional per-kind rows, under More options.
  @ViewBuilder private var moreKindRows: some View {
    switch goal.goalKind {
    case .outcome:
      FormRow("Expected") {
        TextField("What you expect", text: optionalText(\.prediction)).frame(width: 140).fieldWell()
      }
      FormRow("Result due") {
        HStack(spacing: 6) {
          if let due = goal.resultDue {
            DatePicker("Result due", selection: Binding(get: { due }, set: { goal.resultDue = $0 }), displayedComponents: .date)
              .labelsHidden().datePickerStyle(.field).fixedSize()
            IconButton("xmark", label: "Clear", size: 22) { goal.resultDue = nil }
          } else {
            Button("Set date") { goal.resultDue = AppCalendar.current.date(byAdding: .day, value: 30, to: Self.today) }
              .buttonStyle(.ds(.ghost, size: .small))
          }
        }
      }
    case .stretch:
      FormRow("Attempts a week") {
        TextField("2", value: $goal.targetValue, format: .number).frame(width: 60).fieldWell().multilineTextAlignment(.trailing)
      }
    default:
      EmptyView()
    }
  }

  /// True when an existing goal already uses a field under More options, so it opens showing them.
  private var usesMoreFields: Bool {
    let blank: (String?) -> Bool = { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    return !blank(goal.why ?? goal.notes) || !blank(goal.doneDefinition) || !(goal.obstacles ?? []).isEmpty
      || goal.areaId != nil || goal.startDate != nil || goal.endDate != nil || goal.isPrivate || goal.isSupportArea
      || goal.weekRhythm != nil || goal.priority != .must || goal.prediction != nil || goal.resultDue != nil
      || (goal.goalKind == .standard && goal.measure != .milestones)
      || (goal.goalKind == .stretch && goal.targetValue != nil)
      || (!Self.weeklyHoursIsEssential(goal.goalKind) && goal.weeklyHours != nil)
  }

  private var showDetail: Bool { moreOpen == true }

  /// Outcome exams: pinned, dated milestones (papers, tests, interviews). Each can carry its own result later.
  private var exams: some View {
    let list = OutcomeTimeline.exams(goal: goal.id, milestones: store.milestones)
    return VStack(alignment: .leading, spacing: 8) {
      SectionHeader(title: "Exams")
      ForEach(list) { m in
        HStack(spacing: 10) {
          Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.ink2).frame(width: 16)
          Text(m.title).font(Theme.Font.ui)
          Spacer()
          DatePicker("Date", selection: Binding(get: { m.dueDate ?? AppClock.now }, set: { var c = m; c.dueDate = $0; c.updatedAt = AppClock.now; store.upsert(c, in: \.milestones) }),
                     displayedComponents: [.date, .hourAndMinute])
            .labelsHidden().datePickerStyle(.field).fixedSize()
          IconButton("xmark", label: "Remove", size: 22) {
            var c = m; c.deletedAt = AppClock.now; c.updatedAt = AppClock.now; store.upsert(c, in: \.milestones)
          }
        }
      }
      HStack(spacing: 8) {
        Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint).frame(width: 16)
        TextField("Add an exam", text: $examTitle).textFieldStyle(.plain).onSubmit(addExam)
        DatePicker("Date", selection: $examDate, displayedComponents: [.date, .hourAndMinute]).labelsHidden().datePickerStyle(.field).fixedSize()
        Button("Add", action: addExam).buttonStyle(.ds(.ghost, size: .small)).disabled(examTitle.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
  }

  private func addExam() {
    let title = examTitle.trimmingCharacters(in: .whitespaces)
    guard !title.isEmpty else { return }
    store.upsert(goal, in: \.goals)
    let order = store.milestones.filter { $0.goalId == goal.id }.count
    store.upsert(Milestone(goalId: goal.id, title: title, dueDate: examDate, isPinned: true, order: order), in: \.milestones)
    examTitle = ""
  }

  private func optionalText(_ key: WritableKeyPath<Goal, String?>) -> Binding<String> {
    Binding(get: { goal[keyPath: key] ?? "" }, set: { let v = $0.trimmingCharacters(in: .whitespaces); goal[keyPath: key] = v.isEmpty ? nil : $0 })
  }

  private func labelled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 4) { SectionHeader(title: title); content() }
  }

  private func text(_ key: WritableKeyPath<Goal, String?>, fallback: String = "") -> Binding<String> {
    Binding(get: { goal[keyPath: key] ?? fallback }, set: { goal[keyPath: key] = $0 })
  }

  func cancel() {
    if let before, Self.differs(goal.id, before, store.data) { store.mutate { Self.restore(goal.id, from: before, in: &$0) } }
    dismiss()
  }
  static func differs(_ id: UUID, _ a: AppData, _ b: AppData) -> Bool {
    a.goals.first { $0.id == id } != b.goals.first { $0.id == id } || a.milestones.filter { $0.goalId == id } != b.milestones.filter { $0.goalId == id }
  }
  static func restore(_ id: UUID, from old: AppData, in d: inout AppData) {
    d.goals.removeAll { g in g.id == id && !old.goals.contains { $0.id == id } }
    if let g = old.goals.first(where: { $0.id == id }), let i = d.goals.firstIndex(where: { $0.id == id }) { d.goals[i] = g }
    let marks = Dictionary(old.milestones.filter { $0.goalId == id }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    let toggled = Set(d.milestones.compactMap { m in
      marks[m.id].flatMap { $0.isDone != m.isDone ? m.id : nil }
    })
    d.milestones.removeAll { $0.goalId == id && marks[$0.id] == nil }
    for i in d.milestones.indices { if let m = marks[d.milestones[i].id] { d.milestones[i] = m } }
    // Ticking a milestone can finish its tasks.
    let tasks = Dictionary(old.tasks.filter { $0.goalId == id }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    // Only reverse completion on those milestones. Task details may have synced while the editor was open.
    for i in d.tasks.indices {
      guard let t = tasks[d.tasks[i].id], let mark = t.milestoneId, toggled.contains(mark),
            d.tasks[i].milestoneId == mark, !d.tasks[i].isDeleted, d.tasks[i].isDone != t.isDone else { continue }
      d.tasks[i].completedAt = t.completedAt
      d.tasks[i].status = t.status
    }
  }

  func save() {
    // Half a plan is kept; an empty row isn't.
    goal.obstacles = goal.obstacles?.filter { !($0.obstacle + $0.plan).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    store.upsert(goal, in: \.goals)
    // Still in their fields, without Return.
    if goal.goalKind != .keepUp { addMilestone() }
    if goal.goalKind == .outcome { addExam() }
    for (id, weight) in typedWeights.values {
      if var m = store.milestones.first(where: { $0.id == id }), m.weight != weight { m.weight = weight; store.upsert(m, in: \.milestones) }
    }
    // Settings › Coach › Private keeps its own list. Turned off here, it is off there too.
    if !goal.isPrivate, store.settings.ai.privateGoalIds.contains(goal.id) { store.updateSettings { $0.ai.privateGoalIds.remove(goal.id) } }
    dismiss()
  }
}

private extension Date {
  func clamped(_ lo: Date, _ hi: Date) -> Date { min(max(self, lo), hi) }
}

/// Small "Auto" badge for auto-completed milestones.
struct AutoBadge: View {
  var body: some View {
    Text("Auto").font(.system(size: 9.5, weight: .bold)).tracking(0.3).foregroundStyle(Theme.muted)
      .padding(.horizontal, 5).frame(height: 16)
      .background(Theme.surface2, in: Capsule())
      .help("Completed when its tasks were done")
  }
}

/// Editable "25%" chip. Unset weights show the shared value in a muted style; clearing the field unsets it.
struct WeightChip: View {
  let value: Double
  let isSet: Bool
  /// What the field holds while it is being typed; nil once it is saved or left.
  var typing: (Double??) -> Void = { _ in }
  let commit: (Double?) -> Void
  @State private var editing = false
  @State private var draft = ""
  var body: some View {
    Group {
      if editing {
        TextField("", text: $draft).textFieldStyle(.plain).frame(width: 34).multilineTextAlignment(.trailing)
          .onSubmit { finish() }
          .onExitCommand { editing = false; typing(nil) }
          .onChange(of: draft) { typing(.some(typed)) }
      } else {
        Button { draft = isSet ? "\(Int(value.rounded()))" : ""; editing = true } label: {
          Text("\(Int(value.rounded()))%").monospacedDigit()
        }
        .buttonStyle(.plain).pointerStyle(.link)
      }
    }
    .font(.system(size: 11.5, weight: .semibold))
    .foregroundStyle(isSet ? Theme.ink : Theme.muted)
    .padding(.horizontal, 7).frame(height: 22)
    .background(isSet ? Theme.surface3 : Theme.surface2, in: Capsule())
    .accessibilityLabel("Weight \(Int(value.rounded())) percent")
  }
  private var typed: Double? {
    Amount.typed(draft.trimmingCharacters(in: CharacterSet(charactersIn: " %"))).map { min(100, max(0, $0)) }
  }
  private func finish() {
    commit(typed)
    typing(nil)
    editing = false
  }
}

/// How a goal's weekly hours are split, under More options.
struct WeekRhythmRows: View {
  @EnvironmentObject private var store: DataStore
  @Binding var goal: Goal

  private var rhythm: WeekRhythm { goal.weekRhythm ?? WeekRhythm() }

  /// Sessions decide the hours, so the two never disagree.
  private func setRhythm(_ change: (inout WeekRhythm) -> Void) {
    var r = rhythm
    change(&r)
    goal.weekRhythm = r.sessions == 0 && r.time == nil ? nil : r
    if r.sessions > 0 { goal.weeklyHours = Double(r.sessions * r.minutes) / 60 }
  }

  var body: some View {
    FormRow("Sessions") {
      HStack(spacing: 6) {
        Picker("Sessions", selection: Binding(get: { rhythm.sessions }, set: { n in setRhythm { $0.sessions = n } })) {
          Text("Flexible").tag(0)
          ForEach(1...7, id: \.self) { n in Text("\(n) a week").tag(n) }
        }.dsMenu()
        if rhythm.sessions > 0 {
          let lengths = Set([15, 20, 30, 40, 45, 50, 60, 75, 90, 120, 150, 180]).union([rhythm.minutes]).sorted()
          Picker("Length", selection: Binding(get: { rhythm.minutes }, set: { n in setRhythm { $0.minutes = n } })) {
            ForEach(lengths, id: \.self) { n in Text(TimeFormat.duration(minutes: n)).tag(n) }
          }.dsMenu()
        }
      }
    }
    if rhythm.sessions > 0 {
      let note = WeekRhythm.daysNote(sessions: rhythm.sessions, picked: rhythm.days ?? [], workDays: store.settings.planner.workDays)
      FormRow("Days") {
        VStack(alignment: .trailing, spacing: 6) {
        HStack(spacing: 4) {
          ForEach(0..<7, id: \.self) { i in
            let day = (AppCalendar.current.firstWeekday - 1 + i) % 7 + 1
            let on = rhythm.days?.contains(day) ?? false
            Button(AppCalendar.current.veryShortWeekdaySymbols[day - 1]) {
              setRhythm { r in
                var days = r.days ?? []
                if !days.insert(day).inserted { days.remove(day) }
                r.days = days.isEmpty ? nil : days
              }
            }
            .buttonStyle(.ds(on ? .primary : .secondary, size: .small))
            .accessibilityLabel(AppCalendar.current.weekdaySymbols[day - 1])
            .accessibilityAddTraits(on ? .isSelected : [])
          }
        }
        Text(note.text).font(Theme.Font.caption).foregroundStyle(note.short ? Theme.warn : Theme.muted)
        }.padding(.vertical, 6)
      }
    }
    FormRow("Time of day") {
      Picker("Time of day", selection: Binding(get: { rhythm.time }, set: { t in setRhythm { $0.time = t } })) {
        Text("Any").tag(String?.none)
        ForEach(FirstWeekPlanner.Timing.allCases, id: \.self) { Text($0.rawValue).tag(String?.some($0.rawValue)) }
      }.dsMenu()
    }
  }
}
