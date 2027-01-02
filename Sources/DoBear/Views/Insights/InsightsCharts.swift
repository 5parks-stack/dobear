import AppKit
import Charts
import DoBearCore
import DoBearPlanner
import SwiftUI
import UniformTypeIdentifiers

/// How a chart is drawn; each card offers the ones that suit its data.
enum ChartStyle: String { case bar = "Bar", line = "Line", area = "Area", donut = "Donut" }

/// Insights › Charts. All numbers come from `InsightCharts` (DoBearPlanner); this file only draws them.
struct InsightsChartsSection: View {
  let goals: [Goal]
  /// Credited hours per goal and week, already worked out for Weekly trends.
  let weeks: [InsightStats.GoalWeek]
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @AppStorage("insights.charts.range") private var rangeName = ChartRange.month.rawValue
  @AppStorage("insights.charts.hours") private var hoursStyle = ChartStyle.bar
  @AppStorage("insights.charts.plan") private var planStyle = ChartStyle.bar
  @AppStorage("insights.charts.progress") private var progressStyle = ChartStyle.line
  @State private var goalId: UUID?
  @State private var cache = ChartDataCache()

  private var range: ChartRange { ChartRange(rawValue: rangeName) ?? .month }

  var body: some View {
    let goal = goals.first { $0.id == goalId } ?? goals.first
    let data = cache.data(range: range, goal: goal, env: env)
    let cal = env.calendar
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Charts").font(Theme.Font.heading).foregroundStyle(Theme.ink)
        Spacer()
        SegmentedPills(values: ChartRange.allCases, selection: Binding(get: { range }, set: { rangeName = $0.rawValue }), size: .small) { $0.rawValue }
      }
      ChartPanel(title: "Hours per goal, last 8 weeks", styles: [.bar, .line, .area, .donut], style: $hoursStyle,
                 empty: weeks.contains { $0.actualHours > 0 } ? nil : "No hours recorded in these weeks.",
                 csv: { ChartCSV.hoursPerGoal(weeks, goals: goals, calendar: cal) }) {
        HoursPerGoalChart(rows: weeks, goals: goals, style: hoursStyle)
      }
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 12, alignment: .top)], spacing: 12) {
        ChartPanel(title: "Planned and done", styles: [.bar, .line], style: $planStyle,
                   empty: data.plan.contains { $0.plannedHours > 0 || $0.doneHours > 0 } ? nil : "Nothing planned or done in this range.",
                   csv: { ChartCSV.plannedVsDone(data.plan, calendar: cal) }) {
          PlanChart(points: data.plan, style: planStyle, byDay: range == .week)
        }
        ChartPanel(title: "Goal progress", styles: [.line, .area], style: $progressStyle,
                   empty: goal == nil ? "No active goals to show." : data.progress.contains { $0.actual != nil } ? nil : "This goal has no progress in this range.",
                   csv: { goal.map { ChartCSV.progress(data.progress, goal: $0, calendar: cal) } ?? "" }) {
          if let goal { GoalProgressChart(points: data.progress, color: Theme.goal(goal.colorIndex).solid, style: progressStyle) }
        } control: {
          if let goal {
            Menu {
              ForEach(goals) { g in Button(g.title) { goalId = g.id } }
            } label: {
              HStack(spacing: 5) {
                GoalDot(color: Theme.goal(goal.colorIndex).solid, size: 8)
                Text(goal.title).font(Theme.Font.caption).foregroundStyle(Theme.ink2).lineLimit(1)
                Image(systemName: "chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
              }
              .frame(maxWidth: 130, minHeight: 22, alignment: .trailing).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Goal: \(goal.title)")
          }
        }
        ChartPanel(title: "Focus by hour and weekday", empty: data.focus.isEmpty ? "No focus sessions in this range." : nil,
                   csv: { ChartCSV.focusHours(data.focus, calendar: cal) }) {
          FocusHoursChart(cells: data.focus, calendar: cal)
        }
        ChartPanel(title: "Estimate accuracy", empty: data.estimates.isEmpty ? "No finished tasks with focus time in this range." : nil,
                   csv: { ChartCSV.estimates(data.estimates, goals: store.goals, calendar: cal) }) {
          EstimateChart(points: data.estimates, color: { id in store.goal(id).map { Theme.goal($0.colorIndex).solid } ?? Theme.muted })
        }
      }
    }
  }
}

