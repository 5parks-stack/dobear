import DoBearCore
import DoBearPlanner
import SwiftUI

/// The inbox's sort and filter, sharing the search token engine with the Tasks screen.
@MainActor enum InboxSorting {
  static let defaultSort = SearchSort.due

  static func apply(_ tasks: [TaskItem], missed: [UUID: Block] = [:], sort: String, filter: String, env: AppEnvironment) -> [TaskItem] {
    let store = env.store
    let sort = SearchSort(rawValue: sort) ?? defaultSort
    let items = tasks.map { t in
      var item = SearchItem(id: "task:" + t.id.uuidString, kind: .task, refId: t.id, title: t.title, body: t.notes, goalId: t.goalId,
                 due: t.dueDate, createdAt: t.createdAt, done: t.isDone, hasReminder: t.reminderId != nil,
                 hasNotes: !t.notes.isEmpty, minutes: t.estimateMinutes, tags: t.tags, energy: t.energy)
      item.missedAfter = missed[t.id]?.end
      return item
    }
    let ordered = SearchIndex.search(filter, items: items, goals: store.goals, now: env.searchNow, calendar: env.calendar,
                                     sort: sort, clock: AppClock.now)
    let byId = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
    let found = ordered.compactMap { $0.refId.flatMap { byId[$0] } }
    // The same order as Plan today.
    let sorted = sort == .due ? env.mostPressing(found, missed: missed) : found
    // Actionable first; locked, skipped-choice and waiting tasks sink (stable, keeps the chosen sort inside each tier).
    let rules = TaskRules.Eligibility(tasks: store.tasks, blocks: store.blocks, goals: store.data.goals, now: AppClock.now, leavePastEventsAlone: store.settings.planner.leavePastEventsAlone)
    func tier(_ t: TaskItem) -> Int {
      switch rules.ineligible(t, allowScheduled: true) {
      case nil: return 0
      case .locked?: return 1
      case .waiting?: return 3
      default: return 2
      }
    }
    return sorted.enumerated().sorted { (tier($0.element), $0.offset) < (tier($1.element), $1.offset) }.map(\.element)
  }
}

/// Adds work whose booked time went by to the Unscheduled card. Drops its word when the card is narrow.
struct ShowMissedBox: View {
  @Binding var on: Bool
  var body: some View {
    ViewThatFits(in: .horizontal) { box(words: true); box(words: false) }
  }
  private func box(words: Bool) -> some View {
    Button { on.toggle() } label: {
      HStack(spacing: 5) {
        Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 12))
        if words { Text("Missed").font(Theme.Font.ui).fixedSize() }
      }
      .foregroundStyle(on ? Theme.ink2 : Theme.muted)
      .padding(.horizontal, 5).frame(height: 24).contentShape(Rectangle())
    }
    .buttonStyle(IconButtonStyle())
    .help(on ? "Hide missed work" : "Show missed work")
    .accessibilityLabel("Show missed").accessibilityAddTraits(on ? .isSelected : [])
  }
}

/// Inbox filter button. Same API as before; opens `FilterPopover` instead of a native menu
/// (inline pickers inside a `Menu` rendered blank tick rows and big gaps).
struct InboxFilterMenu: View {
  @Binding var sort: String
  @Binding var filter: String
  @EnvironmentObject var env: AppEnvironment
  @State private var open = false
  var body: some View {
    let active = !filter.isEmpty
    Button { open.toggle() } label: {
      Image(systemName: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
        .font(.system(size: 11, weight: .semibold)).foregroundStyle(active ? Theme.ink2 : Theme.faint)
        .frame(width: 24, height: 24).contentShape(Rectangle())
    }
    .buttonStyle(IconButtonStyle())
    .help("Sort and filter")
    .popover(isPresented: $open, arrowEdge: .bottom) {
      FilterPopover(
        sort: Binding(get: { SearchSort(rawValue: sort) ?? InboxSorting.defaultSort }, set: { sort = $0.rawValue }),
        chips: Binding(get: { FilterTokens.split(filter).chips }, set: { filter = $0.joined(separator: " ") }),
        sorts: SearchSort.allCases.filter { $0 != .relevance },
        defaultSort: InboxSorting.defaultSort
      ) {
        Button("Open in Tasks") {
          Workspace.shared.taskQuery = ("is:unscheduled is:open " + filter).trimmingCharacters(in: .whitespaces)
          UserDefaults.standard.set(TaskRailKey.all, forKey: TasksPrefs.list)
          open = false
          env.screen = .tasks
        }
        .buttonStyle(.ds(.ghost, size: .small))
      }
    }
  }
}

/// Compact sort + show popover used by the inbox and the Tasks filter bar.
struct FilterPopover<Extra: View>: View {
  @Binding var sort: SearchSort
  @Binding var chips: [String]
  var sorts: [SearchSort] = SearchSort.allCases.filter { $0 != .relevance }
  var defaultSort: SearchSort = .due
  @ViewBuilder var extra: () -> Extra
  @EnvironmentObject var store: DataStore

