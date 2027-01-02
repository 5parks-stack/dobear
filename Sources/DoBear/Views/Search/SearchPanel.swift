import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

extension SearchKind {
  var symbol: String {
    switch self {
    case .task: "checklist"
    case .reminder: "bell"
    case .block: "calendar"
    case .event: "calendar"
    case .goal: "target"
    case .milestone: "flag"
    case .note: "note.text"
    case .journal: "book.closed"
    case .feedback: "text.bubble"
    }
  }
}

@MainActor enum SearchData {
  private struct Key: Equatable { let revision: Int; let events: Int }
  // A released store’s address can be reused with the same revision and clock.
  private static weak var owner: AppEnvironment?
  private static func key(for env: AppEnvironment) -> Key {
    if owner !== env {
      owner = env
      cachedKey = nil
      countKey = nil
    }
    return Key(revision: env.store.revision, events: env.eventsRevision)
  }

  private static var cachedKey: Key?
  private static var cachedItems: [SearchItem] = []
  private static var countKey: (Key, Int)?
  private static var counts: [String: Int] = [:]

  /// The search index, rebuilt only when the store revision or the event list changes
  /// (private calendar ids live in settings, so they are covered by the store revision).
  /// Shared by ⌘K, Tasks, Notes, Journal search and the sidebar smart lists.
  static func items(_ env: AppEnvironment) -> [SearchItem] {
    let key = key(for: env)
    if key == cachedKey { return cachedItems }
    cachedItems = Perf.measure("SearchIndex.build") {
      SearchIndex.build(data: env.store.data, events: env.events, privateCalendarIds: env.store.settings.ai.privateCalendarIds)
    }
    cachedKey = key
    return cachedItems
  }

  /// Memoised count of the open tasks a smart list shows, per data revision and minute (queries like `overdue` depend on the clock).
  static func count(_ query: String, env: AppEnvironment) -> Int {
    let key = key(for: env)
    let minute = Int(AppClock.now.timeIntervalSinceReferenceDate / 60)
    if countKey.map({ $0.0 != key || $0.1 != minute }) ?? true { counts = [:]; countKey = (key, minute) }
    if let c = counts[query] { return c }
    let c = Perf.measure("SmartList.count") {
      SearchIndex.taskList(query, items: items(env), goals: env.store.goals, now: env.searchNow, calendar: env.calendar, clock: AppClock.now).filter { !$0.done }.count
    }
    counts[query] = c
    return c
  }
}

