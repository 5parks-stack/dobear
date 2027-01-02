import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI
import UniformTypeIdentifiers

/// One journal line: a stored reflection, or one derived from a focus-session or task note.
struct JournalItem: Identifiable {
  enum Kind: String, CaseIterable, Identifiable {
    case daily = "Daily review", weekly = "Weekly review", focus = "Focus session", note = "Note", coach = "Coach", recap = "Season recap"
    case morning = "Morning intention", evening = "Evening reflection", custom = "Custom", free = "Entry"
    var id: String { rawValue }
  }
  let id: UUID
  let kind: Kind
  let date: Date
  let text: String
  let goalIds: [UUID]
  let taskId: UUID?
  let blockId: UUID?
  var reflection: Reflection? = nil

  @MainActor func open(_ env: AppEnvironment) {
    if let reflection { Workspace.shared.journalEditor = reflection }
    else if let taskId { Workspace.shared.openTask(taskId, env: env) }
    else if let blockId { NoteLinks.open(.block(blockId), env: env) }
    else if let goal = goalIds.first { Workspace.shared.detail = .goal(goal) }
    else { env.go(.week); env.selectedDate = date }
  }
}

@MainActor
enum Journal {
  /// Every journal entry, newest first. Reviews and focus-session notes appear automatically.
  private static var cache: (ObjectIdentifier, Int, [JournalItem])?
  /// Memoised per store revision: the journal body used to rebuild (and re-sort) this twice per render.
  static func items(_ store: DataStore) -> [JournalItem] {
    if let c = cache, c.0 == ObjectIdentifier(store), c.1 == store.revision { return c.2 }
    let out = Perf.measure("Journal.items") { build(store) }
    cache = (ObjectIdentifier(store), store.revision, out)
    return out
  }
  private static func build(_ store: DataStore) -> [JournalItem] {
    var out = [JournalItem]()
    for r in store.reflections {
      let base: JournalItem.Kind =
        switch r.templateKind {
        case .morning: .morning
        case .evening: .evening
        case .custom: .custom
        case .weekly: .weekly
        case .free: .free
        case nil:
          switch r.kind {
          case .daily: .daily
          case .weekly: .weekly
          case .note: .note
          case .seasonRecap: .recap
          }
        }
      let kind: JournalItem.Kind = r.writtenByCoach ? .coach : r.sessionId != nil ? .focus : base
      var goals = r.goalId.map { [$0] } ?? []
      if goals.isEmpty { goals = Array(r.goalRatings.keys) }
      let task = store.linkedTask(r.taskId)
      if goals.isEmpty, let id = task?.goalId { goals = [id] }
      goals.removeAll { store.linkedGoal($0) == nil }
      out.append(.init(id: r.id, kind: kind, date: r.date, text: JournalText.full(r, custom: store.settings.journalCustomPrompts ?? []), goalIds: goals, taskId: task?.id,
                       blockId: store.block(r.blockId)?.id, reflection: r))
    }
    let journaled = Set(store.reflections.compactMap(\.sessionId))
    for s in store.sessions where !(s.note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !journaled.contains(s.id) {
      let task = store.linkedTask(s.taskId), block = store.block(s.blockId)
      let goal = store.linkedGoal(s.goalId ?? task?.goalId ?? block?.goalId)
      out.append(.init(id: s.id, kind: .focus, date: s.end ?? s.start, text: s.title + "\n" + (s.note ?? ""),
                       goalIds: goal.map { [$0.id] } ?? [], taskId: task?.id, blockId: block?.id))
    }
    return out.sorted { $0.date > $1.date }
  }
}

/// Text of an entry including its template answers.
enum JournalText {
  static func full(_ r: Reflection, custom: [String] = []) -> String {
    let fields = JournalTemplateInfo.fields(r.templateKind ?? .free, custom: custom)
    var parts: [String] = []
    let answers = r.answers ?? [:]
    for f in fields { if let a = answers[f.id], !a.isEmpty { parts.append(f.short + ": " + a) } }
    for (k, v) in answers.sorted(by: { $0.key < $1.key }) where k != "prompt" && !fields.contains(where: { $0.id == k }) && !v.isEmpty {
      parts.append(k + ": " + v)
    }
    if !r.text.isEmpty { parts.append(r.text) }
    return parts.joined(separator: "\n")
  }
}

// MARK: - Mood and templates

enum JournalMood {
  static func color(_ m: Int) -> Color {
    switch m {
    case 1: Theme.bad
    case 2: Theme.warn
    case 3: Theme.goal(7).solid
    case 4: Theme.goal(6).solid
    default: Theme.ok
    }
  }
  static func label(_ m: Int) -> String { ["Rough", "Low", "Okay", "Good", "Great"][max(1, min(5, m)) - 1] }
  static let emotions = ["Calm", "Focused", "Proud", "Tired", "Anxious", "Frustrated"]
  /// The six choices plus anything an older entry already holds, so it can still be read and removed.
  static func choices(_ stored: [String]?) -> [String] { emotions + (stored ?? []).filter { !emotions.contains($0) } }
}

struct TemplateField: Identifiable, Hashable {
  let id: String
  let prompt: String
  let short: String
}

enum JournalTemplateInfo {
  static func title(_ t: JournalTemplate) -> String {
    switch t {
    case .free: "Free entry"
    case .morning: "Morning intention"
    case .evening: "Evening reflection"
    case .weekly: "Weekly review"
    case .custom: "Custom"
    }
  }
  static let defaultCustom = ["What happened?", "What’s first this week?", "What can you drop?"]
  static func fields(_ t: JournalTemplate, custom: [String]) -> [TemplateField] {
    switch t {
    case .free: []
    case .morning:
      [TemplateField(id: "topThing", prompt: "Today’s Top Thing", short: "Top Thing"),
       TemplateField(id: "gratitude", prompt: "Grateful for", short: "Grateful"),
       TemplateField(id: "feelGoodIf", prompt: "Today’s one thing", short: "One thing")]
    case .evening:
      [TemplateField(id: "win", prompt: "A win", short: "Win"),
       TemplateField(id: "blocker", prompt: "A blocker", short: "Blocker"),
       TemplateField(id: "lesson", prompt: "A lesson", short: "Lesson")]
    case .weekly:
      [TemplateField(id: "moved", prompt: "What moved forward", short: "Moved"),
       TemplateField(id: "stuck", prompt: "What got stuck", short: "Stuck"),
       TemplateField(id: "next", prompt: "Next week’s focus", short: "Next")]
    case .custom:
      (custom.isEmpty ? defaultCustom : custom).enumerated().map { TemplateField(id: "c\($0.offset)", prompt: $0.element, short: $0.element) }
    }
  }
  static func kind(_ t: JournalTemplate) -> ReflectionKind { t == .weekly ? .weekly : t == .evening ? .daily : .note }
}

// MARK: - Day context

/// What happened on a day, from the store and the calendar.
struct DayContext {
  var done: [TaskItem] = []
  var focusMinutes = 0
  var sessions: [FocusSession] = []
  var meetings: [ExternalEvent] = []
  var feedback: [TaskFeedback] = []
  var isEmpty: Bool { done.isEmpty && focusMinutes == 0 && meetings.isEmpty && feedback.isEmpty }

