import DoBearCore
import SwiftUI

/// Pale green "Applied" card for an accepted suggestion: check, title, "Applied", one-line detail.
/// Reusable: the Coach screen's "Recent" section and goal history.
struct AppliedSuggestionCard: View {
  let suggestion: AppliedSuggestion
  var compact = false
  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "checkmark.circle.fill")
        .font(.system(size: compact ? 12 : 14, weight: .semibold))
        .foregroundStyle(Theme.ok)
        .padding(.top, 1)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
          Text(suggestion.title).font(compact ? Theme.Font.uiMedium : Theme.Font.uiStrong).foregroundStyle(Theme.ink)
            .lineLimit(1)
          Spacer(minLength: 6)
          Text("Applied").font(Theme.Font.captionStrong).foregroundStyle(Theme.okText).fixedSize()
        }
        if !suggestion.detail.isEmpty {
          Text(suggestion.detail).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
      }
    }
    .padding(.horizontal, compact ? 10 : 12).padding(.vertical, compact ? 7 : 10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.okSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.lg, style: .continuous))
  }
}

/// Data for the "Recent" applied list: newest first.
@MainActor enum AppliedSuggestions {
  static func recent(_ store: DataStore, limit: Int = 3, goal: UUID? = nil) -> [AppliedSuggestion] {
    AppliedSuggestion.recent(store.data.appliedSuggestions ?? [], limit: limit, goal: goal)
  }
}

/// "Recent" list of applied suggestion cards; empty when there are none.
struct RecentAppliedSuggestions: View {
  var limit = 3
  @EnvironmentObject var store: DataStore
  var body: some View {
    let items = AppliedSuggestions.recent(store, limit: limit)
    if !items.isEmpty {
      VStack(alignment: .leading, spacing: 8) {
        SectionHeader(title: "Recent")
        ForEach(items) { AppliedSuggestionCard(suggestion: $0) }
      }
    }
  }
}