/// The last data built, kept until the store, range, goal, week or hour changes, so hovering and scrolling cost nothing.
@MainActor final class ChartDataCache {
  struct Data {
    var plan: [InsightCharts.PlanPoint] = []
    var progress: [InsightCharts.ProgressPoint] = []
    var focus: [InsightStats.HeatCell] = []
    var estimates: [InsightCharts.EstimatePoint] = []
  }
  private struct Key: Equatable { let revision: Int, range: ChartRange, day: Date, season: UUID?, hour: Date, firstWeekday: Int }
  private var key: Key?
  private var goal: UUID?
  private var kept = Data()

  func data(range: ChartRange, goal: Goal?, env: AppEnvironment) -> Data {
    let store = env.store, cal = env.calendar, now = AppClock.now
    let next = Key(revision: store.revision, range: range, day: env.selectedDate, season: env.displayedSeason?.id,
                   hour: cal.dateInterval(of: .hour, for: now)!.start, firstWeekday: cal.firstWeekday)
    let span = range.interval(containing: env.selectedDate, season: env.displayedSeason, calendar: cal)
    let fresh = next != key
    if fresh {
      kept.plan = InsightCharts.plannedVsDone(InsightCharts.buckets(range, in: span, calendar: cal),
                                              blocks: store.blocks, tasks: store.tasks, sessions: store.sessions)
      kept.focus = InsightCharts.focusHours(sessions: store.sessions, span: span, calendar: cal)
      kept.estimates = InsightCharts.estimates(tasks: store.tasks, blocks: store.blocks, sessions: store.sessions, span: span)
    }
    if fresh || goal?.id != self.goal {
      kept.progress = []
      if let goal, let season = store.data.seasons.first(where: { $0.id == goal.seasonId }) ?? env.displayedSeason {
        kept.progress = InsightCharts.progress(
          goal: goal, season: season, span: span, milestones: store.milestones, tasks: store.tasks, blocks: store.blocks,
          sessions: store.sessions, log: store.data.goalLogList, restDays: store.settings.planner.restDays ?? [], now: now, calendar: cal)
      }
    }
    key = next
    self.goal = goal?.id
    return kept
  }
}

// MARK: - Card

/// One chart card: title, optional control, chart-type menu, ··· menu, and one quiet line when there's nothing to draw.
private struct ChartPanel<Content: View, Control: View>: View {
  let title: String
  var styles: [ChartStyle] = []
  var style: Binding<ChartStyle>?
  let empty: String?
  let csv: () -> String
  @ViewBuilder var content: () -> Content
  @ViewBuilder var control: () -> Control
  @EnvironmentObject private var env: AppEnvironment
  @Environment(\.colorScheme) private var scheme
  @State private var width: CGFloat = 480