/// ⌘K: one field over everything, grouped by type, keyboard-first.
struct SearchPanel: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  @State var text = ""
  @State var chips: [String] = []
  @State private var selection = 0
  @FocusState private var focused: Bool

  private var query: String { (chips + [text]).joined(separator: " ").trimmingCharacters(in: .whitespaces) }
  private var askCoach: Bool { store.settings.ai.enabled && !text.trimmingCharacters(in: .whitespaces).isEmpty }

  private var results: [SearchItem] {
    guard !query.isEmpty else { return [] }
    return SearchIndex.search(query, items: SearchData.items(env), goals: store.goals, now: env.searchNow, calendar: env.calendar, clock: AppClock.now)
  }
  /// Groups in a fixed order, a handful per group unless a type is chosen.
  private func groups(_ list: [SearchItem]) -> [(SearchKind, [SearchItem])] {
    let cap = chips.contains { $0.hasPrefix("type:") } ? 30 : 5
    let order = SearchKind.allCases
    return order.compactMap { kind in
      let hits = list.filter { $0.kind == kind }
      return hits.isEmpty ? nil : (kind, Array(hits.prefix(cap)))
    }
  }

  var body: some View {
    let grouped = groups(results)
    let flat = grouped.flatMap(\.1)
    let offset = askCoach ? 1 : 0
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.muted)
        TextField("Search tasks, events, notes, journal…", text: $text)
          .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
          .onSubmit { activate(selection, flat: flat, offset: offset) }
          .onKeyPress(.downArrow) {
            selection = min(selection + 1, flat.count + offset - 1)
            return .handled
          }
          .onKeyPress(.upArrow) {
            selection = max(selection - 1, 0)
            return .handled
          }
          .onKeyPress(.delete) {
            guard text.isEmpty, !chips.isEmpty else { return .ignored }
            chips.removeLast()
            return .handled
          }
        Text("esc").font(Theme.Font.micro).foregroundStyle(Theme.faint)
      }
      .padding(.horizontal, 16).padding(.vertical, 14)
      FilterBar(chips: $chips)
        .padding(.horizontal, 14).padding(.bottom, 10)
      Hairline()
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            if askCoach {
              row(index: 0) {
                HStack(spacing: 10) {
                  CoachMark(size: 15, mood: .for(context: .chatIdle)).frame(width: 22)
                  Text("Ask Coach: ").font(Theme.Font.ui).foregroundStyle(Theme.accentText)
                    + Text(text).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
                  Spacer()
                  Text("⌘J").font(Theme.Font.micro).foregroundStyle(Theme.faint)
                }
              } action: { askCoachNow() }
              .id(0)
            }
            if query.isEmpty {
              suggestions
            } else if flat.isEmpty && !askCoach {
              EmptyState(symbol: "magnifyingglass", title: "No results")
            }
            ForEach(grouped, id: \.0) { kind, items in
              SectionHeader(title: kind.title).padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 2)
              ForEach(items) { item in
                let index = (flat.firstIndex(of: item) ?? 0) + offset
                row(index: index) { SearchResultRow(item: item) } action: { open(item) }
                  .contextMenu { ItemMenu(item: item) }
                  .id(index)
              }
            }
          }
          .padding(6)
        }
        .frame(maxHeight: 420)
        .onChange(of: selection) { withAnimation(DS.animation(Theme.Motion.hover)) { proxy.scrollTo(selection) } }
      }
      Hairline()
      HStack(spacing: 14) {
        hint("↑↓", "Move")
        hint("↩", "Open")
        hint("Right-click", "Actions")
        Spacer()
        Text("\(flat.count) \(flat.count == 1 ? "result" : "results")").font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.faint)
      }
      .padding(.horizontal, 14).frame(height: 30)
    }
    .frame(width: 640)
    .background(Theme.raised, in: RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.sheet, style: .continuous).strokeBorder(Theme.line2))
    .shadow(color: .black.opacity(0.35), radius: 40, y: 16)
    .onAppear {
      // Another field may hold the cursor ("Add a task" on Today); it must not get what is typed here.
      NSApp.keyWindow?.makeFirstResponder(nil)
      DispatchQueue.main.async { focused = true }
      if !ws.searchSeed.isEmpty {
        let parts = FilterTokens.split(ws.searchSeed)
        chips = parts.chips
        text = parts.text
        ws.searchSeed = ""
      }
    }
    .onExitCommand { ws.searchOpen = false }
    .onChange(of: text) { _, new in
      selectFirst()
      // A finished token turns into a chip.
      guard new.hasSuffix(" ") else { return }
      var words = new.split(whereSeparator: \.isWhitespace).map(String.init)
      guard let last = words.last, SearchQuery.isToken(last, now: AppClock.now) else { return }
      words.removeLast()
      chips = FilterTokens.adding(last, to: chips)
      text = words.joined(separator: " ") + (words.isEmpty ? "" : " ")
    }
    .onChange(of: chips) { selectFirst() }
  }

  private var suggestions: some View {
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(title: "Try").padding(.top, 8)
      FlowLayout(spacing: 6) {
        ForEach(["is:overdue", "due:this-week", "is:unscheduled", "type:note", "type:feedback", "has:reminder", "on:today"], id: \.self) { t in
          Button { chips = FilterTokens.adding(t, to: chips) } label: { Chip(text: t, style: .outlined) }
            .buttonStyle(RowButtonStyle(radius: 12))
        }
      }
      if !store.settings.smartListsOrDefault.isEmpty {
        SectionHeader(title: "Smart lists").padding(.top, 8)
        ForEach(store.settings.smartListsOrDefault) { list in
          Button {
            ws.searchOpen = false
            ws.openSmartList(list, env: env)
          } label: {
            HStack(spacing: 10) {
              Image(systemName: list.symbol).font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 22)
              Text(list.name).font(Theme.Font.ui).foregroundStyle(Theme.ink)
              Spacer()
              Text(list.query).font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
          }
          .buttonStyle(RowButtonStyle(radius: 7))
        }
      }
    }
    .padding(.horizontal, 6).padding(.bottom, 8)
  }

  private func row<Content: View>(index: Int, @ViewBuilder _ content: () -> Content, action: @escaping () -> Void) -> some View {
    let selected = index == selection
    return Button(action: action) {
      content()
        .padding(.horizontal, 8).frame(minHeight: 36).contentShape(Rectangle())
        .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
    .buttonStyle(RowButtonStyle(radius: 7, hoverFill: selected ? .clear : Theme.hover))
    .onHover { if $0 { selection = index } }
  }

  private func hint(_ key: String, _ label: String) -> some View {
    HStack(spacing: 4) {
      Text(key).font(Theme.Font.micro).foregroundStyle(Theme.muted)
      Text(label).font(Theme.Font.micro).foregroundStyle(Theme.faint)
    }
  }

  /// Return opens the best match. It asks Coach only when nothing matches or the text is a question.
  private func selectFirst() {
    selection = askCoach && !results.isEmpty && !text.trimmingCharacters(in: .whitespaces).hasSuffix("?") ? 1 : 0
  }

  private func activate(_ index: Int, flat: [SearchItem], offset: Int) {
    if askCoach && index == 0 { return askCoachNow() }
    let i = index - offset
    guard flat.indices.contains(i) else { return }
    open(flat[i])
  }

  /// Tasks open in the Tasks tab, like their names everywhere else.
  private func open(_ item: SearchItem) {
    ws.searchOpen = false
    if case .task(let id)? = DetailTarget(item) { ws.openTask(id, env: env) } else { ws.open(item) }
  }

  private func askCoachNow() {
    CoachProactive.shared.pendingQuestion = text.trimmingCharacters(in: .whitespaces)
    ws.searchOpen = false
    withAnimation(DS.animation(Theme.Motion.spring)) { env.screen = .coach }
  }
}