  @MainActor static func make(_ day: Date, env: AppEnvironment) -> DayContext {
    let cal = env.calendar
    let store = env.store
    var c = DayContext()
    // QA: grouped by day once per store revision. Filtering every task with `isDate` per day card took ~1 s
    // per Journal render at a few months of data.
    let index = byDay(store, calendar: cal)
    let key = cal.startOfDay(for: day)
    c.done = index.done[key] ?? []
    c.sessions = index.sessions[key] ?? []
    // A long pause can span several midnights. Keep the note on the start day only.
    let before = index.overnight.filter { $0.start < key && ($0.end ?? key) > key }
    c.focusMinutes = Int((TimeCredit.focusHours(before + c.sessions, in: cal.dateInterval(of: .day, for: day)) * 60).rounded())
    c.meetings = env.events.filter { !$0.isAllDay && $0.declinedOrCancelled != true && cal.isDate($0.start, inSameDayAs: day) }.sorted { $0.start < $1.start }
    c.feedback = store.feedback.filter { cal.isDate($0.date, inSameDayAs: day) }
    return c
  }

  private static var cache: (ObjectIdentifier, Int, Calendar, done: [Date: [TaskItem]], sessions: [Date: [FocusSession]], overnight: [FocusSession])?
  @MainActor private static func byDay(_ store: DataStore, calendar cal: Calendar) -> (done: [Date: [TaskItem]], sessions: [Date: [FocusSession]], overnight: [FocusSession]) {
    if let c = cache, c.0 == ObjectIdentifier(store), c.1 == store.revision, c.2 == cal { return (c.done, c.sessions, c.overnight) }
    var done: [Date: [TaskItem]] = [:]
    for t in store.tasks { if let at = t.completedAt { done[cal.startOfDay(for: at), default: []].append(t) } }
    var sessions: [Date: [FocusSession]] = [:]
    var overnight: [FocusSession] = []
    for s in store.sessions {
      guard let end = s.end else { continue }
      sessions[cal.startOfDay(for: s.start), default: []].append(s)
      if !cal.isDate(s.start, inSameDayAs: end) { overnight.append(s) }
    }
    cache = (ObjectIdentifier(store), store.revision, cal, done, sessions, overnight)
    return (done, sessions, overnight)
  }
}

// MARK: - Journal screen

struct JournalView: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  @State var query = ""
  @State var chips: [String] = []
  @State private var compact = false
  @State private var stackedTools = false
  @State private var showCalendar = false
  @State private var month = AppClock.now
  @State private var selectedDay: Date?
  @State private var promptOffset = 0
  @AppStorage("journal.promptHiddenDay") private var promptHiddenDay = ""
  @StateObject private var runner = CoachRunner()
  @State private var reflection: SkillResult?

