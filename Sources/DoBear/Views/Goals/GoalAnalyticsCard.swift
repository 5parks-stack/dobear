import Charts
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Per-goal analytics: a burn-up of done hours over the season against an ideal pace line to the target, with a rule
/// at pinned milestone dates (the exam), and three small stats. Data comes from `GoalPage.burnUp`.
struct GoalAnalyticsCard: View {
  let goal: Goal
  let marks: [Milestone]
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment

  private var season: Season {
    let now = AppClock.now
    return store.data.seasons.first { $0.id == goal.seasonId } ?? env.displayedSeason
      ?? Season(title: "", start: now, end: env.calendar.date(byAdding: .weekOfYear, value: 12, to: now)!)
  }

  var body: some View {
    let now = AppClock.now
    let burn = GoalPage.burnUp(goal: goal, season: season, milestones: store.milestones, tasks: store.tasks,
                               blocks: store.blocks, sessions: store.sessions, today: now, calendar: env.calendar)
    let color = Theme.goal(goal.colorIndex).solid
    Card(padding: 20) {
      VStack(alignment: .leading, spacing: 16) {
        HStack(alignment: .firstTextBaseline) {
          Text("Progress").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
          Spacer()
          legend(color: color, hasPace: !burn.pace.isEmpty)
        }
        stats(burn, now: now)
        chart(burn, color: color, now: now)
          .frame(height: 190)
          .accessibilityLabel("\(TimeFormat.duration(hours: burn.doneHours)) done of \(TimeFormat.duration(hours: burn.target))")
      }
    }
  }

  private func legend(color: Color, hasPace: Bool) -> some View {
    HStack(spacing: 14) {
      HStack(spacing: 6) {
        Capsule().fill(color).frame(width: 14, height: 3)
        Text("Done")
      }
      if hasPace {
        HStack(spacing: 6) {
          HStack(spacing: 2) { ForEach(0..<3, id: \.self) { _ in Capsule().fill(Theme.faint).frame(width: 3, height: 2) } }
            .frame(width: 14)
          Text("Pace")
        }
      }
    }
    .font(Theme.Font.caption).foregroundStyle(Theme.muted)
  }

  private func stats(_ burn: GoalPage.BurnUp, now: Date) -> some View {
    let t = GoalMetrics.trajectory(goal, env: env)
    let planned = max(t.plannedHours, goal.weeklyHours ?? 0)
    let done = marks.filter(\.isDone).count
    let exam = marks.filter { $0.isPinned && !$0.isDone }.compactMap { m in m.dueDate.map { (m, $0) } }
      .filter { $0.1 >= env.calendar.startOfDay(for: now) }.min { $0.1 < $1.1 }
    let examDays = exam.map { GoalPage.daysUntil($0.1, from: now, calendar: env.calendar) }
    let seasonDays = GoalPage.daysUntil(burn.end, from: now, calendar: env.calendar)
    return HStack(spacing: 0) {
      if goal.goalKind != .project {   // the Project card above shows it
        stat("This week", TimeFormat.duration(hours: t.doneHours), planned > 0 ? "of \(TimeFormat.duration(hours: planned))" : nil)
        divider
      }
      stat("Milestones", "\(done)", "of \(marks.count)")
      divider
      if let exam, let examDays {
        stat(GoalPage.milestoneTitle(exam.0), examDays == 0 ? "Today" : "\(examDays)", examDays == 0 ? nil : examDays == 1 ? "day" : "days")
      } else {
        stat("Season left", "\(seasonDays)", seasonDays == 1 ? "day" : "days")
      }
      divider
      stat("This season", TimeFormat.duration(hours: burn.doneHours), burn.target > 0 ? "of \(TimeFormat.duration(hours: burn.target))" : nil)
    }
    .padding(.vertical, 12)
    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
  }

  private var divider: some View { Hairline(vertical: true).frame(height: 30) }

  private func stat(_ label: String, _ value: String, _ unit: String?) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(label).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
      HStack(alignment: .firstTextBaseline, spacing: 4) {
        Text(value).font(Theme.Font.number(18, .semibold)).foregroundStyle(Theme.ink)
        if let unit { Text(unit).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 16)
  }

  private func chart(_ burn: GoalPage.BurnUp, color: Color, now: Date) -> some View {
    let top = max(burn.target, burn.doneHours, 1) * 1.08
    let span = burn.end.timeIntervalSince(burn.start) / 86400
    let stride: Calendar.Component = span > 120 ? .month : .weekOfYear
    return Chart {
      ForEach(burn.markers, id: \.self) { d in
        RuleMark(x: .value("Day", d))
          .foregroundStyle(Theme.line2)
          .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
          .annotation(position: .top, alignment: .center, spacing: 2) {
            Text(TimeFormat.date(d))
              .font(Theme.Font.number(10.5, .medium)).foregroundStyle(Theme.muted)
          }
      }
      ForEach(burn.pace, id: \.day) { p in
        LineMark(x: .value("Day", p.day), y: .value("Hours", p.hours), series: .value("Series", "Pace"))
          .foregroundStyle(Theme.faint)
          .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
      }
      ForEach(burn.actual, id: \.day) { p in
        AreaMark(x: .value("Day", p.day), yStart: .value("Base", 0), yEnd: .value("Hours", p.hours))
          .foregroundStyle(color.opacity(0.08))
      }
      ForEach(burn.actual, id: \.day) { p in
        LineMark(x: .value("Day", p.day), y: .value("Hours", p.hours), series: .value("Series", "Done"))
          .foregroundStyle(color)
          .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
      }
      if let last = burn.actual.last {
        PointMark(x: .value("Day", last.day), y: .value("Hours", last.hours))
          .foregroundStyle(color)
          .symbolSize(44)
      }
    }
    .chartXScale(domain: burn.start...max(burn.end, burn.start.addingTimeInterval(86400)))
    .chartYScale(domain: 0...top)
    .chartXAxis {
      AxisMarks(values: .stride(by: stride)) { _ in
        AxisGridLine().foregroundStyle(Theme.separator)
        AxisValueLabel(format: .appDate.day().month(.abbreviated))
          .font(Theme.Font.number(10.5, .regular)).foregroundStyle(Theme.muted)
      }
    }
    .chartYAxis {
      AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
        AxisGridLine().foregroundStyle(Theme.separator)
        AxisValueLabel {
          if let h = value.as(Double.self) { Text(TimeFormat.duration(hours: h)) }
        }
        .font(Theme.Font.number(10.5, .regular)).foregroundStyle(Theme.muted)
      }
    }
    .chartPlotStyle { $0.padding(.top, 6) }
  }
}
