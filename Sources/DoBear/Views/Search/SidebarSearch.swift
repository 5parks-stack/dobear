import DoBearCore
import DoBearPlanner
import SwiftUI

/// The sidebar's search well; opens ⌘K search.
struct SidebarSearchField: View {
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    Button { ws.searchOpen = true } label: {
      HStack(spacing: 7) {
        Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .semibold))
        Text("Search").font(Theme.Font.ui)
        Spacer()
        Text("⌘K").font(.system(size: 11, weight: .medium))
      }
      .foregroundStyle(Theme.faint)
      .padding(.horizontal, 9).frame(height: 28)
      .background(Theme.selection, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Search")
  }
}

/// Saved filters pinned under the navigation.
struct SmartListsSection: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    let lists = store.settings.smartListsOrDefault
    if !lists.isEmpty {
      SectionHeader(title: "Smart lists").padding(.horizontal, 9).padding(.top, 18).padding(.bottom, 6)
      ForEach(lists) { list in
        let count = SearchData.count(list.query, env: env)
        let selected = env.screen == .tasks && ws.taskQuery == list.query
        Button { ws.openSmartList(list, env: env) } label: {
          HStack(spacing: 9) {
            Image(systemName: list.symbol).font(.system(size: 12)).frame(width: 16)
              .foregroundStyle(list.query.contains("overdue") && count > 0 ? Theme.bad : Theme.muted)
            Text(list.name).font(Theme.Font.ui).foregroundStyle(selected ? Theme.ink : Theme.ink2).lineLimit(1)
            Spacer(minLength: 4)
            if count > 0 { Text("\(count)").font(Theme.Font.number(11, .medium)).foregroundStyle(Theme.faint) }
          }
          .padding(.horizontal, 9).frame(height: 28)
          .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(RowButtonStyle())
        .contextMenu {
          Button("Remove from sidebar", role: .destructive) {
            let before = store.settings.smartListsOrDefault
            store.updateSettings { s in s.smartLists = s.smartListsOrDefault.filter { $0.id != list.id } }
            DeleteUndo.shared.show("“\(list.name)” removed") { [store] in
              store.updateSettings { s in
                var now = s.smartListsOrDefault
                guard !now.contains(where: { $0.id == list.id }) else { return }
                now.insert(list, at: min(before.firstIndex { $0.id == list.id } ?? now.count, now.count))
                s.smartLists = now
              }
            }
          }
        }
      }
    }
  }
}