  private var filtered: [JournalItem] {
    let all = Journal.items(store)
    let q = (chips + [query]).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    var list = all
    if !q.isEmpty {
      let hits = SearchIndex.search("type:journal " + q, items: SearchData.items(env), goals: store.goals, now: AppClock.now, calendar: env.calendar)
      let ids = Set(hits.compactMap(\.refId))
      list = all.filter { ids.contains($0.id) || (chips.isEmpty && $0.reflection == nil && $0.text.localizedCaseInsensitiveContains(query)) }
    }
    if let d = selectedDay { list = list.filter { env.calendar.isDate($0.date, inSameDayAs: d) } }
    return list
  }

  @ViewBuilder private func journalTools(iconOnly: Bool) -> some View {
    HStack(spacing: 10) {
      SearchField(text: $query, prompt: "Search journal", width: stackedTools ? nil : (iconOnly ? 150 : 190))
      if store.settings.ai.enabled {
        Button { reflect() } label: {
          HStack(spacing: 6) {
            CoachMark(size: 13)
            if !iconOnly { Text(runner.busy ? "Reflecting…" : "Reflect") }
          }
        }
        .buttonStyle(.ds(.secondary)).disabled(runner.busy).fixedSize()
        .help("Reflect").accessibilityLabel("Reflect")
      }
    }
  }

