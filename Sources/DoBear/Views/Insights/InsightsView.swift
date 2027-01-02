import Charts
import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

struct InsightsView: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var hoursGoal: UUID?
  @State private var timeMode: TimeMode = .goals

  /// The Time card's toggle (bug 10: Hours and Areas merged into one card).
  enum TimeMode: String, CaseIterable { case goals = "Goals", areas = "Areas" }

  private var cal: Calendar { env.calendar }

  var body: some View {
    let week = cal.dateInterval(of: .weekOfYear, for: env.selectedDate)!
    let historyStart = cal.date(byAdding: .weekOfYear, value: -7, to: week.start)!
    let now = AppClock.now
    let weeks = (0..<8).map { cal.dateInterval(of: .weekOfYear, for: cal.date(byAdding: .weekOfYear, value: $0, to: historyStart)!)! }
    let sessions = store.sessions.filter { $0.start >= week.start && $0.start < week.end && $0.end != nil && $0.credited != true }
    let goals = store.goals.filter { ($0.seasonId == env.displayedSeason?.id || env.displayedSeason == nil) && !$0.isSupportArea }
    let comparison = InsightPlanComparison(goals: goals, tasks: store.tasks, blocks: store.blocks,
                                           sessions: store.sessions, weeks: weeks, now: now)
    let focused = TimeCredit.focusHours(store.sessions, in: week)
    let scores = sessions.compactMap { $0.score?.score }
    let planned = Figures.plannedHours(store.blocks, in: week)
    let completed = WeeklyReview.completion(store.blocks, in: week, now: now)
    let streak = InsightStats.focusStreak(sessions: store.sessions.filter { $0.credited != true }, today: now, calendar: cal)

    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        PageHeader("Insights") {
          HStack(spacing: 2) {
            IconButton("chevron.left", label: "Previous week", size: 24, weight: .semibold) { shift(-7) }
            Text(
              TimeFormat.dateRange(week.start, week.end.addingTimeInterval(-1))
            )
            .font(Theme.Font.number(13, .medium)).frame(minWidth: 120)
            IconButton("chevron.right", label: "Next week", size: 24, weight: .semibold) { shift(7) }
          }
        }
        if let pending = store.data.interruptedSessions, !pending.isEmpty {
          Button("\(pending.count) unfinished focus session\(pending.count == 1 ? "" : "s")") { env.reviewingInterrupted = true }
        }
        if let gap = comparison.largest {
          lead(gap, current: now < week.end)
        }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .topLeading), count: Defaults.showFocusScore ? 4 : 3), spacing: 12) {
          StatTile(value: TimeFormat.duration(minutes: Int((focused * 60).rounded())), label: "Focus time",
                   note: streak.best == 0 ? nil : "\(streak.current) day\(streak.current == 1 ? "" : "s") in a row, best \(streak.best)")
          StatTile(value: TimeFormat.duration(minutes: Int((planned * 60).rounded())), label: now < week.end ? "Planned, whole week" : "Planned")
          StatTile(value: completed.fraction.map(Percent.text) ?? "–", label: "Completion",
                   note: completed.detail(soFar: now < week.end))
          if Defaults.showFocusScore { StatTile(value: scores.isEmpty ? "–" : "\(scores.reduce(0, +) / scores.count)", label: "Focus score",
                   note: "\(scores.count) scored sessions") }
        }
        .padding(.vertical, 4)
        .dsReveal(0)
        Hairline()

        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Text("Weekly trends").font(Theme.Font.heading).foregroundStyle(Theme.ink)
            Spacer()
            SegmentedPills(values: TimeMode.allCases, selection: $timeMode, size: .small) { $0.rawValue }
          }
          if timeMode == .goals {
            plannedVsActual(goals: goals, values: comparison.rows)
          } else {
            InsightsAreasSection()
          }
        }
        .dsReveal(1)

        Hairline()
        if !goals.isEmpty, env.displayedSeason != nil {
          section("Goal progress", trailing: { ShareClimbButton() }) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36, alignment: .top), count: min(2, goals.count)), spacing: 20) {
              ForEach(goals) { goal in TrajectoryCard(goal: goal, rows: comparison.rows.filter { $0.goalId == goal.id }) }
            }
          }
          .dsReveal(2)
        }

        MilestonesShelf()
        section("Focus by time of day", trailing: { ShareClockButton() }) {
          heatmap(since: historyStart, until: week.end)
        }
        .dsReveal(3)

        InsightsEnergySection().dsReveal(4)

        section("Your week") {
          ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
              completion(since: historyStart, until: week.end).frame(minWidth: 320)
              hotspots(week: week).frame(width: 340)
            }
            VStack(alignment: .leading, spacing: 16) {
              completion(since: historyStart, until: week.end)
              hotspots(week: week)
            }
          }
        }
        .dsReveal(5)

        Hairline()
        InsightsChartsSection(goals: goals, weeks: comparison.rows).dsReveal(6)
      }
      .pageColumn()
    }.background(Theme.surface)
    // Content is laid out in the space the sidebar leaves; nothing may be wider than the viewport.
    .frame(maxWidth: .infinity)
    .clipped()
  }

  // MARK: Hours

  private func lead(_ gap: InsightPlanComparison.Gap, current: Bool) -> some View {
    let amount = TimeFormat.duration(minutes: abs(gap.difference))
    let direction = gap.difference < 0 ? "under plan" : "over plan"
    return HStack(spacing: 12) {
      GoalDot(goal: gap.goal)
      VStack(alignment: .leading, spacing: 4) {
        Text("\(gap.goal.title): \(amount) \(direction)")
          .font(Theme.Font.heading).foregroundStyle(Theme.ink).lineLimit(2)
        Text("\(TimeFormat.duration(minutes: gap.creditedMinutes)) done, \(TimeFormat.duration(minutes: gap.plannedMinutes)) planned\(current ? " up to now" : "")")
          .font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
      Spacer(minLength: 0)
      if current && gap.difference < 0 {
        Button("Plan week") { env.planWeek() }.buttonStyle(.ds(.secondary, size: .small))
      }
    }
    .padding(16).background(Theme.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    .contentShape(Rectangle()).onTapGesture { Workspace.shared.detail = .goal(gap.goal.id) }
  }

  private func plannedVsActual(goals: [Goal], values: [InsightStats.GoalWeek]) -> some View {
    let filter = goals.first { $0.id == hoursGoal }?.id
    let rows = values.filter { filter == nil || $0.goalId == filter }
    let color = hoursGoal.flatMap { id in goals.first { $0.id == id } }.map { Theme.goal($0.colorIndex).solid } ?? Theme.ink
    let hasTime = rows.contains { $0.plannedHours > 0 || $0.actualHours > 0 }
    return ChartCard(title: "Planned and done, last 8 weeks") {
      // Wrapping chip row: any number of goals, any title length, never wider than the card.
      if !goals.isEmpty {
        FlowLayout(spacing: 6, lineSpacing: 6) {
          goalChip("All goals", id: nil, selected: filter == nil)
          ForEach(goals) { goalChip($0.title, id: $0.id, selected: filter == $0.id) }
        }
      }
      if hasTime {
        WeeklyCurve(rows: rows, color: color)
      } else {
        Text(goals.isEmpty ? "No active goals to show." : values.isEmpty ? "This period hasn’t started." : "Nothing planned or done yet.")
          .font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
    } legend: {
      EmptyView()
    }
  }

  private func goalChip(_ title: String, id: UUID?, selected on: Bool) -> some View {
    return Button { withAnimation(DS.animation(Theme.Motion.snappy)) { hoursGoal = id } } label: {
      Chip(text: title, symbol: nil, style: on ? .selected : .outlined).lineLimit(1).frame(maxWidth: 220)
    }
    .buttonStyle(RowButtonStyle(radius: 12))
    .accessibilityAddTraits(on ? .isSelected : [])
  }

  // MARK: Focus quality

  private func heatmap(since: Date, until: Date) -> some View {
    let cells = InsightCharts.focusHours(sessions: store.sessions, span: DateInterval(start: since, end: max(since, until)), calendar: cal)
    let first = (cells.map(\.hour).min() ?? 6) < 6 ? 0 : 6   // work before six in the morning widens the chart
    let maxMinutes = max(1, cells.map(\.minutes).max() ?? 1)
    let names = (0..<7).map { cal.veryShortWeekdaySymbols[(($0 + cal.firstWeekday - 1) % 7)] }
    let best = InsightStats.bestWindow(cells)
    return ChartCard(title: "Focus minutes") {
      Chart(cells) { c in
        RectangleMark(xStart: .value("Hour", c.hour), xEnd: .value("Hour", c.hour + 1),
                      yStart: .value("Day", c.weekday), yEnd: .value("Day", c.weekday + 1))
          .foregroundStyle(scoreColor(c.score).opacity(0.25 + 0.75 * c.minutes / maxMinutes))
          .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
      }
      .chartXScale(domain: first...24)
      .chartYScale(domain: 0...7)
      .chartYAxis {
        AxisMarks(values: Array(0..<7)) { v in
          AxisValueLabel(centered: true) { if let i = v.as(Int.self) { Text(names[i]) } }
            .font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
      }
      .chartXAxis {
        AxisMarks(values: Array(stride(from: first, to: 24, by: 3))) { value in
          AxisValueLabel { if let h = value.as(Int.self) { Text(hourLabel(h)) } }
            .font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
      }
      .chartPlotStyle { $0.background(Theme.surface2.opacity(0.5)) }
      .frame(height: 190)
      HStack {
        if Defaults.showFocusScore, let best {
          Text("You focus best \(TimeFormat.hourRange(best.startHour, best.startHour + 2)).")
            .font(Theme.Font.body).foregroundStyle(Theme.muted)
        } else {
          Text("Focus minutes by weekday and hour").font(Theme.Font.body).foregroundStyle(Theme.muted)
        }
      }
    } legend: {
      if Defaults.showFocusScore { LegendDot(color: Theme.ok, label: "High score")
      LegendDot(color: Theme.warn, label: "Mixed")
      LegendDot(color: Theme.planned, label: "Unscored") }
    }
  }

  // MARK: Follow-through

  private func completion(since: Date, until: Date) -> some View {
    let rates = InsightStats.completionByWeekday(blocks: store.blocks, since: since, now: min(until, AppClock.now), calendar: cal)
    let names = (0..<7).map { cal.shortWeekdaySymbols[(($0 + cal.firstWeekday - 1) % 7)] }
    let weakest = rates.filter { $0.total >= 2 }.min { $0.rate < $1.rate }
    return ChartCard(title: "Completion by weekday") {
      Chart(rates) { r in
        BarMark(x: .value("Day", names[r.weekday]), y: .value("Rate", r.rate * 100), width: .fixed(26))
          .foregroundStyle(r.weekday == weakest?.weekday ? Theme.warn : Theme.ink)
          .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
          .annotation(position: .top) {
            if r.total > 0 { Text("\(r.done)/\(r.total)").font(Theme.Font.number(10, .regular)).foregroundStyle(Theme.faint) }
          }
      }
      .chartYScale(domain: 0...110)
      .chartYAxis { quietAxis() }
      .chartXAxis { AxisMarks { _ in AxisValueLabel().font(Theme.Font.caption).foregroundStyle(Theme.faint) } }
      .frame(height: 170)
      if let weakest, weakest.rate < 0.7 {
        Text("You finish least on \(cal.weekdaySymbols[(weakest.weekday + cal.firstWeekday - 1) % 7])s (\(Percent.text(weakest.rate))).")
          .font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
    } legend: { EmptyView() }
  }

  private func hotspots(week: DateInterval) -> some View {
    let hot = InsightStats.hotspots(blocks: store.blocks.filter { $0.start < week.end }, since: cal.date(byAdding: .weekOfYear, value: -4, to: week.start)!)
    return ChartCard(title: "Moved most") {
      VStack(spacing: 10) {
        if hot.isEmpty {
          HStack { Text("Nothing moved more than once.").font(Theme.Font.body).foregroundStyle(Theme.muted); Spacer() }
        }
        ForEach(hot.prefix(5)) { b in
          HStack(spacing: 8) {
            GoalDot(color: store.goal(b.goalId).map { Theme.goal($0.colorIndex).solid } ?? Theme.muted)
            Text(b.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer()
            Text("\(b.moveCount ?? 0)×").font(Theme.Font.number(12, .semibold)).foregroundStyle(Theme.warn)
          }
        }
      }
    } legend: { EmptyView() }
  }

  // MARK: Helpers

  private func section<C: View, T: View>(_ title: String, @ViewBuilder trailing: () -> T = { EmptyView() },
                                         @ViewBuilder _ content: () -> C) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(title).font(Theme.Font.heading).foregroundStyle(Theme.ink)
        Spacer(minLength: 8)
        trailing()
      }
      content()
    }
  }

  private func scoreColor(_ score: Double?) -> Color {
    guard let score else { return Theme.planned }
    return score >= 75 ? Theme.ok : score >= 55 ? Theme.warn : Theme.bad
  }

  private func hourLabel(_ h: Int) -> String { TimeFormat.shortHour(h) }

  private func shift(_ days: Int) {
    withAnimation(DS.animation(Theme.Motion.surface)) {
      env.selectedDate = cal.date(byAdding: .day, value: days, to: env.selectedDate) ?? env.selectedDate
    }
  }

  private func quietAxis() -> some AxisContent {
    AxisMarks(values: .automatic(desiredCount: 3)) { _ in
      AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.line)
      AxisValueLabel().font(Theme.Font.caption).foregroundStyle(Theme.faint)
    }
  }
}

private struct TrajectoryCard: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  let goal: Goal
  let rows: [InsightStats.GoalWeek]
  var body: some View {
    let color = Theme.goal(goal.colorIndex).solid
    if let season = env.displayedSeason {
      // A season that has ended is drawn up to its last day, with no forecast.
      let over = AppClock.now >= season.end, now = min(AppClock.now, season.end)
      let t: Trajectory? = env.trajectory(goal)  // was trajectories()[id]: all goals per card
      let f = InsightStats.forecast(goal: goal, season: season, milestones: store.milestones, today: now, calendar: env.calendar)
      // The goal's own progress (weights, task progress, hours, goal kind), the same number as its status pill.
      let progress = t?.progressFraction ?? (f.actual.last?.fraction ?? 0)
      // The burn-up and its forecast count milestones (or a numeric target); other goals show progress only.
      let charted = (goal.targetValue ?? 0) > 0 || (goal.measure == .milestones && store.milestones.contains { $0.goalId == goal.id && !$0.isDeleted })
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          GoalDot(goal: goal)
          Text(goal.title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(1)
          Spacer()
          if let t { InsightStatusPill(status: t.status, done: t.isDone) }
        }
        .contentShape(Rectangle()).onTapGesture { Workspace.shared.detail = .goal(goal.id) }
        if charted && f.actual.count > 2 {
        Chart {
          // No season pace line for a goal judged by its habits: it would contradict the status.
          if t?.pacedByHabits != true {
            LineMark(x: .value("Date", season.start), y: .value("Pace", 0), series: .value("Line", "Expected"))
              .foregroundStyle(Theme.faint).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
            LineMark(x: .value("Date", season.end), y: .value("Pace", 100), series: .value("Line", "Expected"))
              .foregroundStyle(Theme.faint).lineStyle(StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
          }
          ForEach(f.actual) { p in
            LineMark(x: .value("Date", p.date), y: .value("Pace", p.fraction * 100), series: .value("Line", "Actual"))
              .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round))
              .interpolationMethod(.stepEnd)
          }
          if !over {
            LineMark(x: .value("Date", now), y: .value("Pace", progress * 100), series: .value("Line", "Forecast"))
              .foregroundStyle(color.opacity(0.55)).lineStyle(StrokeStyle(lineWidth: 1.6, dash: [1, 4]))
            LineMark(x: .value("Date", f.projectionEnd.date), y: .value("Pace", f.projectionEnd.fraction * 100), series: .value("Line", "Forecast"))
              .foregroundStyle(color.opacity(0.55)).lineStyle(StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [1, 4]))
          }
          PointMark(x: .value("Date", now), y: .value("Pace", progress * 100)).foregroundStyle(color).symbolSize(36)
          RuleMark(x: .value("Today", now)).foregroundStyle(Theme.line2).lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartXScale(domain: season.start...season.end)
        .chartYScale(domain: 0...100)
        .chartYAxis {
          AxisMarks(values: [0, 50, 100]) { v in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.line)
            AxisValueLabel { if let i = v.as(Int.self) { Text("\(i)%") } }.font(Theme.Font.caption).foregroundStyle(Theme.faint)
          }
        }
        .chartXAxis {
          AxisMarks(values: [season.start, season.start.addingTimeInterval(season.end.timeIntervalSince(season.start) / 2), season.end]) { v in
            AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.line)
            AxisValueLabel(anchor: .top, collisionResolution: .disabled) { if let d = v.as(Date.self) { Text(TimeFormat.date(d)) } }.font(Theme.Font.caption).foregroundStyle(Theme.faint)
          }
        }
        .frame(height: 110)
        } else {
          if rows.contains(where: { $0.actualHours > 0 || $0.plannedHours > 0 }) {
            Text("Hours. The dashed line is the plan.").font(Theme.Font.caption).foregroundStyle(Theme.muted)
            WeeklyCurve(rows: rows, color: color, compact: true)
          } else {
            Text("No sessions yet.")
              .font(Theme.Font.body).foregroundStyle(Theme.muted).frame(minHeight: 90)
          }
        }
        HStack(spacing: 16) {
          Text(progress >= 1 ? "Done" : t.map { $0.headline ?? $0.reason } ?? "Not started")
          if charted, !over, progress < 1, f.neededPerWeek > 0 { Text(Self.needed(f.neededPerWeek, f.unit)) }
        }
      }
      .padding(.vertical, 8)
    }
  }
  /// "2 h a week to finish" or "3 chapters a week to finish".
  private static func needed(_ value: Double, _ unit: String) -> String {
    let amount = unit == "h" ? TimeFormat.duration(hours: value)
      : (value.formatted(.number.precision(.fractionLength(0...1)))) + " " + unit
    return amount + " a week to finish"
  }
}

