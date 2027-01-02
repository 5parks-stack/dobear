import Charts
import DoBearCore
import DoBearPlanner
import SwiftUI

private struct AreaRow: Identifiable {
  let id: String
  let bucket: Date
  let area: String
  let hours: Double
}

extension AreaStats.Granularity {
  var title: String { rawValue.capitalized }
}

/// Insights → "Where your time went": time by life area.
struct InsightsAreasSection: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var granularity: AreaStats.Granularity = .week
  @State private var assigning = false
  @State private var editingAreas = false

  private var cal: Calendar { env.calendar }

  var body: some View {
    let areas = store.settings.areas
    let anchor = env.selectedDate
    let range = history(anchor)
    let slices = AreaStats.buckets(
      goals: store.data.goals, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions, interval: range,
      granularity: granularity, calendar: cal)
    let week = cal.dateInterval(of: .weekOfYear, for: anchor)!
    let weekly = AreaStats.totals(areas: areas, goals: store.data.goals, tasks: store.tasks, blocks: store.blocks, sessions: store.sessions, interval: week)
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center) {
        Spacer()
        LinkButton(title: "Edit areas") { editingAreas = true }
        SegmentedPills(values: AreaStats.Granularity.allCases, selection: $granularity, size: .small) { $0.title }
      }
      // r7d: the donut was removed (same data as the latest stacked bar).
      stacked(slices, areas: areas, range: range)
      targets(weekly, areas: areas, week: week)
    }
    .sheet(isPresented: $editingAreas) { AreasEditor { editingAreas = false }.doBearAppearance() }
  }

  // MARK: Pieces

  private func history(_ anchor: Date) -> DateInterval {
    switch granularity {
    case .day:
      let end = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: anchor))!
      return DateInterval(start: cal.date(byAdding: .day, value: -13, to: cal.startOfDay(for: anchor))!, end: end)
    case .week:
      let w = cal.dateInterval(of: .weekOfYear, for: anchor)!
      return DateInterval(start: cal.date(byAdding: .weekOfYear, value: -7, to: w.start)!, end: w.end)
    case .month:
      let m = cal.dateInterval(of: .month, for: anchor)!
      return DateInterval(start: cal.date(byAdding: .month, value: -5, to: m.start)!, end: m.end)
    }
  }

  private func name(_ id: UUID?, _ areas: [LifeArea]) -> String { areas.first { $0.id == id }?.name ?? "Unassigned" }

  private func scale(_ areas: [LifeArea]) -> (domain: [String], range: [Color]) {
    (areas.map(\.name) + ["Unassigned"], areas.map { Theme.goal($0.colorIndex).solid } + [Theme.planned])
  }

  private func stacked(_ slices: [AreaStats.Slice], areas: [LifeArea], range: DateInterval) -> some View {
    let s = scale(areas)
    let unit: Calendar.Component = granularity == .day ? .day : granularity == .week ? .weekOfYear : .month
    let rows = slices.map { AreaRow(id: $0.id, bucket: $0.bucket, area: name($0.areaId, areas), hours: $0.hours) }
    return InsightCard(title: granularity == .day ? "Last 14 days" : granularity == .week ? "Last 8 weeks" : "Last 6 months") {
      Chart(rows) { r in
        BarMark(x: .value("Date", r.bucket, unit: unit, calendar: cal), y: .value("Hours", r.hours), width: .fixed(granularity == .day ? 14 : granularity == .week ? 28 : 40))
          .foregroundStyle(by: .value("Area", r.area))
      }
      .chartForegroundStyleScale(domain: s.domain, range: s.range)
      .chartLegend(.hidden)
      .chartXScale(domain: range.start...range.end)
      .chartXAxis {
        AxisMarks(values: .stride(by: unit, calendar: cal)) { _ in
          AxisValueLabel(format: granularity == .month ? .appDate.month(.abbreviated) : granularity == .week ? .appDate.month(.abbreviated).day() : .appDate.weekday(.narrow), centered: true)
            .font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
      }
      .chartYAxis {
        AxisMarks(values: .automatic(desiredCount: 3)) { _ in
          AxisGridLine(stroke: StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.line)
          AxisValueLabel().font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
      }
      .frame(height: 200)
      if rows.isEmpty {
        Text("No tracked time yet.").font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
    } legend: {
      ForEach(Array(zip(s.domain, s.range)).filter { d in rows.contains { $0.area == d.0 } }, id: \.0) { d in
        InsightLegendDot(color: d.1, label: d.0)
      }
    }
  }

  private func donut(_ totals: [AreaStats.Total], areas: [LifeArea], period: DateInterval) -> some View {
    let s = scale(areas)
    let rows = totals.filter { $0.actual > 0 }.map { (area: name($0.areaId, areas), hours: $0.actual) }
    let sum = max(0.0001, rows.reduce(0) { $0 + $1.hours })
    let title: String = switch granularity {
    case .day: TimeFormat.weekday(period.start, wide: true)
    case .week: "This week"
    case .month: period.start.formatted(.appDate.month(.wide))
    }
    return InsightCard(title: title) {
      HStack(alignment: .center, spacing: 18) {
        ZStack {
          Chart(rows, id: \.area) { r in
            SectorMark(angle: .value("Hours", r.hours), innerRadius: .ratio(0.64), angularInset: 1.5)
              .cornerRadius(3)
              .foregroundStyle(by: .value("Area", r.area))
          }
          .chartForegroundStyleScale(domain: s.domain, range: s.range)
          .chartLegend(.hidden)
          if rows.isEmpty { Circle().strokeBorder(Theme.surface2, lineWidth: 16) }
          VStack(spacing: 0) {
            Text(TimeFormat.duration(hours: rows.reduce(0) { $0 + $1.hours })).font(Theme.Font.number(13, .bold))
            Text("tracked").font(Theme.Font.caption).foregroundStyle(Theme.muted)
          }
        }
        .frame(width: 130, height: 130)
        VStack(alignment: .leading, spacing: 7) {
          ForEach(rows.sorted { $0.hours > $1.hours }, id: \.area) { r in
            HStack(spacing: 7) {
              GoalDot(color: s.range[s.domain.firstIndex(of: r.area) ?? 0], size: 8)
              Text(r.area).font(Theme.Font.ui).lineLimit(1)
              Spacer(minLength: 6)
              Text(Percent.text(r.hours / sum)).font(Theme.Font.number(12, .semibold)).foregroundStyle(Theme.ink2)
            }
          }
          if rows.isEmpty { Text("Nothing yet").font(Theme.Font.body).foregroundStyle(Theme.muted) }
        }
      }
    } legend: { EmptyView() }
    .frame(width: 360)
  }

  private func targets(_ totals: [AreaStats.Total], areas: [LifeArea], week: DateInterval) -> some View {
    let now = AppClock.now
    let elapsed = week.includes(now) ? now.timeIntervalSince(week.start) / week.duration : (now > week.end ? 1 : 0)
    let maxHours = max(1, totals.map { t in max(t.planned, t.actual, areas.first { $0.id == t.areaId }?.weeklyTargetHours ?? 0) }.max() ?? 1)
    return InsightCard(title: "Planned and done, " + (week.includes(now) ? "this week" : TimeFormat.dateRange(week.start, week.end.addingTimeInterval(-1)))) {
      VStack(spacing: 10) {
        ForEach(totals) { t in
          let area = areas.first { $0.id == t.areaId }
          let color = area.map { Theme.goal($0.colorIndex).solid } ?? Theme.planned
          HStack(spacing: 12) {
            GoalDot(color: color)
            Text(area?.name ?? "Unassigned").font(Theme.Font.uiMedium).frame(width: 110, alignment: .leading).lineLimit(1)
            GeometryReader { geo in
              ZStack(alignment: .leading) {
                Capsule().fill(Theme.surface2)
                Capsule().fill(Theme.surface3).frame(width: max(0, geo.size.width * t.planned / maxHours))
                Capsule().fill(color).frame(width: max(t.actual > 0 ? 6 : 0, geo.size.width * t.actual / maxHours)).padding(.vertical, 2)
                if let target = area?.weeklyTargetHours, target > 0 {
                  RoundedRectangle(cornerRadius: 1).fill(Theme.ink).frame(width: 2, height: 14)
                    .offset(x: min(geo.size.width - 2, geo.size.width * target / maxHours))
                }
              }
            }
            .frame(height: 10)
            Text(TimeFormat.progress(doneHours: t.actual, plannedHours: t.planned)).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
              .lineLimit(1).fixedSize().frame(width: 250, alignment: .trailing)
            Group {
              if let target = area?.weeklyTargetHours, target > 0 {
                switch AreaStats.status(actual: t.actual, target: target, elapsedFraction: elapsed) {
                case .on: StatusPill(text: "On", tone: .ok)
                case .under: StatusPill(text: "Under", tone: .warn)
                case .over: StatusPill(text: "Over", tone: .bad)
                }
              } else if area == nil {
                Button("Assign") { assigning = true }.buttonStyle(.ds(.secondary, size: .small))
                  .popover(isPresented: $assigning, arrowEdge: .bottom) { AssignAreaPopover() }
              } else {
                Text("–").foregroundStyle(Theme.faint)
              }
            }
            .frame(width: 70, alignment: .trailing)
          }
        }
      }
    } legend: {
      InsightLegendDot(color: Theme.surface3, label: "Planned")
      InsightLegendDot(color: Theme.ink2, label: "Done")
      InsightLegendDot(color: Theme.ink, label: "Target")
    }
  }
}

/// Goal picker for unassigned time: set each goal's life area.
struct AssignAreaPopover: View {
  @EnvironmentObject var store: DataStore
  var body: some View {
    let goals = store.goals.sorted { ($0.areaId == nil ? 0 : 1, $0.title) < ($1.areaId == nil ? 0 : 1, $1.title) }
    VStack(alignment: .leading, spacing: 0) {
      Text("Assign goals to areas").font(Theme.Font.uiStrong).padding(.bottom, 8)
      ForEach(goals) { g in
        HStack(spacing: 8) {
          GoalDot(color: Theme.goal(g.colorIndex).solid)
          Text(g.title).font(Theme.Font.ui).lineLimit(1)
          Spacer(minLength: 12)
          Picker(
            "Area",
            selection: Binding(
              get: { g.areaId },
              set: { id in
                var copy = g
                copy.areaId = id
                store.upsert(copy, in: \.goals)
              })
          ) {
            Text("None").tag(UUID?.none)
            ForEach(store.settings.areas) { Text($0.name.menuTitle(18)).tag(Optional($0.id)) }
          }
          .accessibilityLabel("Area for \(g.title)")
          .dsMenu()
        }
        .frame(height: 32)
      }
      if goals.isEmpty { Text("No goals yet").foregroundStyle(Theme.muted) }
    }
    .padding(16)
    .frame(width: 320)
    .doBearAppearance()
  }
}

/// Name, colour, order and weekly target per life area.
struct AreasEditor: View {
  @EnvironmentObject var store: DataStore
  let close: () -> Void
  @State private var areas: [LifeArea] = []
  var body: some View {
    SheetChrome(title: "Life areas", width: 520, close: close, draft: true) {
      VStack(spacing: 0) {
        ForEach($areas) { $area in
          HStack(spacing: 10) {
            Menu {
              ForEach(0..<8, id: \.self) { i in Button(Theme.goalColorNames[i]) { area.colorIndex = i } }
            } label: {
              Circle().fill(Theme.goal(area.colorIndex).solid).frame(width: 14, height: 14)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().help("Colour").accessibilityLabel("Colour")
            TextField("Area", text: $area.name).fieldWell(height: 28)
            ValueStepper(
              text: area.weeklyTargetHours.map { TimeFormat.duration(hours: $0) + " a week" } ?? "No target",
              atMin: area.weeklyTargetHours == nil, atMax: (area.weeklyTargetHours ?? 0) >= 80,
              decrement: {
                let v = (area.weeklyTargetHours ?? 0) - 1
                area.weeklyTargetHours = v <= 0 ? nil : v
              },
              increment: { area.weeklyTargetHours = min(80, (area.weeklyTargetHours ?? 0) + 1) })
            IconButton("chevron.up", label: "Move up", size: 22) { move(area.id, -1) }.disabled(area.id == areas.first?.id)
            IconButton("trash", label: "Delete", size: 22) { areas.removeAll { $0.id == area.id } }
          }
          .frame(height: 42)
        }
        HStack {
          LinkButton(title: "Add area") {
            areas.append(LifeArea(name: "", colorIndex: areas.count % 8, order: areas.count))
          }
          Spacer()
        }
        .padding(.top, 8)
      }
    } footer: {
      Button("Cancel", action: close).buttonStyle(.ds(.secondary))
      Button("Save") {
        let cleaned = areas.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }.enumerated().map { i, a in
          var c = a
          c.order = i
          return c
        }
        store.updateSettings { $0.lifeAreas = cleaned }
        close()
      }
      .buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
    }
    .onAppear { areas = store.settings.areas }
  }
  private func move(_ id: UUID, _ delta: Int) {
    guard let i = areas.firstIndex(where: { $0.id == id }), i + delta >= 0, i + delta < areas.count else { return }
    areas.swapAt(i, i + delta)
  }
}

/// Shared card chrome for the round 5b Insights sections (matches InsightsView's ChartCard).
struct InsightCard<Content: View, Legend: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content
  @ViewBuilder var legend: () -> Legend
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text(title).font(Theme.Font.uiStrong)
        Spacer()
        HStack(spacing: 12) { legend() }
      }
      content()
    }
    .padding(18)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .surface(radius: Theme.Radius.xl)
  }
}

struct InsightLegendDot: View {
  let color: Color
  let label: String
  var body: some View {
    HStack(spacing: 5) {
      RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
      Text(label).font(.system(size: 11.5)).foregroundStyle(Theme.muted)
    }
  }
}