  var body: some View {
    let list = filtered
    let cal = env.calendar
    let searching = !chips.isEmpty || !query.isEmpty || selectedDay != nil
    // Day-by-day: days with entries, plus the last few days for their context.
    var days = Set(list.map { cal.startOfDay(for: $0.date) })
    if !searching { for i in 0..<4 { days.insert(cal.date(byAdding: .day, value: -i, to: cal.startOfDay(for: AppClock.now))!) } }
    let sortedDays = days.sorted(by: >)
    // Group once (O(n)) instead of filtering the whole list per day card (O(days × n)); order is preserved.
    let byDay = Dictionary(grouping: list) { cal.startOfDay(for: $0.date) }
    let dates = store.reflections.filter { !$0.writtenByCoach }.map(\.date)
    let streak = JournalStreak.current(dates, today: AppClock.now, calendar: cal)
    return ScrollView {
      HStack(alignment: .top, spacing: 24) {
        LazyVStack(alignment: .leading, spacing: 18) {
          PageHeader("Journal", subtitle: Journal.items(store).count == 1 ? "1 entry" : "\(Journal.items(store).count) entries") {
            if !stackedTools {
              ViewThatFits(in: .horizontal) {
                journalTools(iconOnly: false)
                journalTools(iconOnly: true)
              }
            }
            Menu {
              ForEach(JournalTemplate.allCases) { t in
                Button { newEntry(t) } label: { Text(JournalTemplateInfo.title(t)) }
              }
              Divider()
              Button("Export…") { export(list) }
            } label: {
              Label("New entry", systemImage: "plus")
            } primaryAction: { newEntry(suggestedTemplate) }
            .menuStyle(.button).buttonStyle(.ds(.secondary)).fixedSize()
          }
          if stackedTools { journalTools(iconOnly: true) }
          FilterBar(chips: $chips, kinds: [], journal: true)
          if compact {
            DisclosureGroup("Calendar and memories", isExpanded: $showCalendar) {
              if showCalendar {
                calendarPanel(streak: streak, dates: dates)
                  .frame(maxWidth: 360).padding(.top, 12)
              }
            }
            .font(Theme.Font.uiMedium).foregroundStyle(Theme.ink2)
          }
          if let reflection { coachCard(reflection) }
          if !searching && promptHiddenDay != promptDay { promptCard }
          if let d = selectedDay {
            HStack {
              Text(TimeFormat.longDay(d)).font(Theme.Font.uiStrong)
              Button("Show all") { selectedDay = nil }.buttonStyle(.ds(.ghost, size: .small))
            }
          }
          if list.isEmpty && searching {
            Card { EmptyState(symbol: "book.closed", title: "Nothing matches") }
          }
          ForEach(sortedDays, id: \.self) { day in
            Hairline()
            JournalDayCard(day: day, entries: byDay[day] ?? [], showContext: true)
          }
        }
        // Fills the shared page column so the title lines up with Goals, Habits and Insights.
        .frame(maxWidth: .infinity, alignment: .leading)
        if !compact {
          calendarPanel(streak: streak, dates: dates)
            .frame(width: 290).padding(.top, Theme.Layout.headerHeight + 18)
        }
      }
      .pageColumn()
    }
    .onGeometryChange(for: Bool.self) { $0.size.width < 940 } action: { compact = $0 }
    .onGeometryChange(for: Bool.self) { $0.size.width < 620 } action: { stackedTools = $0 }
    .modifier(CoachRunnerPresentation(runner: runner))
  }

  private func calendarPanel(streak: Int, dates: [Date]) -> some View {
    VStack(alignment: .leading, spacing: 16) {
      JournalMonthGrid(month: $month, selected: $selectedDay)
      streakCard(streak: streak, best: JournalStreak.best(dates, calendar: env.calendar))
      OnThisDayPanel()
    }
  }

  private var suggestedTemplate: JournalTemplate {
    let h = AppCalendar.current.component(.hour, from: AppClock.now)
    return h < 11 ? .morning : h >= 17 ? .evening : .free
  }

  /// This day here, not in Greenwich: a prompt hidden in the evening must be back the next morning.
  private var promptDay: String {
    let d = env.calendar.dateComponents([.year, .month, .day], from: AppClock.now)
    return "\(d.year ?? 0)-\(d.month ?? 0)-\(d.day ?? 0)"
  }

