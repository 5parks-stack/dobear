import Charts
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Insights → "Energy": aggregates of the user's own energy tags. No learning.
struct InsightsEnergySection: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var dimension = Dim.goal
  @State private var proposed: Set<String> = []

  enum Dim: String, CaseIterable {
    case goal = "Goals", area = "Areas", title = "Tasks", time = "Time of day"
    var title: String {
      switch self { case .goal: "Energy by goal"; case .area: "Energy by area"; case .title: "Energy by task"; case .time: "Energy by time of day" }
    }
    var value: EnergyReport.Dimension {
      switch self { case .goal: .goal; case .area: .area; case .title: .title; case .time: .timeOfDay }
    }
  }

  private var cal: Calendar { env.calendar }

  var body: some View {
    let samples = EnergyReport.samples(
      tasks: store.tasks, blocks: store.blocks, goals: store.data.goals, reflections: store.reflections)
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Energy").font(Theme.Font.heading).foregroundStyle(Theme.ink)
        Spacer()
        if EnergyReport.hasEnough(samples) {
          SegmentedPills(values: Dim.allCases, selection: $dimension) { $0.rawValue }
        }
      }
      if !EnergyReport.hasEnough(samples) {
        let left = EnergyReport.minimumTagged - samples.count
        Text("Rate \(left) more task\(left == 1 ? "" : "s")").font(Theme.Font.body).foregroundStyle(Theme.muted)
      } else {
        // r7d: one compact card. Strips, drainers and suggestions overlapped the ranking.
        ranking(samples)
      }
    }
  }

  // MARK: Ranking

  private func label(_ r: EnergyReport.Rank) -> (String, Color) {
    if let id = r.goalId, let g = store.goal(id) { return (g.title, Theme.goal(g.colorIndex).solid) }
    if let id = r.areaId, let a = store.settings.areas.first(where: { $0.id == id }) { return (a.name, Theme.goal(a.colorIndex).solid) }
    return (r.label.isEmpty ? "Other" : r.label, Theme.faint)
  }

  private func ranking(_ samples: [EnergyReport.Sample]) -> some View {
    let ranks = EnergyReport.rank(samples, by: dimension.value, calendar: cal)
    let top = Array(ranks.filter { $0.net > 0 }.prefix(4))
    let bottom = Array(ranks.filter { $0.net < 0 }.suffix(4).reversed())
    let scale = max(1, ranks.map { abs($0.net) }.max() ?? 1)
    return InsightCard(title: dimension.title) {
      VStack(alignment: .leading, spacing: 8) {
        SectionHeader(title: "Energising")
        if top.isEmpty { Text("None").font(Theme.Font.body).foregroundStyle(Theme.muted) }
        ForEach(top) { r in row(r, scale: scale) }
        SectionHeader(title: "Draining").padding(.top, 8)
        if bottom.isEmpty { Text("None").font(Theme.Font.body).foregroundStyle(Theme.muted) }
        ForEach(bottom) { r in row(r, scale: scale) }
      }
    } legend: {
      InsightLegendDot(color: Theme.ok, label: "Energising")
      InsightLegendDot(color: Theme.bad, label: "Draining")
    }
  }

  private func row(_ r: EnergyReport.Rank, scale: Double) -> some View {
    let (name, color) = label(r)
    let positive = r.net > 0
    return HStack(spacing: 10) {
      GoalDot(color: color)
      Text(name).font(Theme.Font.ui).lineLimit(1).frame(width: 160, alignment: .leading)
      GeometryReader { geo in
        let w = geo.size.width / 2
        ZStack {
          Rectangle().fill(Theme.line).frame(width: 1)
          RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(positive ? Theme.ok : Theme.bad.opacity(0.85))
            .frame(width: max(4, w * abs(r.net) / scale), height: 8)
            .offset(x: (positive ? 1 : -1) * max(4, w * abs(r.net) / scale) / 2)
        }
        .frame(width: geo.size.width, height: geo.size.height)
      }
      .frame(height: 14)
      Text(String(format: "%+.0f", r.net)).font(Theme.Font.number(12, .semibold)).foregroundStyle(positive ? Theme.okText : Theme.badText)
        .frame(width: 30, alignment: .trailing)
      Text("\(r.energizing)↑ \(r.draining)↓").font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.faint)
        .frame(width: 48, alignment: .trailing)
    }
  }

  // MARK: Heat strips

  private func color(_ avg: Double?) -> Color {
    guard let avg else { return Theme.surface2 }
    if abs(avg) < 0.05 { return Theme.planned }
    return (avg > 0 ? Theme.ok : Theme.bad).opacity(0.3 + 0.7 * min(1, abs(avg)))
  }

  private func strips(_ samples: [EnergyReport.Sample]) -> some View {
    let hours = Dictionary(uniqueKeysWithValues: EnergyReport.byHour(samples, calendar: cal).map { ($0.index, $0) })
    let days = Dictionary(uniqueKeysWithValues: EnergyReport.byWeekday(samples, calendar: cal).map { ($0.index, $0) })
    let names = (0..<7).map { cal.shortWeekdaySymbols[($0 + cal.firstWeekday - 1) % 7] }
    let bestHour = hours.values.filter { $0.count >= 2 }.max { $0.average < $1.average }
    let worstDay = days.values.filter { $0.count >= 2 }.min { $0.average < $1.average }
    return InsightCard(title: "Energy by hour") {
      VStack(alignment: .leading, spacing: 6) {
        Text("By hour").font(Theme.Font.caption).foregroundStyle(Theme.muted)
        HStack(spacing: 2) {
          ForEach(6..<23, id: \.self) { h in
            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(color(hours[h]?.average))
              .frame(height: 22)
              .help(TimeFormat.hourLabel(h) + ": \(hours[h]?.count ?? 0) rated")
          }
        }
        HStack {
          ForEach([6, 9, 12, 15, 18, 21], id: \.self) { h in
            Text(TimeFormat.shortHour(h)).font(Theme.Font.caption).foregroundStyle(Theme.faint)
            if h != 21 { Spacer() }
          }
        }
        Text("By weekday").font(Theme.Font.caption).foregroundStyle(Theme.muted).padding(.top, 10)
        HStack(spacing: 4) {
          ForEach(0..<7, id: \.self) { d in
            VStack(spacing: 4) {
              RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color(days[d]?.average)).frame(height: 22)
              Text(names[d]).font(Theme.Font.caption).foregroundStyle(Theme.faint)
            }
          }
        }
        if let bestHour {
          Text("Best around \(TimeFormat.hourLabel(bestHour.index))."
               + (worstDay.map { " \(cal.weekdaySymbols[($0.index + cal.firstWeekday - 1) % 7])s are lowest." } ?? ""))
            .font(Theme.Font.body).foregroundStyle(Theme.muted).padding(.top, 8)
        }
      }
    } legend: { EmptyView() }
  }

  // MARK: Drainers and suggestions

  private func drainers(_ samples: [EnergyReport.Sample]) -> some View {
    let list = EnergyReport.drainers(samples, blocks: store.blocks, now: AppClock.now, calendar: cal)
    return InsightCard(title: "Draining tasks, still booked") {
      VStack(spacing: 8) {
        if list.isEmpty {
          HStack { Text("None").font(Theme.Font.body).foregroundStyle(Theme.muted); Spacer() }
        }
        ForEach(list.prefix(5)) { d in
          HStack(spacing: 8) {
            Text(d.title).font(Theme.Font.ui).lineLimit(1)
            Spacer()
            Text("Rated draining \(d.drained == 1 ? "once" : "\(d.drained) times"), \(d.scheduled) booked").font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.muted)
          }
        }
      }
    } legend: { EmptyView() }
  }

  private func suggestions(_ samples: [EnergyReport.Sample]) -> some View {
    let horizon = DateInterval(start: AppClock.now, duration: 7 * 86400)
    var input = env.input(horizon)
    let _ = (input.interval = horizon)
    let list = EnergyReport.suggestions(samples, input: input)
    return VStack(spacing: 12) {
      if list.isEmpty {
        Text("No changes needed").font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
      ForEach(list) { s in
        HStack(alignment: .top, spacing: 14) {
          VStack(alignment: .leading, spacing: 6) {
            Text(s.title).font(Theme.Font.uiStrong)
            Text(s.detail).font(Theme.Font.body).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 8)
          let done = proposed.contains(s.id)
          Button(done ? "Proposed" : "Review " + s.actionTitle.lowercased()) {
            env.proposeChangeSet(s.changeSet)
            proposed.insert(s.id)
          }
          .buttonStyle(.ds(done ? .secondary : .primary, size: .small)).disabled(done)
        }
        .padding(16)
        .surface(radius: Theme.Radius.xl)
      }
    }
  }
}
