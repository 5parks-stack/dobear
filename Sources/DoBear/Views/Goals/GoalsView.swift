import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

@MainActor struct GoalProgress {
  let fraction: Double, expected: Double
  let status: GoalStatus
  let trajectory: Trajectory
  /// Includes the pace qualifier ("Behind · catching up").
  var label: String { trajectory.label }
  var tone: Tone { GoalMetrics.tone(trajectory) }
  var color: Color { tone.solid }
  init(goal: Goal, env: AppEnvironment) {
    let progress = GoalMetrics.trajectory(goal, env: env)
    trajectory = progress
    fraction = progress.progressFraction
    expected = progress.expectedFraction
    status = progress.status
  }
}

/// Goals tab: the season overview, or one goal's full page in the same area (‹ Goals, Esc or ⌘[ go back).
struct GoalsView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State var draft: Goal?
  @State var openGoal: UUID?
  @State var seasonEditor = false
  @State private var editingSeason: Season?
  @State var seasonMenu = false
  /// Table minimum (about 600 pt) plus the 20 pt gap and the 320 pt side column.
  static let sideBySideWidth: CGFloat = 940

  var body: some View {
    ZStack {
      if let id = openGoal, let goal = store.goal(id), !goal.isDeleted {
        GoalDetailView(goalId: id) { close() }
          .id(id)
          .transition(.opacity.combined(with: .offset(x: 18)))
      } else {
        overview.transition(.opacity)
      }
    }
    // The Goals tab draws white cards on the grey canvas (option A), not the flat single pane.
    .background(Theme.surface)
    .onAppear { openSelected() }
    .onChange(of: env.selectedGoal) { openSelected() }
    .onReceive(NotificationCenter.default.publisher(for: .doBearGoalsHome)) { _ in withAnimation(DS.animation(Theme.Motion.spring)) { openGoal = nil } }
    .sheet(item: $draft) { GoalEditor(goal: $0) }
    .sheet(item: $editingSeason) { SeasonEditor(season: $0) }
    .sheet(isPresented: $seasonEditor) { SeasonEditor() }
  }

  private var overview: some View {
    let season = env.displayedSeason
    let inSeason = store.goals.filter { $0.seasonId == season?.id && !$0.archived }
    let goals = inSeason.filter { !$0.isSupportArea }
    let support = inSeason.filter(\.isSupportArea)
    // GeometryReader reports the width the window offers (never the content's), so a narrow window stacks the
    // side cards instead of letting the page grow past the window.
    return GeometryReader { geo in
      let columnWidth = min(geo.size.width, Theme.Layout.pageMaxWidth) - 2 * Theme.Layout.pageGutter
      ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        header(season)
        // Narrow column (the minimum window with the sidebar shown): the side cards move under the table instead
        // of pushing the page wider than the window.
        let stacked = columnWidth < Self.sideBySideWidth
        let main = VStack(alignment: .leading, spacing: 20) {
          GoalsTableCard(goals: goals, open: { open($0) }, add: { draft = Goal(seasonId: season?.id, title: "") })
          if !support.isEmpty { supportCard(support) }
        }
        let side = VStack(alignment: .leading, spacing: 14) {
          if let season { ManifestoPreview(season: season) }
          ComingUpCard(goals: goals) { open($0) }
          ritualsCard
        }
        if stacked {
          VStack(alignment: .leading, spacing: 20) { main; side }
        } else {
          HStack(alignment: .top, spacing: 20) {
            main.frame(maxWidth: .infinity)
            side.frame(width: 320)
          }
        }
        let archived = store.data.goals.filter { $0.seasonId == season?.id && $0.archived && !$0.isDeleted }
        if !archived.isEmpty {
          ArchivedChips(items: archived.map { .init(id: $0.id, title: $0.title, dot: Theme.goal($0.colorIndex).solid) }) { id in
            guard var g = archived.first(where: { $0.id == id }) else { return }
            g.archived = false
            g.updatedAt = Date()
            store.upsert(g, in: \.goals)
          }
        }
      }
      .pageColumn()
      }
    }
  }

  private func header(_ season: Season?) -> some View {
    HStack(alignment: .center, spacing: 10) {
      VStack(alignment: .leading, spacing: 2) {
        Button { seasonMenu = true } label: {
          HStack(spacing: 6) {
            Text(season?.title ?? "Goals").font(Theme.Font.page).tracking(-0.4).foregroundStyle(Theme.ink)
            Image(systemName: "chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
          }
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .popover(isPresented: $seasonMenu, arrowEdge: .bottom) { seasonPicker }
        if let s = season {
          Text(
            TimeFormat.dateRange(s.start, s.lastDay) + " · " + s.weekLabel
          )
          .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
        }
      }
      Spacer()
      Button("New season") { seasonEditor = true }.buttonStyle(.ds(.ghost))
      Button {
        draft = Goal(seasonId: season?.id, title: "")
      } label: {
        Label("Add goal", systemImage: "plus")
      }
      .buttonStyle(.ds(.secondary))
    }
    .frame(minHeight: Theme.Layout.headerHeight)
  }

  private var seasonPicker: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(store.data.seasons.filter { !$0.isDeleted }.sorted { $0.start > $1.start }) { season in
        Button {
          env.selectedSeasonID = season.id
          seasonMenu = false
        } label: {
          HStack {
            Text(season.title).font(Theme.Font.ui)
            Spacer()
            if season.id == env.displayedSeason?.id {
              Image(systemName: "checkmark").font(Theme.Font.check)
            }
          }
          .padding(.horizontal, 8).frame(height: 28)
        }
        .buttonStyle(RowButtonStyle(radius: 6))
      }
      if let current = env.displayedSeason {
        Divider()
        Button("Edit season") {
          seasonMenu = false
          editingSeason = current
        }.buttonStyle(.ds(.ghost))
      }
    }
    .padding(8).frame(width: 220).doBearAppearance()
  }

  private func supportCard(_ goals: [Goal]) -> some View {
    return Card(padding: 20) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Support areas").font(.system(size: 15, weight: .semibold)).padding(.bottom, 6)
        ForEach(Array(goals.enumerated()), id: \.element.id) { index, goal in
          Button { draft = goal } label: {
            HStack(spacing: 10) {
              GoalDot(goal: goal)
              Text(goal.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(1)
              Spacer(minLength: 8)
              Text(SupportHours.label(GoalMetrics.trajectory(goal, env: env).doneHours))
                .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
            }
            .padding(.vertical, 8).padding(.horizontal, 4)
            .contentShape(Rectangle())
          }
          .buttonStyle(RowButtonStyle(radius: 8))
          .overlay(alignment: .bottom) { if index < goals.count - 1 { Hairline() } }
        }
      }
    }
  }

  /// Weekly review and Season recap, two rows in one card.
  private var ritualsCard: some View {
    VStack(spacing: 0) {
      ritualRow(title: "Weekly review", detail: env.weeklyReviewDue ? "Due now" : nil) { env.sheet = .weekly }
      Hairline().padding(.horizontal, 14)
      ritualRow(title: "Season recap", detail: env.seasonEnded ? "Season ended" : nil) { env.sheet = .recap }
    }
    .padding(.vertical, 4)
    .surface()
  }

  private func ritualRow(title: String, detail: String?, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
          if let detail { Text(detail).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1) }
        }
        Spacer()
        Image(systemName: "chevron.right").font(Theme.Font.chevron).foregroundStyle(Theme.faint)
      }
      .padding(.horizontal, 14).padding(.vertical, 11)
      .contentShape(Rectangle())
    }
    .buttonStyle(RowButtonStyle(radius: 10))
    .padding(.horizontal, 4)
  }

  func open(_ id: UUID) {
    withAnimation(DS.animation(Theme.Motion.spring)) { openGoal = id }
  }

  func close() {
    withAnimation(DS.animation(Theme.Motion.spring)) { openGoal = nil }
  }

  func openSelected() {
    if let g = store.goal(env.selectedGoal) {
      env.selectedGoal = nil
      if openGoal == nil { openGoal = g.id } else { open(g.id) }
    }
  }
}