  private var promptCard: some View {
    let prompt = JournalPrompts.prompt(for: AppClock.now, offset: promptOffset, calendar: env.calendar)
    return HStack(spacing: 12) {
      Text(prompt).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink)
      Spacer()
      IconButton("arrow.clockwise", label: "Another prompt", size: 26) { promptOffset += 1 }
      Button("Write") {
        var r = Reflection(kind: .note, date: AppClock.now)
        r.template = JournalTemplate.free.rawValue
        r.answers = ["prompt": prompt]
        ws.journalEditor = r
      }
      .buttonStyle(.ds(.secondary, size: .small))
      IconButton("xmark", label: "Hide prompt", size: 24) { promptHiddenDay = promptDay }
    }
    .padding(.horizontal, 16).padding(.vertical, 14)
    .surface()
  }

  private func streakCard(streak: Int, best: Int) -> some View {
    HStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("\(streak)").font(Theme.Font.number(22, .bold)).foregroundStyle(Theme.ink)
        Text(streak == 1 ? "day in a row" : "days in a row").font(Theme.Font.caption).foregroundStyle(Theme.muted)
      }
      Spacer()
      VStack(alignment: .trailing, spacing: 2) {
        Text("\(best)").font(Theme.Font.number(15, .semibold)).foregroundStyle(Theme.ink2)
        Text("best").font(Theme.Font.caption).foregroundStyle(Theme.muted)
      }
    }
    .padding(14).surface()
  }

  private func coachCard(_ r: SkillResult) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        CoachMark(size: 15, mood: .for(context: .weeklyReview))
        Text("This week").font(Theme.Font.uiStrong).foregroundStyle(Theme.accentText)
        Spacer()
        IconButton("xmark", label: "Dismiss", size: 22) { reflection = nil }
      }
      if !r.message.isEmpty { Text(r.message).font(Theme.Font.ui).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
      ForEach(r.recommendations, id: \.self) { p in
        Button {
          var e = Reflection(kind: .note, date: AppClock.now)
          e.template = JournalTemplate.free.rawValue
          e.answers = ["prompt": p]
          ws.journalEditor = e
        } label: {
          HStack { Image(systemName: "arrow.turn.down.right").font(.system(size: 10)); Text(p).font(Theme.Font.ui); Spacer() }
            .foregroundStyle(Theme.accentText).padding(.vertical, 3).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(14)
    .background(Theme.suggestedFill, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.suggestedLine.opacity(0.45)))
  }

  private func reflect() {
    guard store.settings.ai.level(.journal) != .off else {
      env.notice = "Turn on Journal in Settings › Coach."
      return
    }
    let week = env.calendar.dateInterval(of: .weekOfYear, for: AppClock.now)
    runner.prepare(.weeklyReviewSummary, env: env, interval: week) { reflection = $0 }
  }

  private func newEntry(_ t: JournalTemplate) {
    var r = Reflection(kind: JournalTemplateInfo.kind(t), date: AppClock.now)
    r.template = t.rawValue
    ws.journalEditor = r
  }

  func export(_ list: [JournalItem]) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "DoBear Journal.md"
    if panel.runModal() == .OK, let url = panel.url {
      do {
        try list.map {
          "## " + TimeFormat.longDate($0.date, year: true) + " · " + $0.kind.rawValue + "\n\n" + $0.text
        }.joined(separator: "\n\n").write(to: url, atomically: true, encoding: .utf8)
      } catch { env.notice = "Couldn’t export the journal. " + error.localizedDescription }
    }
  }
}

