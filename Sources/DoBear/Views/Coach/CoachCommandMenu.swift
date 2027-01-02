import DoBearCore
import SwiftUI

/// One line of the "/" list: a command, or the goal or task a command is for.
struct CoachCommandRow: Identifiable, Equatable {
  let id: String
  let name: String
  var detail = ""
  let command: CoachCommand
  var target: UUID?

  /// The list for what is typed so far. Nil when the field holds an ordinary message.
  @MainActor static func rows(for text: String, store: DataStore) -> [CoachCommandRow]? {
    switch CoachCommand.read(text) {
    case .message: return nil
    case .choosing(let commands):
      let offered = commands.filter { $0 != .planTodayCoach || store.settings.ai.providerChosen == true }
      return offered.map { CoachCommandRow(id: $0.rawValue, name: $0.name, detail: $0.title, command: $0) }
    case .command(let c, let words):
      guard c.picks else { return nil }
      let all: [(UUID, String)] = c == .goal
        ? store.goals.filter { !$0.isDeleted && !$0.archived && !$0.isCompleted && !$0.isPrivate && !store.settings.ai.privateGoalIds.contains($0.id) }.map { ($0.id, $0.title) }
        : CoachBreakdown.biggest(store, named: words).map { ($0.id, $0.title) }
      return all.filter { words.isEmpty || $0.1.localizedCaseInsensitiveContains(words) }.prefix(10)
        .map { CoachCommandRow(id: $0.0.uuidString, name: $0.1, command: c, target: $0.0) }
    }
  }
}

struct CoachCommandMenu: View {
  let rows: [CoachCommandRow]
  let highlighted: Int
  let run: (CoachCommandRow) -> Void
  private static let row: CGFloat = 30

  var body: some View {
    ScrollViewReader { reader in
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          if rows.isEmpty {
            Text("Nothing matches").font(Theme.Font.ui).foregroundStyle(Theme.muted).padding(.horizontal, 10).frame(height: Self.row)
          }
          ForEach(Array(rows.enumerated()), id: \.element.id) { i, r in
            Button { run(r) } label: {
              HStack(spacing: 12) {
                Text(r.name).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(1)
                  .frame(width: r.detail.isEmpty ? nil : 150, alignment: .leading)
                Text(r.detail).font(Theme.Font.ui).foregroundStyle(Theme.muted).lineLimit(1)
                Spacer(minLength: 0)
              }
              .padding(.horizontal, 10).frame(height: Self.row)
              .background(i == highlighted ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
              .contentShape(Rectangle())
            }
            .buttonStyle(RowButtonStyle(radius: 6))
            .accessibilityAddTraits(i == highlighted ? .isSelected : [])
          }
        }
        .padding(4)
      }
      .scrollBounceBehavior(.basedOnSize)
      .onChange(of: highlighted) { _, i in if rows.indices.contains(i) { reader.scrollTo(rows[i].id) } }
    }
    .frame(height: min(CGFloat(max(1, rows.count)) * Self.row + 8, 400))
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    .floating(radius: Theme.Radius.card)
  }
}