  init(title: String, styles: [ChartStyle] = [], style: Binding<ChartStyle>? = nil, empty: String?, csv: @escaping () -> String,
       @ViewBuilder content: @escaping () -> Content, @ViewBuilder control: @escaping () -> Control) {
    self.title = title; self.styles = styles; self.style = style; self.empty = empty; self.csv = csv
    self.content = content; self.control = control
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(1).layoutPriority(1)
        Spacer(minLength: 4)
        control()
        if empty == nil {
          if let style {
            Menu {
              Picker("Chart type", selection: style) { ForEach(styles, id: \.self) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.inline).labelsHidden()
            } label: { icon(Self.symbol(style.wrappedValue)) }
              .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
              .accessibilityLabel("Chart type").help("Chart type")
          }
          Menu {
            Button("Export CSV") { export() }
            Button("Copy image") { copy() }
          } label: { icon("ellipsis") }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More").help("More")
        }
      }
      .frame(height: 24)
      if let empty {
        Text(empty).font(Theme.Font.body).foregroundStyle(Theme.muted)
      } else {
        content()
      }
    }
    .padding(18)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .surface(radius: Theme.Radius.xl)
    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
  }

  private func icon(_ symbol: String) -> some View {
    Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
      .frame(width: 24, height: 24).contentShape(Rectangle())
  }

  private static func symbol(_ style: ChartStyle) -> String {
    switch style {
    case .bar: "chart.bar"; case .line: "chart.xyaxis.line"; case .area: "chart.line.uptrend.xyaxis"; case .donut: "chart.pie"
    }
  }

  private func export() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.nameFieldStringValue = title + ".csv"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do { try Data(csv().utf8).write(to: url, options: .atomic) } catch {
      env.notice = "Couldn’t export the chart. " + error.localizedDescription
    }
  }

  private func copy() {
    guard let png = ChartImage.png(title: title, width: width, scheme: scheme, content: content().environmentObject(env).environmentObject(env.store)) else {
      env.notice = "Couldn’t copy the chart."
      return
    }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setData(png, forType: .png)
  }
}

extension ChartPanel where Control == EmptyView {
  init(title: String, styles: [ChartStyle] = [], style: Binding<ChartStyle>? = nil, empty: String?, csv: @escaping () -> String,
       @ViewBuilder content: @escaping () -> Content) {
    self.init(title: title, styles: styles, style: style, empty: empty, csv: csv, content: content) { EmptyView() }
  }
}

/// "Copy image": the chart with its title on the card's background, at 2×.
@MainActor enum ChartImage {
  static func png<V: View>(title: String, width: CGFloat, scheme: ColorScheme, content: V) -> Data? {
    let renderer = ImageRenderer(content:
      VStack(alignment: .leading, spacing: 12) {
        Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
        content
      }
      .padding(18).frame(width: width, alignment: .leading)
      .background(Theme.surface)
      .environment(\.colorScheme, scheme))
    renderer.scale = 2
    guard let image = renderer.cgImage else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
  }
}

// MARK: - Parts

/// The line above a chart: the hovered value, or the key when nothing is hovered.
private struct ChartReadout<Key: View>: View {
  let value: String?
  @ViewBuilder var key: () -> Key
  var body: some View {
    ZStack(alignment: .leading) {
      HStack(spacing: 12) { key() }.opacity(value == nil ? 1 : 0)
      if let value { Text(value).monospacedDigit().foregroundStyle(Theme.ink2) }
    }
    .font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
    .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
  }
}

private struct KeyItem: View {
  let color: Color
  let label: String
  var dashed = false
  var body: some View {
    HStack(spacing: 5) {
      if dashed {
        HStack(spacing: 2) { ForEach(0..<2, id: \.self) { _ in Capsule().fill(color).frame(width: 5, height: 2) } }
      } else {
        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
      }
      Text(label).lineLimit(1)
    }
  }
}