/// One day in the timeline: its entries, then what happened (tasks done, focus, sessions, meetings, feedback).
struct JournalDayCard: View {
  let day: Date
  let entries: [JournalItem]
  @State private var showAllDone = false
  var showContext = true
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    let ctx = DayContext.make(day, env: env)
    let mood = entries.compactMap { $0.reflection?.mood }.first   // the newest, as in the month
    let today = env.calendar.isDate(day, inSameDayAs: AppClock.now)  // lint:ok journal days are calendar days
    if !entries.isEmpty || !ctx.isEmpty || today {
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 8) {
          Text(today ? "Today" : TimeFormat.weekday(day, wide: true)).font(Theme.Font.heading).foregroundStyle(Theme.ink)
          Text(TimeFormat.date(day)).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
          if let mood {
            Text(JournalMood.label(mood)).font(Theme.Font.caption).foregroundStyle(Theme.muted)
          }
          Spacer()
        }
        .contentShape(Rectangle()).onTapGesture { env.go(.week); env.selectedDate = day }
        if !entries.isEmpty {
          VStack(spacing: 0) {
            ForEach(entries) { e in
              JournalEntryRow(entry: e)
                .contentShape(Rectangle())

                .overlay(alignment: .bottom) { if e.id != entries.last?.id { Hairline().padding(.leading, 14) } }
            }
          }
          .surface()
        } else if today {
          Button {
            var r = Reflection(kind: .note, date: AppClock.now)
            r.template = JournalTemplate.free.rawValue
            ws.journalEditor = r
          } label: {
            HStack {
              Text("Write about today…").font(Theme.Font.ui).foregroundStyle(Theme.faint)
              Spacer()
            }
            .padding(14).surface(border: Theme.line).contentShape(Rectangle())
          }
          .buttonStyle(CardButtonStyle())
        }
        if showContext && !ctx.isEmpty { contextStrip(ctx) }
      }
    }
  }

  private func contextLabel(_ title: String, _ value: String? = nil) -> some View {
    HStack(spacing: 6) {
      Text(title).font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
      if let value { Text(value).font(Theme.Font.body).foregroundStyle(Theme.ink2) }
    }
  }

  private func contextStrip(_ c: DayContext) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if c.focusMinutes > 0 { contextLabel("Focus", TimeFormat.duration(minutes: c.focusMinutes)) }
      if !c.done.isEmpty {
        contextLabel("Done")
        ForEach(c.done.prefix(showAllDone ? c.done.count : 4)) { t in
          Button { ws.openTask(t.id, env: env) } label: {
            HStack(spacing: 6) {
              if let goal = store.goal(t.goalId) { GoalDot(goal: goal, size: 6) }
              Text(t.title).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(1)
            }
          }.buttonStyle(.plain)
        }
        if c.done.count > 4 {
          Button(showAllDone ? "Show fewer" : "\(c.done.count - 4) more") { showAllDone.toggle() }.buttonStyle(.ds(.ghost, size: .small))
        }
      }
      if !c.meetings.isEmpty {
        contextLabel("Events")
        ForEach(c.meetings.prefix(4)) { e in
          let hidden = e.isPrivate || store.settings.ai.privateCalendarIds.contains(e.calendarId)
          Button { ws.detail = .event(e.id) } label: {
            Text(TimeFormat.time(e.start) + "  " + (hidden ? "Busy" : e.title)).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(1)
          }.buttonStyle(.plain)
        }
      }
      ForEach(c.sessions.filter { s in !(s.note ?? "").isEmpty && !c.feedback.contains { $0.sessionId == s.id && $0.note == s.note } }) { s in
        Button {
          if let id = s.taskId { ws.openTask(id, env: env) }
          else if let id = s.blockId { NoteLinks.open(.block(id), env: env) }
          else { env.go(.week); env.selectedDate = s.start }
        } label: {
          Text("“\(s.note ?? "")” · \(s.title)").font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(2)
        }.buttonStyle(.plain)
      }
      ForEach(c.feedback) { f in
        HStack(spacing: 6) {
          Image(systemName: f.rating.symbol).font(.system(size: 10)).foregroundStyle(f.rating.tone.solid)
          Button { ws.detail = .feedback(f.id) } label: { Text(f.title + ": " + FeedbackRecall.line(f).prefix(1).lowercased() + FeedbackRecall.line(f).dropFirst()).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1) }.buttonStyle(.plain)
        }
      }
    }
    .padding(.leading, 4)
  }
}

/// Month grid: a dot per day with an entry, tinted by mood.
struct JournalMonthGrid: View {
  @Binding var month: Date
  @Binding var selected: Date?
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let cal = env.calendar
    let interval = cal.dateInterval(of: .month, for: month)!
    let first = interval.start
    let byDay = Dictionary(grouping: store.reflections.filter {
      !$0.writtenByCoach && $0.date >= first && $0.date < interval.end
    }) { cal.startOfDay(for: $0.date) }
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(first.formatted(.appDate.month(.wide).year())).font(Theme.Font.uiStrong)
        Spacer()
        IconButton("chevron.left", label: "Previous month", size: 22) { month = cal.date(byAdding: .month, value: -1, to: month)! }
        IconButton("chevron.right", label: "Next month", size: 22) { month = cal.date(byAdding: .month, value: 1, to: month)! }
      }
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
        // One list for the letters, blanks and days, so no two cells share an id.
        ForEach(MonthGrid.cells(for: month, calendar: cal)) { cell in
          switch cell.content {
          case .weekday(let symbol):
            Text(symbol).font(Theme.Font.micro).foregroundStyle(Theme.faint)
          case .blank:
            Color.clear.frame(height: 30)
          case .day(let day, let number):
            let entries = byDay[day] ?? []
            let mood = entries.sorted { $0.date < $1.date }.compactMap(\.mood).last
            let isSel = selected.map { cal.isDate($0, inSameDayAs: day) } ?? false
            let isToday = cal.isDate(day, inSameDayAs: AppClock.now)
            Button { selected = isSel ? nil : day } label: {
              VStack(spacing: 2) {
                Text("\(number)").font(Theme.Font.number(11, isToday ? .bold : .regular))
                  .foregroundStyle(isToday ? Theme.today : Theme.ink2)
                if let mood { MoodGlyph(level: mood, size: 7) }
                else { Circle().fill(entries.isEmpty ? .clear : Theme.ink2).frame(width: 5, height: 5).frame(height: 7) }
              }
              .frame(maxWidth: .infinity).frame(height: 30)
              .background(
                (mood.map { JournalMood.color($0).opacity(0.16) } ?? .clear),
                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
              )
              .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(isSel ? Theme.ink : .clear, lineWidth: 1.2))
            }
            .buttonStyle(.plain)
          }
        }
      }
      HStack(spacing: 8) {
        ForEach(1...5, id: \.self) { m in
          HStack(spacing: 3) {
            MoodGlyph(level: m, size: 8)
            Text(JournalMood.label(m)).font(Theme.Font.micro).foregroundStyle(Theme.faint)
          }
        }
      }
    }
    .padding(14).surface()
  }
}