/// "Core goals · N": goal chip, name and pace | status | progress, as a table (option A).
struct GoalsTableCard: View {
  let goals: [Goal]
  let open: (UUID) -> Void
  let add: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore

  /// The purpose all core goals share (for example "For a promotion"), when short.
  private var sharedPurpose: String? {
    let whys = Set(goals.map { $0.whyText.trimmingCharacters(in: .whitespacesAndNewlines) })
    guard whys.count == 1, let w = whys.first, !w.isEmpty, w.count <= 32, !w.contains("\n") else { return nil }
    return w
  }

  var body: some View {
    Card(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          (Text("Core goals").foregroundStyle(Theme.ink) + Text(" · \(goals.count)").foregroundStyle(Theme.muted))
            .font(.system(size: 17, weight: .semibold))
          if let p = sharedPurpose { GreyPill(text: p) }
          Spacer()
        }
        .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 12)
        if goals.isEmpty {
          EmptyState(symbol: "target", title: "No goals this season", mascot: true) {
            Button("Add goal", action: add).buttonStyle(.ds(.secondary))
          }
          .padding(.bottom, 20)
        } else {
          columns(Text("Goal"), Text("Status"), Text("Progress"))
            .font(Theme.Font.caption).foregroundStyle(Theme.muted)
            .padding(.horizontal, 20).padding(.bottom, 8)
          Hairline().padding(.horizontal, 20)
          ForEach(Array(goals.enumerated()), id: \.element.id) { index, goal in
            Button { open(goal.id) } label: { row(goal) }
              .buttonStyle(RowButtonStyle(radius: 10, hoverFill: Theme.hover, pressScale: 0.997))
              .padding(.horizontal, 8)
              .overlay(alignment: .bottom) { if index < goals.count - 1 { Hairline().padding(.horizontal, 20) } }
              .dsReveal(index)
          }
          Spacer().frame(height: 8)
        }
      }
    }
  }

  private func columns<A: View, B: View, C: View>(_ a: A, _ b: B, _ c: C) -> some View {
    HStack(alignment: .center, spacing: 16) {
      a.frame(minWidth: 200, maxWidth: .infinity, alignment: .leading)
      b.frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)
      c.frame(width: 170, alignment: .leading)
    }
  }

  private func row(_ goal: Goal) -> some View {
    let t = GoalMetrics.trajectory(goal, env: env)
    let palette = Theme.goal(goal.colorIndex)
    let marks = MilestoneRules.ordered(store.milestones, goal: goal.id)
    let next = GoalPage.nextMilestone(marks)
    return columns(
      HStack(spacing: 12) {
        GoalIconChip(goal: goal, size: 34)
        VStack(alignment: .leading, spacing: 5) {
          HStack(spacing: 5) {
            Text(goal.title).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink).lineLimit(2)
            if goal.isPrivate { Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(Theme.faint) }
          }
          GoalPaceChip(t: t)
        }
      },
      Text(TimeFormat.unbroken(t.headline ?? next.map(GoalPage.milestoneTitle) ?? metaFallback(goal)))
        .font(Theme.Font.ui).foregroundStyle(next == nil && t.headline == nil ? Theme.muted : Theme.ink2).lineLimit(2),
      VStack(alignment: .leading, spacing: 7) {
        HStack(alignment: .firstTextBaseline) {
          Text(Percent.text(t.progressFraction))
            .font(Theme.Font.number(13, .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          Text(SupportHours.label(t.doneHours)).font(Theme.Font.number(11.5, .regular)).foregroundStyle(Theme.faint)
        }
        ProgressTrack(value: t.progressFraction, color: palette.solid, height: 5, track: Theme.surface3)
      }
    )
    .padding(.horizontal, 12).padding(.vertical, 14)
    .contentShape(Rectangle())
  }

  private func metaFallback(_ goal: Goal) -> String {
    switch goal.measure {
    case .count: return "\(Amount.text(goal.progressValue)) of \(Amount.text(goal.targetValue ?? 0))" + (goal.unit.map { " " + $0 } ?? "")
    case .hours: return TimeFormat.duration(hours: GoalMetrics.trajectory(goal, env: env).totalHours) + " of " + TimeFormat.duration(hours: goal.targetHours ?? 0)
    case .milestones: return goal.isCompleted ? "Done" : "No milestones"
    }
  }
}

