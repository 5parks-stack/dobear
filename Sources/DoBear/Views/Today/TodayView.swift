import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

extension DayLoad {
  /// The work window that starts on `day` (overnight hours such as 11:00 → 01:00 run past midnight).
  @MainActor init(day: Date, env: AppEnvironment) {
    self.init(day: day, now: AppClock.now, preferences: env.store.settings.planner, blocks: env.store.blocks,
              events: env.input(DateInterval(start: day, duration: 2 * 86400)).events, calendar: env.calendar)
  }
  /// Done, planned and free, in the colours of the Today card's key. Time that has passed unused is the empty end of the bar.
  var segments: [(Double, Color)] {
    [(Double(done), Theme.ok), (Double(planned), Theme.planned), (Double(free), Theme.surface3), (Double(passed), Theme.surface2)].filter { $0.0 > 0 }
  }
}

extension ExternalEvent {
  /// The name to show on screen: "Busy" for a private event or one from a private calendar.
  @MainActor func shownTitle(_ store: DataStore) -> String {
    isPrivate || store.settings.ai.privateCalendarIds.contains(calendarId) ? "Busy" : title
  }
}

extension AppEnvironment {
  /// The work day Today is about: yesterday while inside the after-midnight tail of overnight work hours
  /// (Settings › Work › After midnight). The single definition of "today" for Today, Top Thing, reviews and the inbox.
  @MainActor var todayWorkDay: Date { store.settings.planner.anchorDay(containing: AppClock.now, calendar: calendar) }
  @MainActor func isInTodaysWorkDay(_ date: Date) -> Bool { store.settings.planner.anchorDay(containing: date, calendar: calendar) == todayWorkDay }
  /// The clock searches read, so "overdue" and "today" mean the same there as on Today: the last second of the work day
  /// while inside its after-midnight tail, otherwise now.
  @MainActor var searchNow: Date {
    let now = AppClock.now, next = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: todayWorkDay)) ?? now
    return now < next ? now : next.addingTimeInterval(-1)
  }
  /// The span "today" covers: midnight to midnight, shifted so an overnight window (11:00 → 01:00) stays in one day.
  @MainActor var todaySpan: DateInterval { store.settings.planner.today(at: AppClock.now, calendar: calendar) }
}

struct CapacityCard: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let load = DayLoad(day: env.todayWorkDay, env: env)
    Card {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text("Today").font(Theme.Font.uiStrong)
          Spacer()
          if env.isRestDay(env.todayWorkDay) {
            Text("Rest").font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
          }
          Text(TimeFormat.weekdayDate(env.todayWorkDay))
            .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
          Menu { RestDayMenuItems(day: env.todayWorkDay) } label: {
            MoreIcon()
          }
          .iconMenu().padding(.vertical, -6)
          .help("More")
          .accessibilityLabel("More")
        }
        HStack(alignment: .firstTextBaseline, spacing: 5) {
          if load.isDayOff {
            Text("Day off").font(Theme.Font.number(24)).tracking(-0.4)
          } else {
            Text(TimeFormat.duration(minutes: load.free)).font(Theme.Font.number(24)).tracking(-0.4)
            Text("free of \(TimeFormat.duration(minutes: load.open))").font(Theme.Font.uiMedium).foregroundStyle(Theme.muted)
          }
        }
        .padding(.top, 6)
        StackedBar(segments: load.segments)
          .padding(.top, 10)
        HStack(spacing: 14) {
          legend("Done", Theme.ok)
          legend("Planned", Theme.planned)
          legend("Free", Theme.surface3)
        }
        .padding(.top, 8)
      }
    }
  }
  private func legend(_ title: String, _ color: Color) -> some View {
    HStack(spacing: 5) {
      RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
      Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.muted)
    }
  }
}

struct InboxCard: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var limit = 5
  /// Today's one-screen layout: rows are one line, the count follows the card's height (at most `limit`), and
  /// "Show N more" opens the whole inbox in a popover instead of growing the page.
  var fits = false
  /// Today: tasks already in "Anytime today" (due today, no block) show there, not here.
  var excludeAnytime = false
  @AppStorage("inbox.sort") var inboxSort = InboxSorting.defaultSort.rawValue
  @AppStorage("inbox.filter") var inboxFilter = ""
  /// Today only: beside the calendar the missed blocks are already in view.
  @AppStorage("inbox.missed") private var showMissed = true
  @State var title = ""
  @State private var showAll = false
  @State private var morePopover = false
  @State private var dropping = false
  @State private var returnedTask: UUID?
  @FocusState private var adding: Bool
  @Environment(\.inspectorEmbedded) private var embedded

  static let headerHeight: CGFloat = 44
  static let rowHeight: CGFloat = 34
  static let moreHeight: CGFloat = 32
  static let addHeight: CGFloat = 36
  /// Rows that fit in a card `height` tall, holding back room for "Show N more" when not all fit.
  static func rows(fitting height: CGFloat, total: Int, cap: Int) -> Int {
    let room = height - headerHeight - addHeight - 6
    if total <= cap, CGFloat(total) * rowHeight <= room { return total }
    return max(0, min(cap, Int((room - moreHeight) / rowHeight)))
  }

  /// The sidebar's "Unscheduled" smart list (the same name as this card).
  static func openUnscheduled(_ env: AppEnvironment) {
    let id = UUID(uuidString: "5A000000-0000-0000-0000-000000000003")!
    let list = env.store.settings.smartListsOrDefault.first { $0.id == id }
      ?? SmartList(id: id, name: "Unscheduled", query: "is:unscheduled", symbol: "calendar.badge.plus")
    Workspace.shared.openSmartList(list, env: env)
  }

  /// A task's name: the Tasks tab on Unscheduled (Overdue for missed work), with that task open in the right pane.
  static func openTask(_ id: UUID, missed: Bool = false, env: AppEnvironment) {
    if missed { return Workspace.shared.openTask(id, list: TaskRailKey.overdue, env: env) }
    openUnscheduled(env)
    // After the screen switch, like "I’m stuck".
    DispatchQueue.main.async { Workspace.shared.inspectedTask = id }
  }

  private var allMissed: [UUID: Block] { embedded ? [:] : TaskBuckets.current(env).missed }

  private var items: [TaskItem] {
    let sorted = Self.rows(env: env, missed: showMissed ? allMissed : [:], topThing: embedded, anytime: !excludeAnytime,
                           sort: inboxSort, filter: inboxFilter)
    guard let returned = env.inbox.first(where: { $0.id == returnedTask }) else { return sorted }
    return [returned] + sorted.filter { $0.id != returned.id }
  }

  /// Work with no time ahead of it: unscheduled tasks, plus `missed` ones. `topThing` and `anytime` also list what
  /// Today shows elsewhere; the side panel wants the Top Thing so its count agrees with the sidebar's "Unscheduled".
  static func rows(env: AppEnvironment, missed: [UUID: Block], topThing: Bool, anytime: Bool, sort: String, filter: String) -> [TaskItem] {
    let day = env.todayWorkDay, top = TopThingLogic.today(env)
    let late = missed.isEmpty ? [] : env.store.tasks.filter { missed[$0.id] != nil && !$0.isDone && $0.habitId == nil }
    return InboxSorting.apply(
      (env.inbox + late).filter {
        (topThing || ($0.topThingDay.map { !top.includes($0) } ?? true))
          && (anytime || missed[$0.id] != nil || $0.habitId != nil
            || $0.dueDate.map { env.calendar.isDate($0, inSameDayAs: day) } != true)
      },
      missed: missed, sort: sort, filter: filter, env: env)
  }

  var body: some View {
    let inbox = items
    Group {
      if fits {
        GeometryReader { g in
          if showAll {
            // "Show more" lengthens the list in place; it scrolls inside the card's room instead of opening a pane.
            ScrollView { card(inbox, shown: inbox.count, short: Self.rows(fitting: g.size.height, total: inbox.count, cap: limit)) }
              .frame(height: g.size.height, alignment: .top)
          } else {
            card(inbox, shown: Self.rows(fitting: g.size.height, total: inbox.count, cap: limit))
              .frame(height: g.size.height, alignment: .top)
          }
        }
      } else {
        card(inbox, shown: showAll ? inbox.count : min(limit, inbox.count))
      }
    }
    .overlay {
      if dropping {
        RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous)
          .strokeBorder(Theme.ink2, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
          .background(Theme.surface2.opacity(0.35), in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
          .overlay {
            Label("Unschedule", systemImage: "tray.and.arrow.down")
              .font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
              .padding(.horizontal, 10).frame(height: 26)
              .background(Theme.surface, in: Capsule())
          }
          .transition(.opacity)
          .allowsHitTesting(false)
      }
    }
    .scaleEffect(dropping ? 1.01 : 1)
    .animation(DS.animation(Theme.Motion.spring), value: dropping)
    // Dropping a scheduled block here unschedules it (an undoable ChangeSet); the task returns to the inbox.
    .unscheduleDropTarget(targeted: $dropping) { returnedTask = $0 }
    .onChange(of: inboxFilter) { returnedTask = nil }
    .onChange(of: inboxSort) { returnedTask = nil }
  }

  /// `short`: how many rows show before "Show N more".
  @ViewBuilder private func card(_ inbox: [TaskItem], shown: Int, short: Int? = nil) -> some View {
    if inbox.isEmpty && inboxFilter.isEmpty && allMissed.isEmpty {
      Card(padding: 0) { AllScheduledLine().padding(.horizontal, embedded ? 14 : 18) }
    } else {
      list(inbox, shown: shown, short: short ?? limit)
    }
  }

  private func list(_ inbox: [TaskItem], shown: Int, short: Int) -> some View {
    let missed = allMissed
    return Card(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        if !embedded {
          HStack(spacing: 6) {
            Text("Unscheduled").font(TodayType.card).fixedSize().navLink("Open Unscheduled") { Self.openUnscheduled(env) }
            if inbox.count > shown {
              // The narrowest card has no room for the count; "Show N more" still says it.
              ViewThatFits(in: .horizontal) {
                Text("\(inbox.count)").font(Theme.Font.number(11, .medium)).foregroundStyle(Theme.muted).fixedSize()
                Color.clear.frame(width: 0, height: 0)
              }
            }
            Spacer(minLength: 4)
            ShowMissedBox(on: $showMissed)
            InboxFilterMenu(sort: $inboxSort, filter: $inboxFilter)
            NewTaskButton(compact: true)
          }
          .frame(height: 32).padding(.top, 10).padding(.bottom, 2)
        }
        ForEach(Array(inbox.prefix(shown).enumerated()), id: \.element.id) { index, task in
          InboxRow(task: task, lineLimit: fits ? 1 : 2, missed: missed[task.id])
            .frame(height: fits ? Self.rowHeight : nil)
            .overlay(alignment: .bottom) { Hairline() }
            .dsReveal(index)
        }
        if inbox.count > shown || (showAll && inbox.count > short) {
          Button {
            withAnimation(DS.animation(Theme.Motion.list)) { showAll.toggle() }
          } label: {
            Text(showAll ? "Show less" : "Show \(inbox.count - shown) more").font(Theme.Font.ui).foregroundStyle(Theme.muted)
              .frame(maxWidth: .infinity, minHeight: Self.moreHeight, alignment: .leading)
          }
          .buttonStyle(RowButtonStyle())
          .overlay(alignment: .bottom) { Hairline() }
          .popover(isPresented: $morePopover, arrowEdge: .leading) { allPopover(inbox) }
          // Dragging a row out of the popover: get it out of the way of the drop targets underneath.
          .closesOnTaskDrag($morePopover)
          // Everything fits again (completed rows, taller window): the anchor goes away, so must the flag, or the
          // popover would reopen by itself the next time "Show N more" appears.
          .onDisappear { morePopover = false }
        }
        HStack(spacing: 10) {
          Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.faint)
            .frame(width: 15)
          TextField("Add a task", text: $title)
            .textFieldStyle(.plain).font(Theme.Font.ui).focused($adding)
            .onSubmit {
              let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
              guard !text.isEmpty else { return }
              withAnimation(DS.animation(Theme.Motion.list)) { store.upsert(TaskItem(title: text), in: \.tasks) }
              title = ""
            }
        }
        .frame(height: Self.addHeight)
      }
      .padding(.horizontal, embedded ? 14 : 18).padding(.bottom, embedded ? 2 : 6)
    }
  }

  /// The whole inbox, opened from "Show N more" on Today.
  private func allPopover(_ inbox: [TaskItem]) -> some View {
    let missed = allMissed
    return VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Unscheduled").font(TodayType.card)
        Text("\(inbox.count)").font(Theme.Font.number(11, .medium)).foregroundStyle(Theme.muted)
        Spacer()
        InboxFilterMenu(sort: $inboxSort, filter: $inboxFilter)
      }
      .padding(.horizontal, 16).frame(height: 44)
      Hairline()
      ScrollView {
        VStack(spacing: 0) {
          ForEach(inbox) { task in
            InboxRow(task: task, missed: missed[task.id]).overlay(alignment: .bottom) { Hairline() }
          }
        }
        .padding(.horizontal, 16)
      }
      .frame(maxHeight: 440)
    }
    .frame(width: 360)
    .fixedSize(horizontal: false, vertical: true)
  }
}