private extension View {
  /// Reports the pointer's position inside the plot, nil when it leaves.
  func plotHover(_ action: @escaping (ChartProxy, CGPoint?) -> Void) -> some View {
    chartOverlay { proxy in
      GeometryReader { geo in
        Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
          guard case .active(let p) = phase, let anchor = proxy.plotFrame else { return action(proxy, nil) }
          let frame = geo[anchor]
          action(proxy, frame.contains(p) ? CGPoint(x: p.x - frame.minX, y: p.y - frame.minY) : nil)
        }
      }
    }
  }

  func quietY(_ label: @escaping (Double) -> String) -> some View {
    chartYAxis { AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { quietMark($0, label) } }
  }
  func quietY(_ label: @escaping (Double) -> String, at values: [Double]) -> some View {
    chartYAxis { AxisMarks(position: .leading, values: values) { quietMark($0, label) } }
  }
  @AxisMarkBuilder private func quietMark(_ v: AxisValue, _ label: @escaping (Double) -> String) -> some AxisMark {
    AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.line)
    AxisValueLabel { if let d = v.as(Double.self) { Text(label(d)) } }.font(Theme.Font.caption).foregroundStyle(Theme.muted)
  }

  /// One column per date, labelled at most eight times.
  func dateColumns(_ dates: [Date], _ label: @escaping (Date) -> String) -> some View {
    let every = max(1, Int((Double(dates.count) / 8).rounded(.up)))
    let shown = dates.enumerated().filter { $0.offset % every == 0 }.map { ChartText.key($0.element) }
    let names = Dictionary(dates.map { (ChartText.key($0), label($0)) }, uniquingKeysWith: { a, _ in a })
    return chartXScale(domain: dates.map(ChartText.key))
      .chartXAxis {
        AxisMarks(values: shown) { v in
          AxisValueLabel { if let k = v.as(String.self) { Text(names[k] ?? "") } }.font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
  }
}

private enum ChartText {
  static func key(_ d: Date) -> String { String(Int(d.timeIntervalSince1970)) }
  static func day(_ d: Date) -> String { TimeFormat.date(d) }
  static func weekday(_ d: Date) -> String { TimeFormat.weekday(d) }
  static func hours(_ h: Double) -> String { TimeFormat.duration(hours: h) }
  static func minutes(_ m: Double) -> String { TimeFormat.duration(minutes: Int(m.rounded())) }
  static func percent(_ f: Double) -> String { Percent.text(f) }
}

private let chartHeight: CGFloat = 180

// MARK: - Charts

private struct HoursPerGoalChart: View {
  let rows: [InsightStats.GoalWeek]
  let goals: [Goal]
  let style: ChartStyle
  @State private var hovered: String?

  var body: some View {
    let shares = InsightCharts.shares(rows)
    let shown = goals.filter { g in shares.contains { $0.goalId == g.id } }
    let colors = Dictionary(shown.map { ($0.id, Theme.goal($0.colorIndex).solid) }, uniquingKeysWith: { a, _ in a })
    let marks = rows.filter { colors[$0.goalId] != nil }
    let dates = Array(Set(rows.map(\.weekStart))).sorted()
    VStack(alignment: .leading, spacing: 10) {
      if style == .donut {
        HStack(spacing: 28) {
          Chart(shares) { s in
            SectorMark(angle: .value("Hours", s.hours), innerRadius: .ratio(0.62), angularInset: 1.5)
              .cornerRadius(3).foregroundStyle(colors[s.goalId] ?? Theme.muted)
              .opacity(hovered == nil || hovered == s.goalId.uuidString ? 1 : 0.35)
          }
          .frame(width: chartHeight, height: chartHeight)
          VStack(alignment: .leading, spacing: 8) {
            ForEach(shares) { s in
              HStack(spacing: 8) {
                KeyItem(color: colors[s.goalId] ?? Theme.muted, label: shown.first { $0.id == s.goalId }?.title ?? "")
                Spacer(minLength: 8)
                Text(ChartText.hours(s.hours)).foregroundStyle(Theme.ink2)
                Text(ChartText.percent(s.share)).frame(width: 38, alignment: .trailing)
              }
              .contentShape(Rectangle())
              .onHover { hovered = $0 ? s.goalId.uuidString : nil }
            }
          }
          .font(Theme.Font.caption).monospacedDigit().foregroundStyle(Theme.muted).frame(maxWidth: 340)
          Spacer(minLength: 0)
        }
      } else {
        ChartReadout(value: readout(marks, shown)) { Text(ChartText.hours(InsightCharts.totalHours(rows)) + " in total") }
        Chart {
          ForEach(marks) { r in
            let x = PlottableValue.value("Week", ChartText.key(r.weekStart)), y = PlottableValue.value("Hours", r.actualHours)
            let color = colors[r.goalId] ?? Theme.muted, series = PlottableValue.value("Goal", r.goalId.uuidString)
            switch style {
            case .line:
              LineMark(x: x, y: y, series: series).foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round))
              PointMark(x: x, y: y).foregroundStyle(color).symbolSize(18)
            case .area:
              AreaMark(x: x, y: y, series: series, stacking: .standard).foregroundStyle(color.opacity(0.8))
            default:
              BarMark(x: x, y: y, width: .ratio(0.55)).foregroundStyle(color)
                .opacity(hovered == nil || hovered == ChartText.key(r.weekStart) ? 1 : 0.5)
            }
          }
          if let hovered, style != .bar { RuleMark(x: .value("Week", hovered)).foregroundStyle(Theme.line2) }
        }
        .dateColumns(dates, ChartText.day)
        .quietY(ChartText.hours)
        .plotHover { proxy, p in hovered = p.flatMap { proxy.value(atX: $0.x, as: String.self) } }
        .frame(height: chartHeight)
        FlowLayout(spacing: 14, lineSpacing: 6) {
          ForEach(shown) { KeyItem(color: colors[$0.id] ?? Theme.muted, label: $0.title).frame(maxWidth: 220, alignment: .leading).fixedSize() }
        }
        .font(Theme.Font.caption).foregroundStyle(Theme.muted)
      }
    }
    .onChange(of: style) { _, _ in hovered = nil }
  }

  private func readout(_ marks: [InsightStats.GoalWeek], _ shown: [Goal]) -> String? {
    guard let hovered, let week = marks.first(where: { ChartText.key($0.weekStart) == hovered })?.weekStart else { return nil }
    let parts = shown.compactMap { g -> String? in
      guard let h = marks.first(where: { $0.goalId == g.id && $0.weekStart == week })?.actualHours, h > 0 else { return nil }
      return "\(g.title) \(ChartText.hours(h))"
    }
    return ChartText.day(week) + ": " + (parts.isEmpty ? "no hours" : parts.joined(separator: ", "))
  }
}