/// "On this day": a week, a month and a season ago.
struct OnThisDayPanel: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @ObservedObject var ws = Workspace.shared
  var body: some View {
    let groups = OnThisDay.match(Journal.items(store), date: \.date, today: AppClock.now, calendar: env.calendar)
    VStack(alignment: .leading, spacing: 12) {
      Text("On this day").font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
      if groups.isEmpty {
        Text("Nothing from this day before").font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
      ForEach(groups, id: \.span) { g in
        VStack(alignment: .leading, spacing: 8) {
          SectionHeader(title: g.span.title)
          ForEach(g.items.prefix(2)) { item in
            Button { item.open(env) } label: {
              VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                  if let m = item.reflection?.mood { Circle().fill(JournalMood.color(m)).frame(width: 6, height: 6) }
                  Text(item.kind.rawValue + " · " + TimeFormat.day(item.date))
                    .font(Theme.Font.caption).foregroundStyle(Theme.muted)
                }
                MarkdownText.inline(item.text).font(Theme.Font.body).foregroundStyle(Theme.ink2).lineLimit(4).multilineTextAlignment(.leading)
              }
              .padding(12).frame(maxWidth: .infinity, alignment: .leading)
              .surface()
            }
            .buttonStyle(CardButtonStyle())
          }
        }
      }
    }
  }
}

// MARK: - Shared pieces used elsewhere