struct InboxRow: View {
  let task: TaskItem
  var lineLimit = 2
  /// The booking that went by, when this is missed work.
  var missed: Block? = nil
  @State private var showParts = false
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var hovering = false
  var body: some View {
    let overdue = TaskRules.isOverdue(
      task, workDay: env.todayWorkDay)
    HStack(spacing: 10) {
      Button {
        Actions.setDone(true, task: task, store: store)
      } label: {
        ZStack {
          Circle().strokeBorder(overdue ? Theme.bad : Theme.line2, lineWidth: 1.5)
          if TaskRules.isPartlyDone(task) {
            Circle().trim(from: 0, to: TaskRules.progressFraction(task)).rotation(.degrees(-90)).stroke(Theme.ink2, lineWidth: 2).padding(0.75)
          }
          if hovering {
            Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.muted)
          }
        }
        .frame(width: 15, height: 15)
        .padding(4)
        .contentShape(Circle())   // the whole circle takes the click, not just its outline
      }
      .buttonStyle(.plain).padding(-4).pointerStyle(.link).accessibilityLabel("Complete \(task.title)")
      VStack(alignment: .leading, spacing: 4) {
        Text(task.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(lineLimit)
          .contentShape(Rectangle())
          .onTapGesture { InboxCard.openTask(task.id, missed: missed != nil, env: env) }
          .pointerStyle(.link).accessibilityAddTraits(.isLink)
        if lineLimit > 1 { TaskPartRows(task: task) }
      }
      // Owner parts only: the system split (Progress so far / Remaining) is not a part.
      if lineLimit == 1, let count = TaskProgressLine.partsCount(task) {
        Button("\(count.done) of \(count.total) parts") { showParts.toggle() }
          .buttonStyle(.plain).font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
          .popover(isPresented: $showParts) { TaskPartRows(task: task).padding(12) }
          .closesOnTaskDrag($showParts)
      }
      if TaskRules.isPartlyDone(task) { PartialBadge(progress: TaskRules.progressFraction(task)) }
      Spacer(minLength: 6)
      TodayPriorityStar(task: task, hovering: hovering)
      Text(missed != nil ? "Missed" : overdue ? "Overdue" : TimeFormat.duration(minutes: TaskRules.remainingMinutes(task)))
        .font(Theme.Font.number(12, .regular)).foregroundStyle(overdue || missed != nil ? Theme.bad : Theme.muted)
    }
    .padding(.vertical, 8).padding(.horizontal, 2)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .background(hovering ? Theme.surface2.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    .animation(DS.animation(Theme.Motion.hover), value: hovering)
    .pointerStyle(.grabIdle)
    .contextMenu {
      Button("Open") { InboxCard.openTask(task.id, missed: missed != nil, env: env) }
      MakeTopThingButton(task: task)
      Button("Mark done") { Actions.setDone(true, task: task, store: store) }
      Divider()
      Button("Delete", role: .destructive) { store.trash(task.id, in: \.tasks, what: "Task") }
    }
    .onDrag {
      CalendarDrag.shared.begin(
        // Missed work moves its own booking, so the old one isn't left behind to be planned again.
        missed.map { "block:" + $0.id.uuidString } ?? "task:" + task.id.uuidString, title: task.title,
        minutes: missed?.minutes ?? 15, goalIndex: store.goal(task.goalId)?.colorIndex ?? 7)
    } preview: {
      Text(task.title).font(Theme.Font.uiMedium).padding(.horizontal, 12).frame(height: 30).floating(radius: 8)
        .shadow(color: .black.opacity(0.22), radius: 14, y: 8)
    }
    .taskSwipeActions(task)
  }
}

/// The right-hand inspector beside the week (01-week `.right`).
struct TodayInspector: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @AppStorage("inspector.open.trajectory") private var trajectoryOpen = false
  @AppStorage("inspector.open.inbox") private var inboxOpen = true
  /// One-time: a stored "closed" from before Inbox moved up is opened once; later choices stick.
  @AppStorage("inspector.open.inbox.defaultedOpen") private var inboxDefaultedOpen = false
  @AppStorage("inbox.sort") private var inboxSort = InboxSorting.defaultSort.rawValue
  @AppStorage("inbox.filter") private var inboxFilter = ""
  @AppStorage("inspector.open.habits") private var habitsOpen = false
  @AppStorage("calendar.heatmapHabit") private var habitID = ""
  var body: some View {
    // Keep the next commitment visible even with a full unscheduled list.
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 0) {
        section { CapacityCard() }
        section { TopThingCard() }
        section { UpNextCard() }
        InspectorDisclosure(title: "Unscheduled", summary: "\(inboxCount)", open: $inboxOpen) {
          HStack(spacing: 2) { InboxFilterMenu(sort: $inboxSort, filter: $inboxFilter); NewTaskButton(compact: true) }
        } content: { InboxCard(limit: 5) }
        RecommendationCard()
        if !PinnedMilestonesCard.items(store).isEmpty { section { PinnedMilestonesCard() } }
        let goals = store.goals.filter { $0.seasonId == env.displayedSeason?.id && !$0.isSupportArea }
        if !goals.isEmpty {
          InspectorDisclosure(title: "Goal progress", summary: trajectorySummary(goals), open: $trajectoryOpen) { TrajectoryChips() }
        }
        if !store.habits.isEmpty {
          InspectorDisclosure(
            title: "Habits", summary: store.habits.first { $0.id.uuidString == habitID }?.title ?? "All", open: $habitsOpen
          ) { HabitHeatmapCard() }
        }
      }
      .flatSurfaces()
    }
    .scrollIndicators(.never)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Theme.surface)
    .onAppear {
      if !inboxDefaultedOpen {
        inboxDefaultedOpen = true
        inboxOpen = true
      }
    }
  }

  private func section<C: View>(@ViewBuilder _ content: () -> C) -> some View {
    content()
      .padding(.horizontal, 4).padding(.vertical, 4)
      .overlay(alignment: .bottom) { Hairline().padding(.horizontal, 12) }
  }

  private var inboxCount: Int { env.inbox.count }

  private func trajectorySummary(_ goals: [Goal]) -> String {
    GoalMetrics.summary(goals, env: env)
  }
}