/// One search hit: kind mark, title, goal and date, a trailing status.
struct SearchResultRow: View {
  let item: SearchItem
  @EnvironmentObject var store: DataStore
  var body: some View {
    let goal = store.goal(item.goalId)
    HStack(spacing: 10) {
      Image(systemName: item.done && (item.kind == .task || item.kind == .reminder) ? "checkmark.circle.fill" : item.kind.symbol)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(goal.map { Theme.goal($0.colorIndex).solid } ?? Theme.muted)
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 1) {
        Text(item.title).font(Theme.Font.ui).foregroundStyle(item.done && item.kind != .feedback ? Theme.muted : Theme.ink)
          .strikethrough(item.done && (item.kind == .task || item.kind == .reminder || item.kind == .block))
          .lineLimit(1)
        let detail = subtitle(goal)
        if !detail.isEmpty {
          Text(detail).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
      }
      Spacer(minLength: 8)
      if item.pinned { Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.faint) }
      if item.hasReminder { Image(systemName: "bell").font(.system(size: 9)).foregroundStyle(Theme.faint) }
      if let mood = item.mood { Circle().fill(JournalMood.color(mood)).frame(width: 8, height: 8) }
      trailing
    }
  }
  private func subtitle(_ goal: Goal?) -> String {
    var parts: [String] = []
    if let goal, item.kind != .goal { parts.append(goal.title) }
    switch item.kind {
    case .feedback, .note, .journal:
      let body = item.body.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
      if !body.isEmpty && item.kind == .feedback { parts.append(body) }
      if let d = item.scheduled { parts.append(TimeFormat.date(d)) }
    case .event:
      if !item.body.isEmpty { parts.append(item.body.trimmingCharacters(in: .whitespaces)) }
    default:
      if let m = item.minutes, item.kind != .goal, item.kind != .milestone { parts.append(TimeFormat.duration(minutes: m)) }
    }
    return parts.joined(separator: " · ")
  }
  @ViewBuilder private var trailing: some View {
    let today = AppCalendar.today(now: AppClock.now)
    if let due = item.due, !item.done, [.task, .reminder, .milestone].contains(item.kind) {
      Text(due < today ? "Overdue" : TimeFormat.day(due))
        .font(Theme.Font.number(11.5, .medium)).foregroundStyle(due < today ? Theme.bad : Theme.muted)
    } else if let s = item.scheduled, [.block, .event].contains(item.kind) {
      Text(TimeFormat.dayTime(s))
        .font(Theme.Font.number(11.5, .regular)).foregroundStyle(Theme.muted)
    }
  }
}