private struct InsightStatusPill: View {
  let status: GoalStatus
  var done = false
  var body: some View {
    let (text, color): (String, Color) = done ? ("Done", Theme.ok) : Self.style(status)
    // Passive status: trailing coloured text with a small dot, no capsule.
    HStack(spacing: 5) {
      Circle().fill(color).frame(width: 5, height: 5)
      Text(text).font(Theme.Font.captionStrong).foregroundStyle(color)
    }
    .fixedSize()
  }
  static func style(_ status: GoalStatus) -> (String, Color) {
    switch status {
    case .ahead: ("Ahead", Theme.ok)
    case .onPace: ("On track", Theme.ok)
    case .behind: ("Behind", Theme.warn)
    case .offTrack: ("At risk", Theme.warn)
    case .notStarted: ("Not started", Theme.muted)
    }
  }
}

private struct StatTile: View {
  let value: String
  let label: String
  var note: String? = nil
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(label).font(Theme.Font.uiMedium).foregroundStyle(Theme.muted)
      Text(value).font(Theme.Font.number(25, .semibold)).tracking(-0.5).foregroundStyle(Theme.ink)
      if let note { Text(note).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(2) }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

private struct LegendDot: View {
  let color: Color
  let label: String
  var dashed = false
  var body: some View {
    HStack(spacing: 5) {
      if dashed {
        HStack(spacing: 3) { ForEach(0..<2, id: \.self) { _ in Capsule().fill(color).frame(width: 5, height: 1.5) } }
      } else {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
      }
      Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.muted)
    }
  }
}