/// A collapsible inspector row: chevron, title and a trailing summary. Collapsed by default; state per row.
struct InspectorDisclosure<Content: View, Tools: View>: View {
  let title: String
  let summary: String
  @Binding var open: Bool
  var tools: () -> Tools
  @ViewBuilder var content: () -> Content
  init(title: String, summary: String, open: Binding<Bool>,
       @ViewBuilder tools: @escaping () -> Tools, @ViewBuilder content: @escaping () -> Content) {
    self.title = title; self.summary = summary; self._open = open; self.tools = tools; self.content = content
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 6) {
      Button {
        withAnimation(DS.animation(Theme.Motion.snappy)) { open.toggle() }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "chevron.right").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
            .rotationEffect(.degrees(open ? 90 : 0))
            .frame(width: 12)
          Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
          Spacer(minLength: 8)
          Text(summary).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted).lineLimit(1)
        }
        .padding(.leading, 16).padding(.trailing, open && Tools.self != EmptyView.self ? 4 : 16).frame(height: 40)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("\(title), \(summary)")
      .accessibilityValue(open ? "Expanded" : "Collapsed")
      if open, Tools.self != EmptyView.self { tools().padding(.trailing, 12).transition(.opacity) }
      }
      if open {
        content()
          .environment(\.inspectorEmbedded, true)
          .padding(.horizontal, 4).padding(.bottom, 6)
          .transition(.opacity)
      }
    }
    .overlay(alignment: .bottom) { Hairline().padding(.horizontal, 12) }
  }
}

// MARK: - Today screen