private struct PlanChart: View {
  let points: [InsightCharts.PlanPoint]
  let style: ChartStyle
  let byDay: Bool
  @State private var hovered: String?

  var body: some View {
    let label = byDay ? ChartText.weekday : ChartText.day
    let hit = points.first { ChartText.key($0.id) == hovered }
    VStack(alignment: .leading, spacing: 10) {
      ChartReadout(value: hit.map { Self.readout($0, label($0.id)) }) {
        KeyItem(color: Theme.planned, label: "Planned", dashed: style == .line)
        KeyItem(color: Theme.progress, label: "Done")
      }
      Chart {
        if style == .line {
          ForEach(InsightCharts.plannedLine(points, now: AppClock.now)) { p in
            LineMark(x: .value("When", ChartText.key(p.id)), y: .value("Hours", p.plannedHours), series: .value("Kind", "Planned"))
              .foregroundStyle(Theme.planned).lineStyle(StrokeStyle(lineWidth: 1.8, dash: [5, 4]))
          }
          ForEach(InsightCharts.doneLine(points, now: AppClock.now)) { p in
            LineMark(x: .value("When", ChartText.key(p.id)), y: .value("Hours", p.doneHours), series: .value("Kind", "Done"))
              .foregroundStyle(Theme.progress).lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
          }
        } else {
          ForEach(points) { p in
            let x = PlottableValue.value("When", ChartText.key(p.id))
            BarMark(x: x, y: .value("Hours", p.plannedHours)).position(by: .value("Kind", "Planned")).foregroundStyle(Theme.planned).cornerRadius(2)
            BarMark(x: x, y: .value("Hours", p.doneHours)).position(by: .value("Kind", "Done")).foregroundStyle(Theme.progress).cornerRadius(2)
          }
        }
        if let hovered, style == .line { RuleMark(x: .value("When", hovered)).foregroundStyle(Theme.line2) }
      }
      .dateColumns(points.map(\.id), label)
      .quietY(ChartText.hours)
      .chartLegend(.hidden)
      .plotHover { proxy, p in hovered = p.flatMap { proxy.value(atX: $0.x, as: String.self) } }
      .frame(height: chartHeight)
    }
  }
}