/// The next dated milestones across goals, exams first, with a countdown. A row opens its goal's page.
struct ComingUpCard: View {
  let goals: [Goal]
  let open: (UUID) -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    let now = AppClock.now
    let items = GoalPage.comingUp(goals: goals, milestones: store.milestones, now: now, limit: 4, calendar: env.calendar)
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 0) {
        Text("Coming up").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.ink)
          .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 6)
        ForEach(Array(items.enumerated()), id: \.element.id) { index, m in
          if let goal = store.goal(m.goalId) {
            Button { open(goal.id) } label: {
              HStack(spacing: 11) {
                GoalDot(goal: goal)
                VStack(alignment: .leading, spacing: 2) {
                  HStack(spacing: 4) {
                    if m.isPinned { Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.faint) }
                    Text(GoalPage.milestoneTitle(m)).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
                  }
                  Text(goal.title).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 6)
                if let due = m.dueDate {
                  let soon = GoalPage.daysUntil(due, from: now, calendar: env.calendar) <= 1
                  VStack(alignment: .trailing, spacing: 2) {
                    Text(goalShortDay(due))
                      .font(Theme.Font.number(12, .medium)).foregroundStyle(Theme.ink2)
                    Text(GoalPage.countdown(to: due, from: now, calendar: env.calendar))
                      .font(Theme.Font.number(11.5, soon ? .semibold : .regular))
                      .foregroundStyle(soon ? Theme.warnText : Theme.muted)
                  }
                  .fixedSize()
                }
              }
              .padding(.horizontal, 10).padding(.vertical, 9)
              .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle(radius: 10))
            .padding(.horizontal, 8)
            .overlay(alignment: .bottom) { if index < items.count - 1 { Hairline().padding(.horizontal, 18) } }
          }
        }
        Spacer().frame(height: 8)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .surface()
    }
  }
}