/// Today, option B: Plan · Focus · Reflect on top; Schedule and the coach line on the left; Habits, Inbox and the
/// trajectory strip on the right. It fits one screen: row counts follow the available height, and the rest is
/// one click away ("N more" opens the Day calendar or a popover). Narrow or very short windows stack and scroll.
struct TodayView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State var planning = false
  @State var step = 0
  @State var picked: Set<UUID> = []
  /// The list in the order the arrows left it. Empty until one is used: DoBear then picks the best hours itself.
  @State private var order: [UUID] = []
  @State private var skipTop = false
  @State private var draftDay: Date?
  @State private var from = Date()
  @State private var until = Date()
  @State private var previousTop: UUID?
  @State private var editingBlock: UUID?
  @State private var editStart = Date()
  @State private var editEnd = Date()
  @State private var preview: ChangeSet?
  @State private var issue: String?
  @State private var variant = 0
  @State private var includeTomorrow = false
  /// Add 10 min breaks was pressed: a new plan gets them too. `unspaced` is the plan before, for Undo breaks.
  @State private var wantsBreaks = false
  @State private var unspaced: ChangeSet?
  @State private var omissions: [String] = []
  @State private var inspected: String?
  @State private var hoveredRow: String?
  @State private var wholeSchedule = false
  /// Inside the calendar shell: the calendar toolbar carries the title.
  var embedded = false

  private struct Entry: Identifiable {
    let id: String
    let start: Date, end: Date
    let title: String
    let block: Block?
    let goal: Goal?
    let hidden: Bool
  }

  /// Below `stackWidth` the three top cards stack; below `singleColumnWidth` the right column moves under the left.
  static let stackWidth: CGFloat = 700
  static let singleColumnWidth: CGFloat = 820
  static let sideWidth: CGFloat = 300
  /// Below this content height the one-screen layout can't hold its minimum, so the page scrolls instead.
  static let minFitHeight: CGFloat = 500

  // Schedule metrics (fixed so the visible row count can be computed from the card's height).
  static let scheduleHeader: CGFloat = 46
  static let scheduleRow: CGFloat = 50
  static let scheduleFooter: CGFloat = 34

  #if DEBUG
  var fixtureStep: Int? = nil
  #endif
  var body: some View {
    #if DEBUG
    if let fixtureStep {
      planSheet.onAppear {
        openPlan()
        preparePicks()
        picked = Set(env.planCandidates.prefix(4).map(\.id))
        if fixtureStep >= 3 { generate() }
        if fixtureStep == 4, let block = preview?.ops.first?.after {
          editingBlock = block.id
          editStart = block.start
          editEnd = block.end
        }
        step = min(3, fixtureStep)
      }
    } else { dashboard }
    #else
    dashboard
    #endif
  }
  private var dashboard: some View {
    GeometryReader { proxy in
      let single = proxy.size.width < Self.singleColumnWidth
      let side = Self.columnWidth(proxy.size.width)
      if !single && proxy.size.height >= Self.minFitHeight {
        fitted(height: proxy.size.height, side: side)
      } else {
        scrolling(narrow: proxy.size.width < Self.stackWidth, single: single, side: side)
      }
    }
    .background(Theme.surface)
    .flatSurfaces()
    .sheet(isPresented: $planning) { planSheet }
    .overlay(alignment: .bottomTrailing) {
    }
  }

  /// One shared 3-column grid: the side column is exactly one top card wide, so Schedule = Plan + Focus.
  static func columnWidth(_ total: CGFloat) -> CGFloat {
    let inner = min(total, 1240) - 64
    return max(240, (inner - 40) / 3)
  }

  /// Which entries a schedule holding `fit` rows shows: from the first entry still running or ahead, pulled back
  /// so the window stays full.
  static func window(count: Int, fit: Int, firstOpen: Int) -> Range<Int> {
    guard count > fit else { return 0..<count }
    let start = max(0, min(firstOpen, count - fit))
    return start..<(start + fit)
  }

  /// The one-screen layout: everything sized to the window, nothing scrolls.
  private func fitted(height: CGFloat, side: CGFloat) -> some View {
    let pad: CGFloat = height < 640 ? 10 : 18
    return VStack(alignment: .leading, spacing: 8) {
      if !embedded {
        PageHeader("Today", subtitle: TimeFormat.longDay(AppClock.now))
      }
      heroCards(narrow: false, side: side)
      NotificationsOffBanner()
      FollowUpCard(followUps: env.followUps)
      statusBand(side: side, forTodayLimit: side >= 330 ? 4 : 1)
      HStack(alignment: .top, spacing: 20) {
        // For today sits right under Schedule (same 12 pt gap as the other cards); Schedule gets the room left.
        GeometryReader { g in
          let limit = side >= 330 ? 4 : 1
          let n = TodayNudges.entries(env: env, proactive: CoachProactive.shared, limit: limit).count
          let rows = n > 2 && g.size.height >= 440 ? 2 : 1
          let reserve: CGFloat = n == 0 ? 0 : 12 + TodayNudges.height(count: rows)
          VStack(spacing: 12) {
            scheduleCard(height: g.size.height - reserve).frame(maxWidth: .infinity, alignment: .top)
            if n > 1 {
              ScrollView(.vertical) {
                TodayNudges(limit: limit, twoColumns: true).overlay(alignment: .top) { Hairline().padding(.horizontal, 18) }
              }
              .scrollBounceBehavior(.basedOnSize)
              .frame(height: reserve - 12)
            } else {
              TodayNudges(limit: limit).overlay(alignment: .top) { Hairline().padding(.horizontal, 18) }
            }
          }
          .frame(maxWidth: .infinity, maxHeight: g.size.height, alignment: .top)
        }
        .frame(maxWidth: .infinity)
        VStack(spacing: 12) {
          TodayHabitsCard(maxRows: height >= 640 ? 4 : 3)
          InboxCard(limit: 12, fits: true, excludeAnytime: true)
            .overlay(alignment: .top) { Hairline().padding(.horizontal, 18) }
        }
        .frame(width: side)
        .overlay(alignment: .leading) { Hairline(vertical: true).offset(x: -10) }
      }
      .frame(maxHeight: .infinity)
    }
    .padding(.horizontal, 32).padding(.top, pad).padding(.bottom, pad)
    .frame(maxWidth: 1240, maxHeight: .infinity, alignment: .top)
    .frame(maxWidth: .infinity)
  }

  /// Narrow or very short windows: the same cards at their natural height, in a scroll view.
  private func scrolling(narrow: Bool, single: Bool, side: CGFloat) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if !embedded {
          PageHeader("Today", subtitle: TimeFormat.longDay(AppClock.now))
        }
        heroCards(narrow: narrow, side: side)
        NotificationsOffBanner()
        FollowUpCard(followUps: env.followUps, narrow: narrow)
        if single {
          VStack(alignment: .leading, spacing: 12) {
            TodayCoachLine(excluding: forToday(limit: 3))
            TodayGoalsStrip()
          }
        } else {
          statusBand(side: side, forTodayLimit: 3)
        }
        if single {
          VStack(alignment: .leading, spacing: 16) {
            mainColumn
            sideColumn
          }
        } else {
          HStack(alignment: .top, spacing: 20) {
            mainColumn.frame(maxWidth: .infinity)
            sideColumn.frame(width: side)
          }
        }
      }
      .padding(.horizontal, narrow ? 20 : 32).padding(.top, 20).padding(.bottom, 28)
      .frame(maxWidth: 1240)
      .frame(maxWidth: .infinity)
    }
    .scrollIndicators(.automatic)
  }


  @ViewBuilder private func heroCards(narrow: Bool, side: CGFloat) -> some View {
    if narrow {
      VStack(spacing: 12) {
        TodayPlanCard(review: openPlan).launchRise(0)
        TodayFocusCard(plan: openPlan).launchRise(1)
        TodayReflectCard().launchRise(2)
      }
    } else {
      // Same split as the row below: Reflect is exactly the side column's width, so edges line up.
      HStack(alignment: .top, spacing: 20) {
        HStack(alignment: .top, spacing: 20) {
          TodayPlanCard(review: openPlan).frame(maxWidth: .infinity, maxHeight: .infinity).launchRise(0)
          TodayFocusCard(plan: openPlan).overlay(alignment: .leading) { Hairline(vertical: true).padding(.vertical, 14) }.frame(maxWidth: .infinity, maxHeight: .infinity).launchRise(1)
        }
        .frame(maxWidth: .infinity)
        TodayReflectCard().overlay(alignment: .leading) { Hairline(vertical: true).padding(.vertical, 14) }.frame(width: side).frame(maxHeight: .infinity).launchRise(2)
      }
      .fixedSize(horizontal: false, vertical: true)
      .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
  }

  private var entries: [Entry] {
    let day = env.todaySpan
    return (store.blocks(in: day).map {
      // A hold reads like an event here (no check); it's answered from the calendar.
      Entry(id: $0.id.uuidString, start: $0.start, end: $0.end, title: $0.title, block: $0.kind == .hold ? nil : $0,
            goal: store.goal($0.goalId), hidden: false)
    }
      + env.events.filter { !$0.isAllDay && $0.start < day.end && $0.end > day.start }.map {
        let hidden = $0.isPrivate || store.settings.ai.privateCalendarIds.contains($0.calendarId)
        return Entry(id: $0.id, start: $0.start, end: $0.end, title: hidden ? "Busy" : $0.title, block: nil, goal: nil, hidden: hidden)
      }).sorted { $0.start < $1.start }
  }

  /// One 44 pt band under the top cards, on the same grid: the coach line over Schedule, trajectory over the side.
  /// Ids of the nudges For today shows at `limit`, kept off the coach line.
  private func forToday(limit: Int) -> Set<String> {
    Set(TodayNudges.items(env: env, proactive: CoachProactive.shared, limit: limit).map(\.id))
  }

  private func statusBand(side: CGFloat, forTodayLimit: Int) -> some View {
    HStack(alignment: .top, spacing: 20) {
      TodayCoachLine(excluding: forToday(limit: forTodayLimit)).frame(maxWidth: .infinity)
      TodayGoalsStrip().frame(width: side)
    }.overlay(alignment: .bottom) { Hairline() }
  }

  private var mainColumn: some View {
    VStack(spacing: 12) {
      scheduleCard(height: nil)
      TodayNudges()
    }
  }

  private var sideColumn: some View {
    VStack(alignment: .leading, spacing: 12) {
      TodayHabitsCard()
      InboxCard(limit: 8, excludeAnytime: true)
    }
  }

  /// The schedule card. With a `height`, it shows the rows that fit (from the current one on) and a footer for the
  /// rest, which then scroll in the same space; without one it lists everything.
  private func scheduleCard(height: CGFloat?) -> some View {
    let proposals = planning && step == 3 ? proposedRows.filter { $0.start < today.end } : []
    let entries = (entries + proposals).sorted { $0.start < $1.start }
    let allDay = env.events.allDay(on: env.todayWorkDay, calendar: env.calendar)
    let shownAllDay = Array(allDay.prefix(2))
    let nextId = env.nextBlock?.id
    let now = AppClock.now
    let allDayHeight: CGFloat = allDay.isEmpty ? 0 : CGFloat(shownAllDay.count) * 23 + 17 + 1
    // Today's Top Thing already sits in Plan; it isn't repeated here (as in the Inbox).
    let anytime = TaskRules.anytimeToday(store.tasks, blocks: store.blocks, day: env.todayWorkDay, calendar: env.calendar)
      .filter { $0.topThingDay.map { !TopThingLogic.today(env).includes($0) } ?? true }
    // Anytime today gives way first: full rows only when every schedule entry still fits above them.
    let anytimeCompact: Bool = {
      guard let height else { return false }
      let room = height - Self.scheduleHeader - allDayHeight - 6
        - AnytimeTodaySection.height(count: anytime.count, compact: false)
      return CGFloat(entries.count) * (Self.scheduleRow + 1) > room
    }()
    let range: Range<Int> = {
      guard let height else { return 0..<entries.count }
      let room = height - Self.scheduleHeader - allDayHeight - 6
        - AnytimeTodaySection.height(count: anytime.count, compact: anytimeCompact)
      let all = Int(room / (Self.scheduleRow + 1))
      if all >= entries.count { return 0..<entries.count }
      let fit = max(1, Int((room - Self.scheduleFooter) / (Self.scheduleRow + 1)))
      return Self.window(count: entries.count, fit: fit, firstOpen: entries.firstIndex { $0.end > now } ?? entries.count)
    }()
    let earlier = range.lowerBound
    let later = entries.count - range.upperBound
    let whole = wholeSchedule && earlier + later > 0
    let times = (whole ? entries[...] : entries[range]).map { CalendarTileTime.range($0.start, $0.end) }
    func rows(_ list: ArraySlice<Entry>, _ times: [String]) -> some View {
      VStack(alignment: .leading, spacing: 0) {
        ForEach(Array(list.enumerated()), id: \.element.id) { index, entry in
          Hairline().padding(.horizontal, 18)
          agendaRow(entry, times: times, isNext: entry.block?.id == nextId).frame(height: Self.scheduleRow).dsReveal(index)
        }
      }
    }
    return Card(padding: 0) {
      VStack(alignment: .leading, spacing: 0) {
        Text("Schedule").font(TodayType.card).foregroundStyle(Theme.ink)
          .navLink("Open today in Calendar") {
            env.selectedDate = env.todayWorkDay
            env.period = .day
            env.go(.week)
          }
          .padding(.horizontal, 18).frame(height: Self.scheduleHeader, alignment: .center)
        if !allDay.isEmpty {
          Hairline().padding(.horizontal, 18)
          HStack(alignment: .top, spacing: 12) {
            timeColumn(times) { Text("All day").font(Theme.Font.number(12.5, .semibold)).foregroundStyle(Theme.muted) }
              .padding(.top, 2)
            VStack(spacing: 4) { ForEach(shownAllDay) { AllDayChip(event: $0) } }
            if allDay.count > shownAllDay.count {
              Text("+\(allDay.count - shownAllDay.count)").font(Theme.Font.number(12, .medium)).foregroundStyle(Theme.muted)
                .help(allDay.dropFirst(shownAllDay.count).map { $0.shownTitle(store) }.joined(separator: ", "))
                .padding(.top, 2)
            }
          }
          .padding(.horizontal, 18).padding(.vertical, 8)
        }
        if entries.isEmpty && allDay.isEmpty {
          Hairline().padding(.horizontal, 18)
          EmptyState(
            symbol: "calendar", title: "Nothing planned today", mascot: true
          ) {
            Button("Plan today", action: openPlan).buttonStyle(.ds(.secondary))
          }
          .padding(18)
        }
        if whole {
          ScrollView(.vertical) { rows(entries[...], times) }
            .defaultScrollAnchor(later > 0 ? .bottom : .top)
            .frame(height: CGFloat(range.count) * (Self.scheduleRow + 1))
        } else {
          rows(entries[range], times)
        }
        if earlier + later > 0 {
          Hairline().padding(.horizontal, 18)
          Button {
            withAnimation(DS.animation(Theme.Motion.spring)) { wholeSchedule.toggle() }
          } label: {
            HStack(spacing: 6) {
              Text(whole ? "Show less" : [earlier > 0 ? "\(earlier) earlier" : nil, later > 0 ? "\(later) more" : nil].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(Theme.muted)
              Spacer(minLength: 6)
              Image(systemName: whole ? "chevron.up" : "chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.faint)
            }
            .font(Theme.Font.ui)
            .padding(.horizontal, 18).frame(height: Self.scheduleFooter)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain).pointerStyle(.link)
        }
        AnytimeTodaySection(tasks: anytime, compact: anytimeCompact)
      }
      .padding(.bottom, 6)
    }
    .scheduleTodayDropTarget()
  }

  private func tag(_ text: String) -> some View {
    Text(text).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
  }

  /// The time column, as wide as the longest time on the card so the goal bars line up in every row.
  private func timeColumn<Content: View>(_ times: [String], @ViewBuilder content: () -> Content) -> some View {
    ZStack(alignment: .topLeading) {
      ForEach(Array(times.enumerated()), id: \.offset) { _, time in
        Text(time).font(TodayType.rowTime).lineLimit(1).fixedSize().frame(height: 0).hidden()
      }
      content()
    }
    .frame(minWidth: 100, alignment: .leading)
  }

  private func agendaRow(_ entry: Entry, times: [String], isNext: Bool) -> some View {
    let now = AppClock.now
    let current = entry.start <= now && entry.end > now
    let done = entry.block?.completedAt != nil
    let hovering = hoveredRow == entry.id
    let minutes = Int(entry.end.timeIntervalSince(entry.start) / 60)
    return HStack(spacing: 12) {
      timeColumn(times) {
        VStack(alignment: .leading, spacing: 1) {
          Text(CalendarTileTime.range(entry.start, entry.end))
            .font(TodayType.rowTime).foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
          Text(TimeFormat.duration(minutes: minutes)).font(Theme.Font.number(11.5, .regular)).foregroundStyle(Theme.muted)
        }
      }
      RoundedRectangle(cornerRadius: 1.5).fill(entry.goal.map { Theme.goal($0.colorIndex).solid } ?? Theme.meetingEdge)
        .frame(width: 3, height: 30)
      HStack(spacing: 8) {
        let name = Text(entry.title).font(TodayType.item).foregroundStyle(entry.hidden ? Theme.muted : Theme.ink).lineLimit(1)
        Group {
          if let block = entry.block {
            // A booking with no task shows its own details.
            name.navLink("Open \(entry.title)") {
              if !TodayBlockName.open(block, env: env) { inspected = entry.id }
            }
          } else { name }
        }
        .layoutPriority(1)
        if let b = entry.block { NoteBadge(itemRef: .block(b.id)) }
        if entry.id.hasPrefix("preview-") {
          tag("Preview")
        } else if let goal = entry.goal {
          TodayGoalLabel(goal: goal).navLink("Open \(goal.title)") { env.openGoal(goal.id) }
        } else {
          tag(entry.hidden ? "Private" : entry.block == nil ? "Calendar" : "No goal")
        }
      }
      Spacer(minLength: 8)
      if let block = entry.block {
        if !done, let task = store.task(block.taskId) {
          TodayPriorityStar(task: task, hovering: hovering)
        }
        if !done && hovering {
          IconButton("play.fill", label: "Focus", tint: Theme.ink2) {
            FocusLaunchSource.record(key: entry.id, blockId: block.id, taskId: block.taskId)
            env.startFocus(block: block)
          }
          .help("Focus").accessibilityLabel("Focus on \(block.title)")
          .transition(.opacity)
        }
        TodayRowStatus(
          kind: done ? .done : current ? .now : isNext ? .upNext : .planned
        ) { Actions.setDone(!done, block: block, env: env) }
      } else if current {
        TodayRowStatus(kind: .now)
      }
    }
    .padding(.horizontal, 18)
    .opacity(done ? 0.75 : 1)
    .contentShape(Rectangle())
    .onHover { h in withAnimation(DS.animation(Theme.Motion.hover)) { hoveredRow = h ? entry.id : (hoveredRow == entry.id ? nil : hoveredRow) } }
    .focusOrigin(entry.id)
    .modifier(AgendaTaskDrag(block: entry.block, goalIndex: entry.goal?.colorIndex ?? 7))
    .onTapGesture {
      // Calendar events: editable ones open the editor, read-only ones the details.
      guard entry.block == nil, let event = env.events.first(where: { $0.id == entry.id }) else { return }
      if event.isEditable && !entry.hidden { Workspace.shared.newEvent = .edit(event) } else { inspected = entry.id }
    }
    .onRightClick { inspected = entry.id }
    .popover(
      isPresented: Binding(get: { inspected == entry.id }, set: { if !$0 { inspected = nil } }),
      arrowEdge: .leading
    ) {
      if let block = entry.block {
        BlockInspector(block: block) { inspected = nil }
      } else if let event = env.events.first(where: { $0.id == entry.id }) {
        EventInspector(event: event, hidden: entry.hidden) { inspected = nil }
      }
    }
  }

  private var today: DateInterval { TopThingLogic.today(env) }
  private var topID: UUID? { TopThingLogic.current(env)?.id }
  private var dayOff: Bool {
    let p = store.settings.planner
    return !p.isWorking(today.start, calendar: env.calendar) || p.restDays?.contains(today.start) == true
  }
  private var workWindow: DateInterval {
    store.settings.planner.hours(on: env.todayWorkDay, calendar: env.calendar).window(on: env.todayWorkDay, calendar: env.calendar)
  }
  /// The hours Plan today opens with. Hours chosen earlier today are kept while any of them are left, from now on.
  static func planHours(from: Date, until: Date, now: Date, today: DateInterval, work: DateInterval, dayOff: Bool) -> (Date, Date) {
    let next = min(today.end.addingTimeInterval(-60), Date(timeIntervalSinceReferenceDate: ceil(now.timeIntervalSinceReferenceDate / 300) * 300))
    if until > next { return (max(from, next), until) }
    let custom = dayOff || work.end <= next
    let start = custom ? next : max(next, work.start)
    return (start, min(today.end, custom ? start.addingTimeInterval(7200) : work.end))
  }
  private func openPlan() {
    if draftDay != today.start {
      draftDay = today.start
      picked = []
      order = []
      previousTop = nil
      until = .distantPast
    }
    (from, until) = Self.planHours(from: from, until: until, now: AppClock.now, today: today, work: workWindow, dayOff: dayOff)
    step = 0
    wantsBreaks = false
    skipTop = topID != nil
    preview = nil
    editingBlock = nil
    issue = nil
    planning = true
  }

  private func preparePicks() {
    let candidates = Set(env.planCandidates.map(\.id))
    picked.formIntersection(candidates)
    if previousTop != topID {
      if let old = previousTop { picked.remove(old) }
      if let topID, candidates.contains(topID) { picked.insert(topID) }
      if !order.isEmpty, let topID { order = [topID] + order.filter { $0 != topID } }
      previousTop = topID
    }
    step = 2
  }

  private func minutes(_ task: TaskItem) -> Int { task.routine?.minutes ?? TaskParts.schedulingMinutes(task) }
  private var chosen: [TaskItem] {
    listed.filter { picked.contains($0.id) }
  }
  /// Everything on offer, Top Thing first until the arrows say otherwise.
  private var listed: [TaskItem] {
    let tasks = env.planCandidates
    let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    return PickOrder.list(tasks.map(\.id), order: order, top: topID).compactMap { byID[$0] }
  }
  private func window(live: Bool = false) -> PlanningInput? {
    guard draftDay == today.start else { return nil }
    return (live ? env.liveInput(today) : env.input(today)).availableToday(from: from, until: until)
  }

  private func generate(alternate: Bool = false, tomorrow: Bool = false, keepToday: Bool = false) {
    editingBlock = nil
    guard var input = window(live: true) else {
      step = 0
      issue = "Choose a time later today."
      return
    }
    issue = nil
    let tasks = chosen
    var ids = tasks.map(\.id)
    if alternate { variant += 1 } else if !tomorrow { variant = 0 }
    if variant > 0 {
      let first = topID != nil && ids.first == topID ? 1 : 0
      if ids.count > first + 1 {
        for _ in 0..<(variant % (ids.count - first)) { ids.append(ids.remove(at: first)) }
      }
    }
    var plan = Planner.manualDay(input, orderedIDs: ids, earliest: (variant % 2 == 1) != !order.isEmpty)
    if keepToday, let preview {
      plan = preview
      plan.ops.removeAll { ($0.after?.start ?? .distantFuture) >= today.end }
    }
    if tomorrow {
      let used = Set(plan.ops.compactMap { $0.after?.taskId })
      var next = env.liveInput(env.calendar.dateInterval(of: .day, for: today.end)!)
      next.blocks += plan.ops.compactMap(\.after)
      let extra = Planner.manualDay(next, orderedIDs: ids.filter { !used.contains($0) })
      plan.ops += extra.ops
      if extra.ops.isEmpty { issue = "No free time tomorrow either." }
    }
    if alternate && !plan.isEmpty && preview?.ops.map(\.id) == plan.ops.map(\.id) && issue == nil {
      issue = "No other plan fits. Change the hours or tasks."
    }
    preview = plan
    includeTomorrow = tomorrow
    input.blocks += plan.ops.compactMap(\.after)
    explainOmissions(tasks, plan: plan, input: input)
    if alternate && preview?.ops.isEmpty == true && issue == nil { issue = "Nothing fits. Add hours or untick a task." }
    if tasks.isEmpty { issue = "These tasks are already booked." }
    unspaced = nil
    if wantsBreaks { addBreaks() }
    step = 3
  }

  private func explainOmissions(_ tasks: [TaskItem], plan: ChangeSet, input: PlanningInput) {
    let placed = Set(plan.ops.compactMap { $0.after?.taskId })
    let rules = input.eligibility
    let gaps = FreeTime.intervals(input: input)
    omissions = tasks.filter { !placed.contains($0.id) }.map { task in
      let reason: String
      switch rules.ineligible(task) {
      case .locked: reason = "finish its prerequisite first"
      case .waiting: reason = "waiting on someone else"
      case .choiceTaken: reason = "another option was chosen"
      case .scheduled: reason = "already scheduled"
      case .past: reason = "its time has passed. Tick it off or give it a new date."
      case .some: reason = "no longer available"
      case nil:
        let available = (input.preferences.savedRules == nil ? gaps : FreeTime.intervals(for: task, input: input)) + ProtectedWindows.gaps(for: task, input: input)
        let longest = Int((available.map(\.duration).max() ?? 0) / 60)
        if longest == 0 {
          reason = "no time left in these hours"
        } else if longest < minutes(task) {
          reason = "needs \(TimeFormat.duration(minutes: minutes(task))). Longest gap is \(TimeFormat.duration(minutes: longest))."
        } else {
          reason = "no free time on the days it allows"
        }
      }
      return task.title + ": " + reason
    }
  }

  /// The plan with 10 minutes between tasks, today and tomorrow. Nil when a day has no room.
  private var spaced: ChangeSet? {
    guard var plan = preview, let day = window(live: true) else { return nil }
    let tomorrow = includeTomorrow ? env.calendar.dateInterval(of: .day, for: today.end).map { [env.liveInput($0)] } ?? [] : []
    for input in [day] + tomorrow {
      guard let next = ManualPlanEditor.spaced(plan, input: input) else { return nil }
      plan = next
    }
    return plan
  }

  private func addBreaks() {
    guard let plan = spaced else {
      issue = "No room for breaks. Edit the hours or untick a task."
      return
    }
    issue = nil
    wantsBreaks = true
    guard plan.ops != preview?.ops else { return }
    unspaced = preview
    preview = plan
  }

  private func acceptDay() {
    guard let preview, !preview.isEmpty else { return }
    let blocks = preview.ops.compactMap(\.after)
    let rules = env.input(today).eligibility
    let eligible = Set(chosen.filter { rules.suggestable($0) }.map(\.id))
    let lengths = BlockLength.enforce(preview, tasks: store.tasks).ops.compactMap(\.after)
    guard lengths == blocks, draftDay == today.start,
          blocks.allSatisfy({ $0.start >= AppClock.now && $0.taskId.map(eligible.contains) == true }),
          env.accept(preview, partial: false) else {
      issue = "Your calendar changed. Make a new plan."
      return
    }
    picked.subtract(blocks.compactMap(\.taskId))
    env.selectedDate = AppClock.now
    planning = false
    self.preview = nil
  }

  /// A picked clock time in the work day that starts at `start`, so 01:00 after a late evening is that night's.
  static func clockTime(_ value: Date, after start: Date, calendar cal: Calendar) -> Date {
    let c = cal.dateComponents([.hour, .minute], from: value)
    func on(_ day: Date) -> Date { cal.date(bySettingHour: c.hour ?? 0, minute: c.minute ?? 0, second: 0, of: day) ?? day }
    let same = on(start)
    return same > start ? same : on(cal.date(byAdding: .day, value: 1, to: start) ?? start)
  }

  private var availability: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Today only").foregroundStyle(Theme.muted)
      HStack {
        ForEach([1, 2, 4], id: \.self) { hours in
          Button(TimeFormat.duration(minutes: hours * 60)) {
            until = from.addingTimeInterval(Double(hours) * 3600)
          }.disabled(from.addingTimeInterval(Double(hours) * 3600) > today.end)
        }
        Spacer()
        // Late hours can run past midnight, but today's plan stops there.
        let midnight = min(today.end, env.calendar.date(byAdding: .day, value: 1, to: env.calendar.startOfDay(for: from))!)
        Button(midnight == env.calendar.startOfDay(for: midnight) ? "Until midnight" : "Until " + TimeFormat.time(midnight)) { until = midnight }
      }
      HStack {
        DatePicker("From", selection: Binding(get: { from }, set: { value in
          let late = Self.clockTime(value, after: today.start, calendar: env.calendar)
          from = late < today.end ? late : value
        }), displayedComponents: .hourAndMinute)
        Spacer()
        DatePicker("Until", selection: Binding(get: { until }, set: { value in
          until = Self.clockTime(value, after: today.start, calendar: env.calendar)
        }), displayedComponents: .hourAndMinute)
      }
      if let p = window() {
        Text("\(TimeFormat.duration(minutes: p.manualCapacity(for: []))) free").font(Theme.Font.bodyLargeStrong)
      } else {
        Text("Choose an end time after your start time and the current time.").foregroundStyle(Theme.warn)
      }
    }
  }

  private var taskChoices: some View {
    let tasks = listed
    let selected = tasks.filter { picked.contains($0.id) }
    let available = window()?.manualCapacity(for: selected) ?? 0
    let used = selected.reduce(0) { $0 + minutes($1) }
    return VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("\(TimeFormat.duration(minutes: used)) of \(TimeFormat.duration(minutes: available)) selected").monospacedDigit()
        Spacer()
        Button("Edit hours") { editingBlock = nil; issue = nil; step = 0 }.buttonStyle(.ds(.secondary))
      }
      ProgressView(value: Double(min(used,available)), total: Double(max(1,available)))
        .tint(used > available ? Theme.warn : Theme.progress)
      if used > available {
        Text("\(TimeFormat.duration(minutes: used - available)) too much. Untick a task.").foregroundStyle(Theme.warn)
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          if tasks.isEmpty { Text("Nothing unscheduled").padding(.vertical, 10) }
          ForEach(tasks) { t in
            HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { picked.contains(t.id) }, set: { on in
              if on { picked.insert(t.id) } else { picked.remove(t.id) }
            })) {
              HStack {
                if t.id == topID { Image(systemName: "star.fill").font(Theme.Font.topThingStar).foregroundStyle(Theme.topThingText).help("Today’s Top Thing") }
                Text(t.title).lineLimit(2)
                Spacer()
                Text(TimeFormat.duration(minutes: minutes(t))).monospacedDigit().foregroundStyle(Theme.muted)
              }
            }.toggleStyle(CheckToggleStyle())
            if selected.count > 1 {
              OrderArrows(up: "Do earlier", down: "Do later", first: selected.first?.id == t.id, last: selected.last?.id == t.id) { direction in
                withAnimation(.easeOut(duration: 0.18)) { order = PickOrder.moved(t.id, by: direction, in: tasks.map(\.id), picked: picked) }
              }.opacity(picked.contains(t.id) ? 1 : 0).disabled(!picked.contains(t.id)).accessibilityHidden(!picked.contains(t.id))
            }
            }.padding(.vertical, 10)
            Hairline()
          }
        }.overlayScroller()
      }.frame(height: 238)
    }
  }

  private var proposedRows: [Entry] {
    (preview?.ops.compactMap(\.after) ?? []).map {
      Entry(id: "preview-" + $0.id.uuidString, start: $0.start, end: $0.end, title: $0.title, block: nil,
            goal: store.goal($0.goalId), hidden: false)
    }
  }

  private func editProposal(_ block: Block, move: Int? = nil) {
    guard let preview else { return }
    let input = block.start >= today.end
      ? env.liveInput(env.calendar.dateInterval(of: .day, for: today.end)!)
      : window(live: true)
    guard let input else { issue = "Choose new hours for today."; return }
    do {
      if let move {
        self.preview = try ManualPlanEditor.move(preview, id: block.id, by: move, input: input)
      } else {
        self.preview = try ManualPlanEditor.retime(preview, id: block.id, start: editStart, end: editEnd, input: input)
      }
      editingBlock = nil
      issue = nil
      unspaced = nil
      if !omissions.isEmpty, let updated = self.preview, var day = window(live: true) {
        day.blocks += updated.ops.compactMap(\.after)
        explainOmissions(chosen, plan: updated, input: day)
      }
    } catch ManualPlanEditor.Problem.invalidDuration {
      issue = "Make it at least 5 min."
    } catch ManualPlanEditor.Problem.outsideHours {
      issue = "That’s outside today’s hours."
    } catch ManualPlanEditor.Problem.missing {
      issue = "Your calendar changed. Make a new plan."
    } catch {
      issue = "That time is taken."
    }
  }

  private func proposalRow(_ block: Block, blocks: [Block]) -> some View {
    let day = blocks.filter { env.calendar.isDate($0.start, inSameDayAs: block.start) }
    let editing = editingBlock == block.id
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Button {
          issue = nil
          editingBlock = editing ? nil : block.id
          editStart = block.start
          editEnd = block.end
        } label: {
          VStack(alignment: .leading, spacing: 3) {
            if block.start >= today.end { Text("Tomorrow").font(.caption) }
            HStack(spacing: 5) {
              Text(CalendarTileTime.range(block.start, block.end)).monospacedDigit()
              Image(systemName: "pencil").font(.caption)
            }
          }.frame(minWidth: 126, alignment: .leading)
        }.buttonStyle(.plain).help("Edit start and end times")
        Text(block.title).lineLimit(2)
        Spacer(minLength: 2)
        OrderArrows(up: "Move earlier", down: "Move later", first: day.first?.id == block.id, last: day.last?.id == block.id) {
          editProposal(block, move: $0)
        }.disabled(editingBlock != nil)
      }
      if editing {
        HStack(spacing: 10) {
          DatePicker("From", selection: Binding(get: { editStart }, set: { start in
            editStart = start
            editEnd = start.addingTimeInterval(block.duration)
          }), displayedComponents: .hourAndMinute).fixedSize()
          DatePicker("Until", selection: Binding(get: { editEnd }, set: { end in
            editEnd = Self.clockTime(end, after: editStart >= today.end ? today.end : today.start, calendar: env.calendar)
          }), displayedComponents: .hourAndMinute).fixedSize()
          Spacer()
          Button("Cancel") { editingBlock = nil; issue = nil }.buttonStyle(.plain)
          Button("Apply") { editProposal(block) }.buttonStyle(.ds(.secondary, size: .small)).keyboardShortcut(.defaultAction)
        }.controlSize(.small)
      }
    }.padding(9).background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8))
  }

  private var reviewDay: some View {
    let blocks = (preview?.ops.compactMap(\.after) ?? []).sorted { $0.start < $1.start }
    let rows = entries.filter { $0.end > AppClock.now } + proposedRows
    return VStack(alignment: .leading, spacing: 10) {
      if unspaced != nil || (!blocks.isEmpty && spaced?.ops != preview?.ops) {
        Button(unspaced == nil ? "Add 10 min breaks" : "Undo breaks") {
          if let unspaced {
            preview = unspaced
            self.unspaced = nil
            wantsBreaks = false
          } else {
            addBreaks()
          }
        }
        .buttonStyle(.ds(.secondary, size: .small)).disabled(editingBlock != nil)
      }
      reviewList(blocks: blocks, rows: rows)
    }
  }

  private func reviewList(blocks: [Block], rows: [Entry]) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 10) {
        if !omissions.isEmpty {
          Text("Still unscheduled").font(Theme.Font.bodyLargeStrong)
          ForEach(omissions.indices, id: \.self) { i in Text(omissions[i]).foregroundStyle(Theme.ink2) }
          HStack {
            Button("Edit hours") { editingBlock = nil; issue = nil; step = 0 }
            if !includeTomorrow { Button("Try tomorrow") { generate(tomorrow: true, keepToday: true) } }
          }
          Hairline()
        }
        if includeTomorrow { Button("Today only") { generate(keepToday: true) } }
        ForEach(rows.sorted { $0.start < $1.start }) { row in
          if let block = blocks.first(where: { "preview-" + $0.id.uuidString == row.id }) {
            proposalRow(block, blocks: blocks)
          } else {
            HStack {
              Text(CalendarTileTime.range(row.start, row.end)).monospacedDigit().frame(minWidth: 126, alignment: .leading)
              Text(row.title).lineLimit(2)
              Spacer()
            }.padding(9).foregroundStyle(Theme.muted)
          }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).overlayScroller()
    }.frame(height: 310)
  }

  private var planSheet: some View {
    let title = dayOff ? "Today’s a day off" : workWindow.end <= AppClock.now ? "Extend today’s hours" : "When are you free?"
    let titles = [title, "Pick your Top Thing", "Pick from Unscheduled", preview?.isEmpty == true ? "No tasks fit" : "Review your schedule"]
    return SheetChrome(title: titles[step], eyebrow: "Plan today", width: 510, close: { planning = false }) {
      VStack(alignment: .leading, spacing: 12) {
        switch step {
        case 0: availability
        case 1: TopThingCard()
        case 2: taskChoices
        default: reviewDay
        }
        if let issue { Text(issue).foregroundStyle(Theme.warn) }
      }
    } footer: {
      if step == 3 {
        Button("Adjust") { issue = nil; editingBlock = nil; step = 2 }.buttonStyle(.ds(.ghost))
        Button("Try another plan") { generate(alternate: true, tomorrow: includeTomorrow) }.buttonStyle(.ds(.secondary))
        Spacer()
        Button("Keep", action: acceptDay).buttonStyle(.ds(.primary))
          .disabled(preview?.isEmpty != false || editingBlock != nil).keyboardShortcut(editingBlock == nil ? .defaultAction : nil)
      } else {
        if step > 0 {
          Button("Back") { step = step == 2 && !skipTop ? 1 : 0 }.buttonStyle(.ds(.ghost))
        }
        Spacer()
        Button(step == 2 ? "Preview plan" : "Continue") {
          issue = nil
          if step == 2 { generate() }
          else if step == 0 && !skipTop { step = 1 }
          else { preparePicks() }
        }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
          .disabled((step == 0 && window() == nil) || (step == 2 && picked.isEmpty))
      }
    }
  }

}