private extension PlanChart {
  /// "14 Dec: 5 h planned, 3 h done"; days to come have nothing done to report.
  static func readout(_ p: InsightCharts.PlanPoint, _ label: String) -> String {
    let ahead = p.id > AppClock.now
    if ahead && p.plannedHours == 0 { return label + ": nothing planned yet" }
    return label + ": " + ChartText.hours(p.plannedHours) + " planned" + (ahead ? "" : ", " + ChartText.hours(p.doneHours) + " done")
  }
}

private struct GoalProgressChart: View {
  let points: [InsightCharts.ProgressPoint]
  let color: Color
  let style: ChartStyle
  @State private var hovered: Date?

  var body: some View {
    let hit = points.first { $0.date == hovered }
    VStack(alignment: .leading, spacing: 10) {
      ChartReadout(value: hit.map { p in
        ChartText.day(p.date) + ": "
          + [p.actual.map { ChartText.percent($0) + " done" }, ChartText.percent(p.expected) + " expected"].compactMap { $0 }.joined(separator: ", ")
      }) {
        KeyItem(color: color, label: "Progress")
        KeyItem(color: Theme.faint, label: "Expected", dashed: true)
      }
      Chart {
        ForEach(points) { p in
          LineMark(x: .value("Date", p.date), y: .value("Progress", p.expected), series: .value("Line", "Expected"))
            .foregroundStyle(Theme.faint).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
          if let actual = p.actual {
            if style == .area {
              AreaMark(x: .value("Date", p.date), y: .value("Progress", actual)).foregroundStyle(color.opacity(0.22))
            }
            LineMark(x: .value("Date", p.date), y: .value("Progress", actual), series: .value("Line", "Progress"))
              .foregroundStyle(color).lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
          }
        }
        if let last = points.last(where: { $0.actual != nil }) {
          PointMark(x: .value("Date", last.date), y: .value("Progress", last.actual ?? 0)).foregroundStyle(color).symbolSize(34)
        }
        if let hovered { RuleMark(x: .value("Date", hovered)).foregroundStyle(Theme.line2) }
      }
      .chartYScale(domain: 0...1)
      .chartXScale(domain: (points.first?.date ?? .distantPast)...(points.last?.date ?? .distantFuture))
      .chartXAxis {
        AxisMarks(values: .automatic(desiredCount: 4)) { v in
          AxisValueLabel(collisionResolution: .greedy) { if let d = v.as(Date.self) { Text(ChartText.day(d)) } }
            .font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
      .quietY(ChartText.percent)
      .plotHover { proxy, p in
        hovered = p.flatMap { proxy.value(atX: $0.x, as: Date.self) }.flatMap { d in
          points.min { abs($0.date.timeIntervalSince(d)) < abs($1.date.timeIntervalSince(d)) }?.date
        }
      }
      .frame(height: chartHeight)
    }
  }
}

private struct FocusHoursChart: View {
  let cells: [InsightStats.HeatCell]
  let calendar: Calendar
  @State private var hovered: Int?

  var body: some View {
    let most = max(1, cells.map(\.minutes).max() ?? 1)
    let hours = min(8, cells.map(\.hour).min() ?? 8)...max(20, (cells.map(\.hour).max() ?? 19) + 1)
    let hit = cells.first { $0.id == hovered }
    VStack(alignment: .leading, spacing: 10) {
      ChartReadout(value: hit.map {
        "\(name($0.weekday, calendar.weekdaySymbols)) \(TimeFormat.hourLabel($0.hour)): \(ChartText.minutes($0.minutes))"
      }) {
        Text("Less")
        HStack(spacing: 2) {
          ForEach([0.2, 0.45, 0.7, 1.0], id: \.self) { RoundedRectangle(cornerRadius: 2).fill(Theme.progress.opacity($0)).frame(width: 10, height: 8) }
        }
        Text("More")
      }
      Chart(cells) { c in
        RectangleMark(xStart: .value("Hour", c.hour), xEnd: .value("Hour", c.hour + 1),
                      yStart: .value("Day", 6 - c.weekday), yEnd: .value("Day", 7 - c.weekday))
          .foregroundStyle(Theme.progress.opacity(0.15 + 0.85 * c.minutes / most))
          .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous).inset(by: 1))
      }
      .chartXScale(domain: hours)
      .chartYScale(domain: 0...7)
      .chartXAxis {
        AxisMarks(values: Array(stride(from: hours.lowerBound, to: hours.upperBound, by: 3))) { v in
          AxisValueLabel { if let h = v.as(Int.self) { Text(TimeFormat.shortHour(h)) } }.font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
      .chartYAxis {
        AxisMarks(position: .leading, values: Array(0...7)) { v in
          AxisValueLabel(centered: true) { if let i = v.as(Int.self), i < 7 { Text(name(6 - i, calendar.shortWeekdaySymbols)) } }
            .font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
      .chartPlotStyle { $0.background(Theme.surface2.opacity(0.5)) }
      .plotHover { proxy, p in
        guard let p, let x = proxy.value(atX: p.x, as: Double.self), let y = proxy.value(atY: p.y, as: Double.self) else { hovered = nil; return }
        hovered = (6 - Int(y)) * 24 + Int(x)
      }
      .frame(height: chartHeight)
    }
  }

  private func name(_ weekday: Int, _ symbols: [String]) -> String { symbols[(weekday + calendar.firstWeekday - 1) % 7] }
}

private struct EstimateChart: View {
  let points: [InsightCharts.EstimatePoint]
  let color: (UUID?) -> Color
  @State private var hovered: UUID?

  var body: some View {
    let top = max(30, points.map { max(Double($0.estimatedMinutes), $0.actualMinutes) }.max() ?? 30) * 1.05
    let hit = points.first { $0.id == hovered }
    // Round times: every 15 min, half hour, hour and so on, about four of them, none against the right edge.
    let step = [15.0, 30, 60, 120, 240, 480].first { top / $0 <= 5 } ?? 960
    let ticks = Array(stride(from: 0, through: top * 0.95, by: step))
    VStack(alignment: .leading, spacing: 10) {
      ChartReadout(value: hit.map { "\($0.title): \(ChartText.minutes(Double($0.estimatedMinutes))) estimated, \(ChartText.minutes($0.actualMinutes)) actual" }) {
        KeyItem(color: Theme.faint, label: "Estimate matched", dashed: true)
      }
      Chart {
        ForEach([0, top], id: \.self) { v in
          LineMark(x: .value("Estimated", v), y: .value("Actual", v)).foregroundStyle(Theme.faint).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
        }
        ForEach(points) { p in
          PointMark(x: .value("Estimated", p.estimatedMinutes), y: .value("Actual", p.actualMinutes))
            .foregroundStyle(color(p.goalId).opacity(hovered == nil || hovered == p.id ? 0.85 : 0.3))
            .symbolSize(hovered == p.id ? 90 : 44)
        }
      }
      .chartXScale(domain: 0...top).chartYScale(domain: 0...top)
      .quietY(ChartText.minutes, at: ticks)
      .chartXAxis {
        AxisMarks(values: ticks) { v in
          AxisValueLabel(collisionResolution: .greedy) { if let d = v.as(Double.self) { Text(ChartText.minutes(d)) } }.font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
      }
      .chartXAxisLabel(alignment: .center) { Text("Estimated").font(Theme.Font.caption).foregroundStyle(Theme.muted) }
      .chartYAxisLabel(position: .topLeading) { Text("Actual").font(Theme.Font.caption).foregroundStyle(Theme.muted) }
      .plotHover { proxy, p in
        guard let p else { hovered = nil; return }
        func distance(_ e: InsightCharts.EstimatePoint) -> CGFloat {
          guard let x = proxy.position(forX: Double(e.estimatedMinutes)), let y = proxy.position(forY: e.actualMinutes) else { return .infinity }
          return hypot(x - p.x, y - p.y)
        }
        hovered = points.min { distance($0) < distance($1) }.flatMap { distance($0) < 24 ? $0.id : nil }
      }
      .frame(height: chartHeight)
    }
  }
}