/// The Goals-tab manifesto card (`ManifestoCard`): the lead sentence, the signature and Read.
struct ManifestoPreview: View {
  let season: Season
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    ManifestoCard(manifesto: ManifestoWriter.resolved(season.manifesto, data: store.data, seasonID: season.id)) {
      env.sheet = .manifesto
    }
  }
}

// MARK: - Goal editor (GoalEditor.swift)

struct SeasonEditor: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @Environment(\.dismiss) var dismiss
  @State var name = ""
  @State var start = AppClock.now
  @State var weeks = 12
  let season: Season?
  @State private var moveWork = true

  init(season: Season? = nil, name: String = "", start: Date = AppClock.now) {
    self.season = season
    _name = State(initialValue: season?.title ?? name)
    _start = State(initialValue: season?.start ?? start)
    _weeks = State(initialValue: max(1, (season?.totalDays ?? 84) / 7))
  }

  private var first: Date { AppCalendar.current.startOfDay(for: start) }
  private var end: Date {
    let days = season.map { weeks == max(1, $0.totalDays / 7) ? $0.totalDays : weeks * 7 } ?? weeks * 7
    return AppCalendar.current.date(byAdding: .day, value: days, to: first) ?? first
  }
  private var available: Bool {
    Season.available(start: first, end: end, except: season?.id, in: store.data.seasons)
  }
  /// Goals of the previous season to bring along (keep-up and running projects start ticked).
  @State private var bring: Set<UUID> = []
  @State private var seededFrom: UUID?
  @State private var notDoing = ""

  private var previous: Season? {
    SeasonCarryOver.previousSeason(before: AppCalendar.current.startOfDay(for: start), seasons: store.data.seasons)
  }
  private var candidates: [SeasonCarryOver.Candidate] {
    SeasonCarryOver.candidates(from: previous?.id, goals: store.data.goals)
  }

  var body: some View {
    SheetChrome(title: season == nil ? "New season" : "Edit season", width: 420, close: { dismiss() }, draft: true) {
      VStack(spacing: 0) {
        TextField("Season name", text: $name).fieldWell(height: 34).padding(.bottom, 8)
        FormRow("Starts") {
          DatePicker("Starts", selection: $start, displayedComponents: .date).labelsHidden().datePickerStyle(.field)
            .fixedSize()
        }
        FormRow("Length", divider: candidates.isEmpty ? false : true) {
          ValueStepper(
            text: weeks == 1 ? "1 week" : "\(weeks) weeks", atMin: weeks <= 1, atMax: weeks >= 104, decrement: { weeks = max(1, weeks - 1) }, increment: { weeks = min(104, weeks + 1) })
        }
        if !available {
          Text("Choose dates clear of other seasons.").foregroundStyle(Theme.muted)
        }
        if let season, first != season.start {
          FormRow("Move booked work too") {
            Toggle("Move booked work too", isOn: $moveWork).labelsHidden().toggleStyle(.switch)
          }
          Text("Moves future bookings and flexible due dates. Pinned work, exams and fixed deadlines stay.")
            .font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
        if season == nil && !candidates.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Bring goals")
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                ForEach(candidates) { c in
                  Toggle(isOn: Binding(
                    get: { bring.contains(c.id) },
                    set: { if $0 { bring.insert(c.id) } else { bring.remove(c.id) } })
                  ) {
                    HStack(spacing: 8) {
                      GoalDot(goal: c.goal)
                      Text(c.goal.title).font(Theme.Font.ui).lineLimit(2).help(c.goal.title)
                      Spacer(minLength: 4)
                      Text(c.goal.goalKind.displayName).font(Theme.Font.caption).foregroundStyle(Theme.muted)
                    }
                  }
                  .toggleStyle(CheckToggleStyle())
                  .padding(.vertical, 6)
                }
              }
            }
            .frame(maxHeight: 200)
          }
          .padding(.top, 10)
        }
        if season == nil { MoreOptions { NotDoingField(text: $notDoing) }.padding(.top, 14) }
      }
      .onAppear(perform: seed)
      .onChange(of: previous?.id) { seed() }
    } footer: {
      Button("Cancel") { dismiss() }.buttonStyle(.ds(.secondary))
      Button(season == nil ? "Create season" : "Save") {
        if let season {
          var change = ChangeSet(source: .user, title: "Edit season", ops: [])
          change.edits = [season.edit(start: first, end: end, name: name, moveWork: moveWork)]
          if env.accept(change) { dismiss() }
          return
        }
        let cal = AppCalendar.current
        var season = Season(
          title: name, start: cal.startOfDay(for: start),
          end: cal.date(byAdding: .day, value: weeks * 7, to: cal.startOfDay(for: start))!)
        let limits = Season.limits(from: notDoing)
        if !limits.isEmpty { season.notDoing = limits }
        let moving = bring.intersection(candidates.map(\.id))
        // One undo step: the season and the goals brought into it.
        store.mutate { d in
          d.seasons.append(season)
          SeasonCarryOver.apply(moving, to: season, in: &d, now: AppClock.now)
        }
        env.selectedSeasonID = season.id
        dismiss()
      }
      .buttonStyle(.ds(.primary))
      .keyboardShortcut(.defaultAction)
      .disabled(!available || name.trimmingCharacters(in: .whitespaces).isEmpty)
    }
  }

  /// Ticks the default goals once per previous season (so a changed start date re-seeds, but own choices stay).
  private func seed() {
    guard seededFrom != previous?.id || seededFrom == nil else { return }
    seededFrom = previous?.id
    bring = Set(candidates.filter(\.preselected).map(\.id))
  }
}


extension Notification.Name {
  /// Posted when the sidebar Goals row is clicked while Goals is already showing.
  static let doBearGoalsHome = Notification.Name("DoBearGoalsHome")
}