/// Note composer with an optional goal link. Embed anywhere for quick-add.
struct JournalComposer: View {
  @EnvironmentObject var store: DataStore
  var goalId: UUID?
  var taskId: UUID?
  var blockId: UUID?
  var placeholder = "Write a note…"
  @State private var note = ""
  @State private var linkGoal: UUID?
  @FocusState private var writing: Bool
  var body: some View {
    VStack(alignment: .trailing, spacing: 10) {
      TextField(placeholder, text: $note, axis: .vertical)
        .textFieldStyle(.plain).font(Theme.Font.bodyLarge).lineLimit(2...6).focused($writing)
        .frame(maxWidth: .infinity, alignment: .leading)
      if writing || !note.isEmpty {
        HStack {
          if taskId == nil {
            JournalGoalPicker(selection: $linkGoal)
          }
          Spacer()
          Button("Save note") {
            var r = Reflection(kind: .note, date: AppClock.now, text: note)
            r.goalId = taskId == nil ? linkGoal : goalId ?? store.task(taskId)?.goalId
            r.taskId = taskId; r.blockId = blockId
            r.template = JournalTemplate.free.rawValue
            withAnimation(DS.animation(Theme.Motion.list)) { store.upsert(r, in: \.reflections) }
            note = ""
          }
          .buttonStyle(.ds(.primary, size: .small))
          .disabled(note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .transition(.opacity)
      }
    }
    .padding(14)
    .surface(border: writing ? Theme.line2 : Theme.line)
    .animation(DS.animation(Theme.Motion.surface), value: writing)
    .onChange(of: goalId, initial: true) { _, value in linkGoal = value }
  }
}

/// Related journal entries for a goal or task detail view.
struct RelatedJournalEntries: View {
  @EnvironmentObject var store: DataStore
  var goalId: UUID?
  var taskId: UUID?
  var limit = 5
  var body: some View {
    let items = Journal.items(store).filter {
      (goalId != nil && $0.goalIds.contains(goalId!)) || (taskId != nil && $0.taskId == taskId)
    }
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(title: "Journal")
      if !items.isEmpty {
        VStack(spacing: 0) {
          ForEach(items.prefix(limit)) { JournalEntryRow(entry: $0, compact: true) }
        }
        .surface()
      }
      JournalComposer(goalId: goalId, taskId: taskId, placeholder: "Add to journal…")
    }
  }
}

struct JournalEntryRow: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  let entry: JournalItem
  var compact = false
  var body: some View {
    let coach = entry.kind == .coach
    let r = entry.reflection
    HStack(alignment: .top, spacing: 14) {
      if coach { CoachMark(size: 15).frame(height: 18) }
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 8) {
          Text(entry.kind.rawValue).font(Theme.Font.uiStrong).foregroundStyle(coach ? Theme.accentText : Theme.ink)
          if let m = r?.mood {
            Text(JournalMood.label(m)).font(Theme.Font.caption).foregroundStyle(Theme.muted)
          }
          if let e = r?.energyLevel {
            Text("Energy \(e)").font(Theme.Font.caption).foregroundStyle(Theme.muted)
          }
          Spacer()
          Text(TimeFormat.time(entry.date))
            .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
        }
        if let prompt = r?.answers?["prompt"], !prompt.isEmpty {
          Text(prompt).font(Theme.Font.body).italic().foregroundStyle(Theme.muted)
        }
        MarkdownText.inline(displayText).font(Theme.Font.ui).foregroundStyle(Theme.ink2).lineSpacing(3)
          .lineLimit(compact ? 3 : 8)
          .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        let chips = linkChips
        if !chips.isEmpty || !(r?.tags ?? []).isEmpty || !(r?.emotions ?? []).isEmpty || !(r?.attachments ?? []).isEmpty {
          FlowLayout(spacing: 5) {
            ForEach(chips) { link in
              Button { NoteLinks.open(link.ref, env: env) } label: {
                Chip(text: link.title, dot: link.dot, symbol: link.symbol, style: .outlined)
              }.buttonStyle(.plain)
            }
            ForEach(r?.emotions ?? [], id: \.self) { Chip(text: $0, style: .outlined) }
            ForEach(r?.tags ?? [], id: \.self) { Chip(text: "#" + $0, style: .outlined) }
            if let n = r?.attachments?.count, n > 0 { Chip(text: "\(n)", symbol: "photo", style: .outlined) }
          }
        }
      }
    }
    .padding(14).contentShape(Rectangle())
    .onTapGesture { entry.open(env) }
  }
  private var displayText: String {
    entry.text
  }
  private struct Target: Identifiable {
    let ref: NoteItemRef
    let title: String
    var dot: Color?
    var symbol: String?
    var id: NoteItemRef { ref }
  }
  private var linkChips: [Target] {
    var out: [Target] = []
    for id in entry.goalIds {
      if let g = store.goal(id) { out.append(Target(ref: .goal(id), title: g.title, dot: Theme.goal(g.colorIndex).solid)) }
    }
    if let t = store.task(entry.taskId) { out.append(Target(ref: .task(t.id), title: t.title, symbol: "checklist")) }
    if let b = store.block(entry.blockId) { out.append(Target(ref: .block(b.id), title: b.title, symbol: "calendar")) }
    if let id = entry.reflection?.eventId, let title = entry.reflection?.eventTitle {
      out.append(Target(ref: .event(id), title: title, symbol: "calendar"))
    }
    return out
  }
}

/// Mood as a 5-step level: ascending bars, the first `level` filled in the mood colour.
struct MoodGlyph: View {
  let level: Int
  var size: CGFloat = 12
  var tint: Color? = nil
  var body: some View {
    let c = tint ?? JournalMood.color(level)
    HStack(alignment: .bottom, spacing: size * 0.12) {
      ForEach(1...5, id: \.self) { i in
        RoundedRectangle(cornerRadius: size * 0.06, style: .continuous)
          .fill(i <= level ? c : c.opacity(0.22))
          .frame(width: size * 0.14, height: size * (0.3 + 0.175 * Double(i - 1)))
      }
    }
    .frame(height: size, alignment: .bottom)
    .accessibilityElement().accessibilityLabel("Mood: " + JournalMood.label(level))
  }
}