/// The right-click menu for a search item; the same actions as the detail popovers.
struct ItemMenu: View {
  let item: SearchItem
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    Button("Open") { ws.open(item) }
    switch item.kind {
    case .task, .reminder:
      if let t = store.task(item.refId) {
        Button(t.isDone ? "Mark not done" : "Mark done") { TaskActions.toggle(t, store: store) }
        if t.isDone && Workspace.feedbackAllowed(store) {
          Button("Add feedback") { ws.searchOpen = false; ws.feedback = FeedbackTarget(title: t.title, taskId: t.id, goalId: t.goalId) }
        }
        Button("Add note") { ws.searchOpen = false; ws.noteEditor = Note(text: "", taskId: t.id, subjectTitle: t.title, goalId: t.goalId) }
        Divider()
        Button("Delete", role: .destructive) { store.trash(t.id, in: \.tasks, what: "Task") }
      }
    case .block:
      if let b = store.blocks.first(where: { $0.id == item.refId }) {
        if b.completedAt == nil {
          Button("Start focus") { ws.searchOpen = false; env.startFocus(block: b) }
        }
        Button(b.completedAt == nil ? "Mark done" : "Mark not done") { Actions.setDone(b.completedAt == nil, block: b, env: env) }
        if b.completedAt != nil && Workspace.feedbackAllowed(store) {
          Button("Add feedback") {
            ws.searchOpen = false
            ws.feedback = FeedbackTarget(title: b.title, taskId: b.taskId, blockId: b.id, goalId: b.goalId)
          }
        }
        Divider()
        Button(b.taskId == nil ? "Delete" : "Take off calendar", role: .destructive) { BlockActions.unschedule(b, env: env) }
      }
    case .event:
      if let e = env.events.first(where: { $0.id == item.eventId }) {
        Button("Add note") { ws.searchOpen = false; ws.noteEditor = Note(text: "", eventId: e.id, subjectTitle: e.title) }
      }
    case .note:
      if let n = store.notes.first(where: { $0.id == item.refId }) {
        Button(n.pinned ? "Unpin" : "Pin") {
          var c = n
          c.pinned.toggle()
          store.upsert(c, in: \.noteList)
        }
        Divider()
        Button("Delete", role: .destructive) { store.trash(n.id, in: \.noteList, what: "Note") }
      }
    case .feedback:
      if let f = store.feedback.first(where: { $0.id == item.refId }) {
        Button("See history") { ws.searchOpen = false; ws.history = HistoryTarget(title: f.title, goalId: f.goalId) }
        Divider()
        Button("Delete", role: .destructive) { store.trash(f.id, in: \.feedbackList, what: "Feedback") }
      }
    case .journal:
      if let r = store.reflections.first(where: { $0.id == item.refId }) {
        Button("Delete", role: .destructive) { store.trash(r.id, in: \.reflections, what: "Entry") }
      }
    case .goal, .milestone:
      EmptyView()
    }
  }
}

@MainActor enum TaskActions {
  static func toggle(_ task: TaskItem, store: DataStore) { Actions.toggle(task, store: store) }
}