  init(sort: Binding<SearchSort>, chips: Binding<[String]>, sorts: [SearchSort] = SearchSort.allCases.filter { $0 != .relevance },
       defaultSort: SearchSort = .due, @ViewBuilder extra: @escaping () -> Extra = { EmptyView() }) {
    _sort = sort; _chips = chips; self.sorts = sorts; self.defaultSort = defaultSort; self.extra = extra
  }

  static var presets: [(String, String)] {
    [("Overdue", "is:overdue"), ("This week", "due:this-week"), ("No date", "due:none"), ("15 min or less", "dur<=15")]
  }

  var body: some View {
    let tags = Set(store.tasks.lazy.filter { !$0.isDone }.flatMap(\.tags)).sorted()
    VStack(alignment: .leading, spacing: 12) {
      SectionHeader(title: "Sort")
      SegmentedPills(values: sorts, selection: $sort, stretch: true, size: .small) { $0.title }
      SectionHeader(title: "Show").padding(.top, 2)
      FlowLayout(spacing: 6) {
        ToggleChip(text: "All", on: chips.isEmpty) { chips = [] }
        ForEach(Self.presets, id: \.1) { p in ToggleChip(text: p.0, on: chips.contains(p.1)) { toggle(p.1) } }
        ForEach(store.goals) { g in
          let token = FilterTokens.goalToken(g)
          ToggleChip(text: g.title, dot: Theme.goal(g.colorIndex).solid, on: chips.contains(token)) { toggle(token) }
        }
        ForEach(tags, id: \.self) { t in ToggleChip(text: "#" + t, on: chips.contains("#" + t)) { toggle("#" + t) } }
      }
      Hairline().padding(.top, 2)
      HStack(spacing: 8) {
        Button("Reset") { chips = []; sort = defaultSort }
          .buttonStyle(.ds(.ghost, size: .small))
          .disabled(chips.isEmpty && sort == defaultSort)
        Spacer()
        extra()
      }
    }
    .padding(14)
    .frame(width: 300)
    .doBearAppearance()
  }

  private func toggle(_ token: String) {
    withAnimation(DS.animation(Theme.Motion.snappy)) {
      if chips.contains(token) { chips.removeAll { $0 == token } } else { chips.append(token) }
    }
  }
}

/// A selectable chip (filled when on). Focusable and Space/Return-activatable as a Button.
struct ToggleChip: View {
  let text: String
  var dot: Color? = nil
  let on: Bool
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        if let dot { GoalDot(color: dot, size: 7) }
        Text(text).font(Theme.Font.bodyMedium).lineLimit(1)
      }
      .foregroundStyle(on ? Theme.ink : Theme.ink2)
      .padding(.horizontal, 9).frame(height: 24)
      .background(on ? Theme.selection : hovering ? Theme.hover : .clear, in: Capsule())
      .overlay(Capsule().strokeBorder(on ? Theme.line2 : Theme.line))
      .contentShape(Capsule())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .accessibilityAddTraits(on ? .isSelected : [])
  }
}