private struct ChartCard<Content: View, Legend: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content
  @ViewBuilder var legend: () -> Legend
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      ViewThatFits(in: .horizontal) {
        HStack {
          Text(title).font(Theme.Font.uiStrong).fixedSize()
          Spacer()
          HStack(spacing: 12) { legend() }.fixedSize()
        }
        VStack(alignment: .leading, spacing: 6) {
          Text(title).font(Theme.Font.uiStrong)
          FlowLayout(spacing: 12, lineSpacing: 4) { legend() }
        }
      }
      content()
    }
    .padding(18)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .surface(radius: Theme.Radius.xl)
  }
}

private struct WeeklyCurve: View {
  struct Sample: Identifiable {
    let id: Date
    let planned: Double
    let credited: Double
    var difference: Double { credited - planned }
  }

  let rows: [InsightStats.GoalWeek]
  let color: Color
  var compact = false
  @State private var selected: Date?
  @State private var difference = false

  private var samples: [Sample] {
    Dictionary(grouping: rows, by: \.weekStart).map { date, group in
      Sample(id: date, planned: group.reduce(0) { $0 + $1.plannedHours },
             credited: group.reduce(0) { $0 + $1.actualHours })
    }.sorted { $0.id < $1.id }
  }

  var body: some View {
    let points = samples
    let point = points.first { $0.id == selected } ?? points.last
    VStack(alignment: .leading, spacing: 10) {
      if let point {
        HStack {
          Text(TimeFormat.date(point.id))
            .font(Theme.Font.uiStrong)
          Text("\(TimeFormat.duration(hours: point.credited)) done, \(TimeFormat.duration(hours: point.planned)) planned")
            .font(Theme.Font.caption).monospacedDigit().foregroundStyle(Theme.muted)
          if !compact {
            Spacer()
            SegmentedPills(values: [false, true], selection: $difference, size: .small) { $0 ? "Difference" : "Hours" }
          }
        }
      }
      if !compact {
        HStack(spacing: 14) {
          LegendDot(color: color, label: difference ? "Over plan" : "Done")
          LegendDot(color: Theme.muted, label: difference ? "Under plan" : "Planned", dashed: !difference)
          Spacer()
          Text("Up to now").font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
      Chart {
        if difference {
          RuleMark(y: .value("Plan", 0.0)).foregroundStyle(Theme.muted)
        }
        ForEach(points) { p in
          if difference {
            BarMark(x: .value("Week", p.id), y: .value("Hours vs plan", p.difference), width: .ratio(0.52))
              .foregroundStyle(p.difference < 0 ? Theme.muted : color).cornerRadius(3)
          } else {
            AreaMark(x: .value("Week", p.id), y: .value("Hours", p.credited))
              .foregroundStyle(color.opacity(0.08))
            LineMark(x: .value("Week", p.id), y: .value("Hours", p.planned), series: .value("Type", "Planned"))
              .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5,4])).foregroundStyle(Theme.muted)
            LineMark(x: .value("Week", p.id), y: .value("Hours", p.credited), series: .value("Type", "Credited"))
              .lineStyle(StrokeStyle(lineWidth: 2.5)).foregroundStyle(color)
            PointMark(x: .value("Week", p.id), y: .value("Credited", p.credited))
              .symbolSize(selected == p.id ? 75 : 24).foregroundStyle(color)
            if points.count == 1 {
              PointMark(x: .value("Week", p.id), y: .value("Planned", p.planned)).foregroundStyle(Theme.muted)
            }
          }
          if selected == p.id {
            RuleMark(x: .value("Week", p.id)).foregroundStyle(Theme.muted.opacity(0.5))
          }
        }
      }
      .chartXScale(range: .plotDimension(padding: difference ? 40 : 24))
      .chartXAxis {
        AxisMarks(values: points.map(\.id)) { v in
          // Centred under its point; without this Charts drops the last week's label at the edge.
          AxisValueLabel(anchor: .top, collisionResolution: .disabled) { if let d = v.as(Date.self) { Text(TimeFormat.date(d)) } }
        }
      }
      .chartYAxis {
        AxisMarks(position: .leading, values: .automatic(desiredCount: compact ? 3 : 5)) { v in
          AxisGridLine().foregroundStyle(Theme.line)
          AxisValueLabel { if let h = v.as(Double.self) { Text((h < 0 ? "−" : "") + TimeFormat.duration(hours: abs(h))) } }
        }
      }
      .chartLegend(.hidden)
      .frame(height: compact ? 106 : 188)
      .chartOverlay { proxy in
        GeometryReader { geo in
          Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
            guard case .active(let location) = phase, let frame = proxy.plotFrame,
                  let date: Date = proxy.value(atX: location.x - geo[frame].minX) else { selected = nil; return }
            selected = points.min { abs($0.id.timeIntervalSince(date)) < abs($1.id.timeIntervalSince(date)) }?.id
          }
        }
      }
    }
  }
}