/// The order of the list in Plan today.
enum PickOrder {
  /// Top Thing first, then the rest; once `order` is set it wins, with anything new at the end.
  static func list(_ ids: [UUID], order: [UUID], top: UUID?) -> [UUID] {
    if order.isEmpty { return ids.filter { $0 == top } + ids.filter { $0 != top } }
    let offered = Set(ids), kept = Set(order)
    return order.filter(offered.contains) + ids.filter { !kept.contains($0) }
  }
  /// Past the next ticked task, so each press changes the plan and not only the list.
  static func moved(_ id: UUID, by direction: Int, in ids: [UUID], picked: Set<UUID>) -> [UUID] {
    let ticked = ids.filter(picked.contains)
    guard let at = ticked.firstIndex(of: id), ticked.indices.contains(at + direction) else { return ids }
    var out = ids.filter { $0 != id }
    guard let next = out.firstIndex(of: ticked[at + direction]) else { return ids }
    out.insert(id, at: direction < 0 ? next : next + 1)
    return out
  }
}

/// Up and down buttons for one row of an ordered list.
struct OrderArrows: View {
  let up: String, down: String
  let first: Bool, last: Bool
  let move: (Int) -> Void
  var body: some View {
    HStack(spacing: 4) {
      ForEach([-1, 1], id: \.self) { direction in
        let label = direction < 0 ? up : down
        Button { move(direction) } label: { Image(systemName: direction < 0 ? "arrow.up" : "arrow.down").font(.system(size: 11, weight: .semibold)) }
          .buttonStyle(.ds(.secondary, size: .small)).help(label).accessibilityLabel(label)
          .disabled(direction < 0 ? first : last)
      }
    }
  }
}

