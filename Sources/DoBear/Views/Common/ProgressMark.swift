import DoBearCore
import DoBearPlanner
import SwiftUI

struct MilestonesShelf: View {
  @EnvironmentObject private var store: DataStore
  @EnvironmentObject private var env: AppEnvironment
  var season: Season? = nil
  private func symbol(_ kind: Achievements.Kind) -> String {
    switch kind {
    case .outcome: "target"
    case .shipped: "shippingbox"
    case .reviews: "calendar"
    case .focus: "timer"
    case .range: "calendar.badge.checkmark"
    }
  }
  var body: some View {
    let all = Achievements.earned(store.data, through: AppClock.now, calendar: env.calendar)
    let marks = all.filter { item in
      guard let season else { return true }
      return item.date >= season.start && item.date < season.end
    }
    if !marks.isEmpty {
      VStack(alignment: .leading, spacing: 10) {
        Text("Milestones").font(Theme.Font.heading)
        ForEach(marks) { mark in
          HStack(spacing: 10) {
            Image(systemName: symbol(mark.id)).frame(width: 22).accessibilityHidden(true)
            Text(mark.id.rawValue).font(Theme.Font.uiStrong)
            Text(mark.evidence).font(Theme.Font.ui).foregroundStyle(Theme.muted)
              .lineLimit(1).help(mark.evidence)
            Spacer(minLength: 2)
            Text(mark.date, style: .date).font(Theme.Font.caption).monospacedDigit().fixedSize()
          }
          .accessibilityElement(children: .combine)
          .transition(.opacity)
        }
      }
      .progressMotion(marks.map(\.id))
    }
  }
}