/// Milestones pinned from the goal detail or editor (`Milestone.isPinned`), open ones only.
struct PinnedMilestonesCard: View {
  @EnvironmentObject var store: DataStore
  @ObservedObject var ws = Workspace.shared
  static func items(_ store: DataStore) -> [Milestone] {
    // An archived goal, or an exam goal with its result logged, has nothing left to count down to.
    store.milestones.filter { m in
      m.isPinned && !m.isDone && store.goal(m.goalId).map { !$0.isDeleted && !$0.archived && !$0.isCompleted } ?? false
    }
      .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
  }
  var body: some View {
    let items = Self.items(store)
    if !items.isEmpty {
      Card {
        VStack(alignment: .leading, spacing: 6) {
          SectionHeader(title: "Pinned milestones")
          ForEach(items) { m in
            Button { ws.detail = .milestone(m.id) } label: {
              HStack(spacing: 8) {
                GoalDot(color: Theme.goal(store.goal(m.goalId)?.colorIndex ?? 7).solid, size: 8)
                Text(m.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(2)
                  .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if let due = m.dueDate {
                  Text(TimeFormat.date(due)).font(Theme.Font.number(12, .regular))
                    .foregroundStyle(due < AppCalendar.current.startOfDay(for: AppCalendar.today(now: AppClock.now)) ? Theme.bad : Theme.muted).fixedSize()
                }
              }
              .padding(.vertical, 3).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu {
              Button("Unpin") { var c = m; c.isPinned = false; c.updatedAt = Date(); store.upsert(c, in: \.milestones) }
            }
          }
        }
      }
    }
  }
}

/// Screen frames of focus origins (Today rows, calendar tiles, Up Next), read live from `FocusOriginRegistry`.
/// The old window-space cache kept frames of views that had gone (another tab) and assumed the main window.
@MainActor final class RowFrames {
  static let shared = RowFrames()
  func screenRect(_ id: String) -> CGRect? { FocusOriginRegistry.shared.screenRect(id) }
}

extension InspectorDisclosure where Tools == EmptyView {
  init(title: String, summary: String, open: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) {
    self.init(title: title, summary: summary, open: open, tools: { EmptyView() }, content: content)
  }
}

/// Today's coach line: one row with the top nudge (or the day's summary) and its first action. The full nudge
/// cards and What’s changed open in popovers, so the page never grows. AI off: rule-based insights, no bear.
struct TodayCoachLine: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var proactive = CoachProactive.shared
  /// Nudges already shown in For today on this screen; the line shows the rest (or the day summary).
  var excluding: Set<String> = []
  @State private var nudgesOpen = false
  @State private var catchUp = false
  static let height: CGFloat = 44

  private var summary: String {
    let day = env.todaySpan
    let blocks = store.blocks(in: day).filter { !$0.kind.isReservation }
    let minutes = blocks.map(\.minutes).reduce(0, +)
    let done = blocks.filter { $0.completedAt != nil }.count
    var parts = ["\(blocks.count) \(blocks.count == 1 ? "block" : "blocks")", TimeFormat.duration(minutes: minutes) + " planned"]
    if done > 0 { parts.append("\(done) done") }
    return parts.joined(separator: ", ")
  }

  var body: some View {
    let ai = store.settings.ai.enabled
    let nudges = proactive.nudges(env).filter { !excluding.contains($0.id) }
    if ai || !nudges.isEmpty {
      Card(padding: 0) {
        ViewThatFits(in: .horizontal) {
          row(nudges, ai: ai, labels: true)
          row(nudges, ai: ai, labels: false)
        }
        .padding(.leading, 18).padding(.trailing, 14).frame(height: Self.height)
      }
      // Popovers hang off the card, not the rows inside ViewThatFits, so there is one anchor whichever row fits.
      .popover(isPresented: $nudgesOpen, arrowEdge: .top) {
        UpdatesList(nudges: nudges)
      }
      .popover(isPresented: $catchUp, arrowEdge: .top) {
        CoachCatchUpCard(close: { catchUp = false }).frame(width: 380).padding(12)
      }
      .onAppear { proactive.attach(env) }
      // The line can vanish (AI off, last nudge handled); don't leave a popover armed to reopen on its own.
      .onDisappear { nudgesOpen = false; catchUp = false }
      .onChange(of: nudges.isEmpty) { if nudges.isEmpty { nudgesOpen = false } }
      .onChange(of: ai) { if !ai { catchUp = false } }
    }
  }

  private func row(_ nudges: [Nudge], ai: Bool, labels: Bool) -> some View {
    let top = nudges.first
    return HStack(spacing: 10) {
      Button { nudgesOpen = true } label: {
        HStack(spacing: 9) {
          Text(top?.title ?? summary).font(top == nil ? Theme.Font.uiMedium : Theme.Font.uiStrong)
            .foregroundStyle(Theme.ink).lineLimit(1)
          if nudges.count > 1 {
            Text("+\(nudges.count - 1)").font(Theme.Font.number(11.5, .medium)).foregroundStyle(Theme.muted)
              .fixedSize()
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).pointerStyle(nudges.isEmpty ? .default : .link)
      // With nothing noticed this is only the day's summary, not a button.
      .allowsHitTesting(!nudges.isEmpty).accessibilityRemoveTraits(nudges.isEmpty ? .isButton : [])
      Spacer(minLength: 6)
      if let top, let action = top.actions.first {
        Button(action.title) { proactive.perform(action, top, env: env) }
          .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      }
      if ai {
        Button { catchUp.toggle() } label: {
          Text("What’s changed")
        }
        .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
        Button { proactive.commandBarOpen = true } label: {
          if labels {
            HStack(spacing: 4) { Text("Ask"); Text("⌘J").foregroundStyle(Theme.faint) }
          } else {
            Text("⌘J")
          }
        }
        .buttonStyle(.ds(.ghost, size: .small)).fixedSize()
        .help("Ask Coach  ⌘J")
      }
    }
  }
}


/// Noticed items that change today (a missed or late block, overdue work, an overbooked day, the Top Thing, or a
/// slot today) and today's goal-kind asks (result due, check-in, attempt, exam soon, stalled project), merged by
/// weight in one card. The coach line above leaves these out, so nothing is asked twice.
struct TodayNudges: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var proactive = CoachProactive.shared
  var limit = 3
  static let kinds: Set<NudgeKind> = [.missedBlock, .lateStart, .overrunBlock, .overdueTask, .overbookedDay, .untouchedTopThing, .ifThenPlan, .missedHabit, .lightDay]

  enum Entry: Identifiable {
    case nudge(Nudge), ask(GoalAsk)
    var id: String { switch self { case .nudge(let n): n.id; case .ask(let a): a.id } }
    var weight: Int { switch self { case .nudge(let n): n.weight; case .ask(let a): a.weight } }
  }

  /// The nudges this card shows (also used to keep them off the coach line).
  static func items(env: AppEnvironment, proactive: CoachProactive, limit: Int) -> [Nudge] {
    entries(env: env, proactive: proactive, limit: limit).compactMap { if case .nudge(let n) = $0 { n } else { nil } }
  }

  static func entries(env: AppEnvironment, proactive: CoachProactive, limit: Int) -> [Entry] {
    let nudges = proactive.nudges(env).filter { n in
      kinds.contains(n.kind) || (n.slot.map { env.todaySpan.includes($0.start) } ?? false)
    }.map(Entry.nudge)
    let asks = proactive.goalAsks(env).map(Entry.ask)
    return Array((nudges + asks).enumerated().sorted { ($0.element.weight, -$0.offset) > ($1.element.weight, -$1.offset) }
      .map(\.element).prefix(limit))
  }
  /// Header plus one card row each (title, one-line reason, actions).
  static func height(count: Int) -> CGFloat { 44 + CGFloat(count) * 118 }

  var twoColumns = false

  var body: some View {
    let list = Self.entries(env: env, proactive: proactive, limit: limit)
    if !list.isEmpty {
      Card(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          SectionHeader(title: "For today").padding(.horizontal, 18).padding(.top, 12).padding(.bottom, 4)
          // Rows of two (the last one takes the full width when it's alone), so every divider runs edge to edge.
          let size = twoColumns ? 2 : 1
          let rows = stride(from: 0, to: list.count, by: size).map { Array(list[$0..<min($0 + size, list.count)]) }
          ForEach(rows, id: \.first?.id) { row in
            if row.first?.id != list.first?.id { Hairline().padding(.horizontal, 18) }
            HStack(alignment: .top, spacing: 0) {
              ForEach(row) { entry in
                card(entry).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                  .overlay(alignment: .leading) { if entry.id != row.first?.id { Hairline(vertical: true) } }
              }
            }
            .fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .transition(.opacity)
    }
  }

  @ViewBuilder private func card(_ entry: Entry) -> some View {
    switch entry {
    case .nudge(let n): CoachNudgeCard(nudge: n, coach: false)
    case .ask(let a): GoalAskRow(ask: a)
    }
  }
}

/// One goal-kind ask in For today, laid out like a nudge row: the goal's dot, title, reason, one action that works
/// here (the goal page's own popovers), and dismiss for today. No AI involved.
struct GoalAskRow: View {
  let ask: GoalAsk
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var open = false

  var body: some View {
    let goal = store.goal(ask.goalId)
    HStack(alignment: .top, spacing: 12) {
      if let goal { GoalDot(goal: goal).padding(.top, 5) }
      VStack(alignment: .leading, spacing: 4) {
        Text(ask.title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(2)
        if !ask.detail.isEmpty { Text(ask.detail).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(2) }
        Button(ask.action) { act() }
          .buttonStyle(.ds(.secondary, size: .small))
          .padding(.top, 6)
          .popover(isPresented: $open, arrowEdge: .bottom) {
            if let goal {
              switch ask.kind {
              case .result: ResultPopover(goal: goal, exam: nil) { open = false }
              case .checkIn: CheckInPopover(goal: goal) { open = false }
              case .attempt: AttemptPopover(goal: goal) { open = false }
              case .examSoon, .stalled: EmptyView()
              }
            }
          }
      }
      Spacer(minLength: 0)
      IconButton("xmark", label: "Dismiss", size: 20) { CoachProactive.shared.dismiss(ask) }
    }
    .padding(12)
    .background(Theme.surface)
  }

  private func act() {
    switch ask.kind {
    case .result, .checkIn, .attempt: open = true
    case .examSoon, .stalled: env.openGoal(ask.goalId)
    }
  }
}

private struct AgendaTaskDrag: ViewModifier {
  let block: Block?
  let goalIndex: Int
  @EnvironmentObject var store: DataStore

  func body(content: Content) -> some View {
    if let block, block.completedAt == nil, let task = store.task(block.taskId), !task.isDone {
      content.onDrag {
        CalendarDrag.shared.begin("block:" + block.id.uuidString, title: block.title,
                                  minutes: block.minutes, goalIndex: goalIndex)
      } preview: {
        Text(block.title).font(Theme.Font.uiMedium).padding(.horizontal, 12).frame(height: 30).floating(radius: 8)
      }
    } else { content }
  }
}

private struct TodayPriorityStar: View {
  @EnvironmentObject var env: AppEnvironment
  let task: TaskItem
  let hovering: Bool
  var body: some View {
    let top = task.topThingDay.map(TopThingLogic.today(env).includes) == true
    if (hovering || top) && !task.isDone && TaskRules.status(task, now: AppClock.now) != .waiting {
      let label = top ? "Clear Top Thing" : "Make today’s Top Thing"
      Button { TopThingLogic.set(top ? nil : task.id, env: env) } label: {
        Image(systemName: top ? "star.fill" : "star")
          .font(Theme.Font.topThingStar).foregroundStyle(top ? Theme.topThingText : Theme.muted)
          .frame(width: 22, height: 22).contentShape(Rectangle())
      }.buttonStyle(.plain).help(label).accessibilityLabel(label)
    }
  }
}

struct UpdatesList: View {
  let nudges: [Nudge]
  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        Text("Updates")
          .font(Theme.Font.heading).padding(16)
        ForEach(nudges) { CoachNudgeCard(nudge: $0, coach: false).overlay(alignment: .bottom) { Hairline() } }
      }
    }.frame(width: 400).frame(maxHeight: 420).fixedSize(horizontal: false, vertical: true)
  }
}
