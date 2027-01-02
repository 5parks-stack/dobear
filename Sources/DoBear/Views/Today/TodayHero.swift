import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI

// MARK: - Plan · Focus · Reflect (Today option B)

/// A shared top row with an action in each column,
/// body below. Compact so the whole of Today fits on one screen.
struct TodayHeroCard<Content: View, Action: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content
  @ViewBuilder var action: () -> Action
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        if title == "Top Thing" {
          Image(systemName: "star.fill").font(Theme.Font.topThingStar).foregroundStyle(Theme.topThingText)
        }
        Text(title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink2)
        Spacer(minLength: 0)
        action().fixedSize()
      }
      .frame(height: 28)
      content()
      Spacer(minLength: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .padding(.horizontal, 18).padding(.vertical, 12)
  }
}

enum TodayType {
  static let hero = Font.system(size: 18, weight: .semibold)
  static let card = Font.system(size: 15.5, weight: .semibold)
  static let subtitle = Theme.Font.ui
  static let item = Theme.Font.uiStrong
  static let rowTime = Font.system(size: 13, weight: .semibold).monospacedDigit()
}

/// Plan: today's Top Thing with its goal accent; Review plan opens the Plan today flow.
struct TodayPlanCard: View {
  var review: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var choosing = false
  @State private var targeting = false
  var body: some View {
    let task = TopThingLogic.current(env)
    TodayHeroCard(title: "Top Thing") {
      HStack(alignment: .top, spacing: 2) {
        Button { if let task { Workspace.shared.openTask(task.id, env: env) } else { choosing = true } } label: {
          Text(task?.title ?? "Pick today’s Top Thing")
            .font(.system(size: 17, weight: .semibold)).tracking(-0.35)
            .foregroundStyle(task == nil ? Theme.muted : task!.isDone ? Theme.muted : Theme.ink)
            .strikethrough(task?.isDone == true, color: Theme.muted)
            .multilineTextAlignment(.leading).lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .help(task.map { "Open \($0.title)" } ?? "Pick today’s Top Thing")
        if task != nil {
          IconButton("chevron.down", label: "Change today’s Top Thing", size: 22) { choosing = true }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
      .contextMenu {
        if let task {
          Button(task.isDone ? "Mark not done" : "Mark done") { Actions.setDone(!task.isDone, task: task, store: store) }
          Button("Open") { Workspace.shared.openTask(task.id, env: env) }
        }
        Button("Change") { choosing = true }
      }
      .popover(isPresented: $choosing, arrowEdge: .bottom) { TopThingPicker { choosing = false } }
    } action: {
      Button("Plan today", action: review).buttonStyle(.ds(.ghost, size: .small))
    }
    .overlay {
      if targeting {
        RoundedRectangle(cornerRadius: Theme.Radius.card).strokeBorder(Theme.topThingText, lineWidth: 2)
          .allowsHitTesting(false)
      }
    }
    .dropDestination(for: String.self) { values, _ in
      defer { CalendarDrag.shared.end() }
      guard let value = values.first,
        let id = TaskDragPayload.priorityTask(value, blocks: store.blocks),
        TopThingLogic.choices(env).contains(where: { $0.id == id }) else { return false }
      TopThingLogic.set(id, env: env)
      return true
    } isTargeted: { targeting = $0 }
    .onAppear { TopThingLogic.autoPick(env) }
  }
}

/// Focus: the next (or live) block today; Start focus launches it. Nothing next → Plan today.
struct TodayFocusCard: View {
  var plan: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    FocusCardBody(engine: env.engine, plan: plan)
  }
}

/// The Focus card's content. While a session runs it shows that session and Open (the timer), not the next block.
private struct FocusCardBody: View {
  @ObservedObject var engine: FocusEngine
  var plan: () -> Void
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    if let session = engine.session {
      let goal = store.goal(session.goalId)
      TodayHeroCard(title: "Focusing") {
        HStack(alignment: .center, spacing: 10) {
          if let goal { GoalDot(goal: goal) }
          VStack(alignment: .leading, spacing: 2) {
            TodayBlockName(title: session.title, taskId: session.taskId)
            Text([goal?.title, engine.clockText + " left"].compactMap { $0 }.joined(separator: " · "))
              .font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted).lineLimit(1)
          }
        }
      } action: {
        Button("Open timer") { env.panels.widget() }.buttonStyle(.ds(.secondary, size: .regular))
      }
    } else {
      upNext
    }
  }

  @ViewBuilder private var upNext: some View {
    let upNext = env.upNext
    let next = upNext?.block
    TodayHeroCard(title: upNext?.title ?? "Up next") {
      if let next {
        let goal = store.goal(next.goalId)
        HStack(alignment: .center, spacing: 10) {
          if let goal { GoalDot(goal: goal) }
          VStack(alignment: .leading, spacing: 2) {
            TodayBlockName(title: next.title, taskId: next.taskId)
            // The goal's name shortens first; the time always shows in full.
            HStack(spacing: 0) {
              if let goal { Text(goal.title); Text(" · ").fixedSize() }
              Text(CalendarTileTime.range(next.start, next.end)).fixedSize().layoutPriority(1)
            }
            .font(Theme.Font.number(12.5, .regular)).foregroundStyle(Theme.muted).lineLimit(1)
          }
        }
      } else {
        Text("Nothing scheduled").font(Theme.Font.ui).foregroundStyle(Theme.muted)
      }
    } action: {
      if let next {
        Button {
          FocusLaunchSource.record(key: FocusOriginKey.upNext(next.id), blockId: next.id, taskId: next.taskId)
          env.startFocus(block: next)
        } label: {
          Label("Start focus", systemImage: "play.fill").labelStyle(.titleAndIcon)
        }
        .buttonStyle(.ds(.primary, size: .small))
        .focusOrigin(FocusOriginKey.upNext(next.id))
        if next.start <= AppClock.now {
          Button("Done") { Actions.setDone(true, block: next, env: env) }.buttonStyle(.ds(.secondary, size: .small))
        }
      } else {
        Button("Find time", action: plan).buttonStyle(.ds(.ghost, size: .small))
      }
    }
  }
}

/// Reflect: the evening check-in, with today's capacity as a thin bar (tap for the full breakdown and rest-day
/// options); after the evening starts it also shows how the day went. Its button opens the review that is due.
struct TodayReflectCard: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var capacityOpen = false
  /// Evening starts at 17:00, or at the end of work hours if that is earlier (matches the journal's evening template).
  static func isEvening(_ store: DataStore, calendar: Calendar) -> Bool {
    let minute = calendar.component(.hour, from: AppClock.now) * 60 + calendar.component(.minute, from: AppClock.now)
    let hours = store.settings.planner.hours
    let end = hours.isOvernight ? 17 * 60 : min(17 * 60, hours.endMinute)
    return minute >= end
  }
  var body: some View {
    let day = env.todaySpan
    let blocks = store.blocks(in: day).filter { !$0.kind.isReservation }
    let done = blocks.filter { $0.completedAt != nil }.count
    let load = DayLoad(day: env.todayWorkDay, env: env)
    TodayHeroCard(title: "Free time today") {
      Button { capacityOpen = true } label: {
        VStack(alignment: .leading, spacing: 7) {
          HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(load.isDayOff ? "Day off" : TimeFormat.duration(minutes: load.free)).font(Theme.Font.number(14.5, .semibold)).foregroundStyle(Theme.ink)
            if !load.isDayOff {
              Text("of \(TimeFormat.duration(minutes: load.open))").font(Theme.Font.ui).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 4)
            if Self.isEvening(store, calendar: env.calendar), !blocks.isEmpty {
              if done == blocks.count { MascotTile(pose: .resting, size: 20) }
              Text("\(done) of \(blocks.count) done").font(Theme.Font.number(12.5, .medium)).foregroundStyle(Theme.ink2)
                .lineLimit(1).fixedSize()
            } else if env.isRestDay(AppClock.now), !load.isDayOff {
              Text("Rest").font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
            }
          }
          StackedBar(
            segments: load.segments,
            height: 6)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).pointerStyle(.link)
      .help("Show the breakdown")
      .accessibilityLabel(load.isDayOff ? "Free time today: day off" : "Free time today: \(TimeFormat.duration(minutes: load.free)) of \(TimeFormat.duration(minutes: load.open)) free")
      .popover(isPresented: $capacityOpen, arrowEdge: .bottom) { CapacityCard().frame(width: 300).padding(6) }
    } action: {
      // The evening review that is due: season recap once the season ends, the weekly review on the week's last
      // work day, else the daily review.
      let sheet = env.reflectSheet
      Button(sheet == .recap ? "Season recap" : sheet == .weekly ? "Weekly review" : "Daily review") { env.sheet = sheet }
        .buttonStyle(.ds(.ghost, size: .small))
    }
  }
}

// MARK: - Schedule pieces

/// The name of what is on now or next. A task's name opens it in the Tasks tab.
struct TodayBlockName: View {
  let title: String
  let taskId: UUID?
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    let name = Text(title).font(TodayType.item).foregroundStyle(Theme.ink).lineLimit(1)
    if let task = store.task(taskId) {
      name.navLink("Open \(title)") { Workspace.shared.openTask(task.id, env: env) }
    } else {
      name
    }
  }
  /// False when the booking has no task to open.
  @MainActor static func open(_ block: Block, env: AppEnvironment) -> Bool {
    guard let task = env.store.task(block.taskId) else { return false }
    Workspace.shared.openTask(task.id, env: env)
    return true
  }
}

/// The goal a row belongs to: its colour dot and name.
struct TodayGoalLabel: View {
  let goal: Goal
  var body: some View {
    HStack(spacing: 5) {
      GoalDot(goal: goal, size: 7)
      Text(goal.title).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
    }
  }
}

/// Right-hand row status: a check when done, else an open circle that completes the block. Only the running and the
/// next block carry a word.
struct TodayRowStatus: View {
  enum Kind { case done, now, upNext, planned }
  let kind: Kind
  var toggle: (() -> Void)?
  var body: some View {
    let label = HStack(spacing: 6) {
      switch kind {
      case .now: Text("Now").font(Theme.Font.bodyMedium).foregroundStyle(Theme.okText)
      case .upNext: Text("Next").font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink2)
      case .done, .planned: EmptyView()
      }
      if kind == .done {
        Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.ink2).frame(width: 16, height: 16)
      } else if toggle != nil {
        Circle().strokeBorder(Theme.muted.opacity(0.7), lineWidth: 1.5).frame(width: 16, height: 16)
      }
    }
    .frame(height: 26)
    .fixedSize()
    if let toggle {
      Button(action: toggle) { label.contentShape(Rectangle()) }
        .buttonStyle(.plain).pointerStyle(.link)
        .accessibilityLabel(kind == .done ? "Mark not done" : "Mark done")
        .help(kind == .done ? "Mark not done" : "Mark done")
    } else {
      label
    }
  }
}

// MARK: - Habits

/// One line per habit: name, schedule and this week's progress dots; tapping the dots checks today.
struct TodayHabitsCard: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var maxRows = 4
  static let rowHeight: CGFloat = 48
  /// Card height for `rows` habit rows (header included), so Today can budget its column.
  static func height(rows: Int) -> CGFloat { rows == 0 ? 0 : 14 * 2 + 22 + 8 + CGFloat(rows) * rowHeight }
  var body: some View {
    let habits = Array(store.habits.prefix(max(1, maxRows)))
    if !habits.isEmpty {
      Card(padding: 0) {
        VStack(alignment: .leading, spacing: 0) {
          HStack {
            Text("Habits").font(TodayType.card).foregroundStyle(Theme.ink).navLink("Open Habits") { env.go(.habits) }
            Spacer()
            if store.habits.count > habits.count {
              LinkButton(title: "All \(store.habits.count)") { env.screen = .habits }
            }
          }
          .frame(height: 22)
          .padding(.bottom, 8)
          ForEach(habits) { h in row(h).frame(height: Self.rowHeight) }
        }
        // Same 18 pt side inset as Schedule and Inbox, so the side column's titles and rows line up.
        .padding(.horizontal, 18).padding(.vertical, 14)
      }
    }
  }

  private func schedule(_ h: Habit) -> String {
    switch h.schedule {
    case .daily: return "daily"
    case .timesPerWeek: return "\(h.timesPerWeek)×/wk"
    case .weekdays:
      let n = h.weekdays.isEmpty ? 7 : h.weekdays.count
      return n == 7 ? "daily" : "\(n)×/wk"
    }
  }

  private func row(_ h: Habit) -> some View {
    let cal = env.calendar
    let today = cal.startOfDay(for: env.todayWorkDay)
    let week = cal.dateInterval(of: .weekOfYear, for: today)!
    let days = (0..<7).compactMap { cal.date(byAdding: .day, value: $0, to: week.start) }
    let auto = env.habitAuto(h)
    let summary = env.habitSummary(h)
    let color = Theme.goal(h.colorIndex).solid
    // Circle states: met / today (open) / other.
    let marks: [(filled: Bool, today: Bool)] = {
      switch h.schedule {
      case .timesPerWeek:
        let n = max(1, min(7, h.timesPerWeek))
        return (0..<n).map { ($0 < summary.thisWeek, false) }
      case .daily, .weekdays:
        let due = days.filter { HabitStats.isDue(h, on: $0, calendar: cal) }
        return due.map { (HabitStats.isMet(h, value: HabitStats.value(h, on: $0, auto: auto)), cal.isDate($0, inSameDayAs: today)) }
      }
    }()
    return HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 1) {
        Text(h.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
          .lineLimit(2).fixedSize(horizontal: false, vertical: true)
          .navLink("Open \(h.title) in Habits") { env.openHabit(h.id) }
        Text(env.isRestDay(env.todayWorkDay) ? "Optional today" : schedule(h))
          .font(Theme.Font.micro).foregroundStyle(Theme.muted).lineLimit(1)
      }
      .layoutPriority(1)
      Spacer(minLength: 6)
      Button { Actions.toggleHabitToday(h, env: env) } label: {
        HStack(spacing: 3) {
          ForEach(Array(marks.enumerated()), id: \.offset) { _, m in
            ZStack {
              Circle().strokeBorder(m.today ? Theme.ink2.opacity(0.6) : Theme.line2, lineWidth: 1.25)
              if m.filled { Circle().fill(color) }
            }
            .frame(width: 9, height: 9)
          }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).pointerStyle(.link)
      .fixedSize()
      .help(summary.doneToday ? "Uncheck today" : "Check today")
      .accessibilityLabel("\(h.title): \(summary.doneToday ? "done today" : "not done today")")
    }
  }
}


extension View {
  /// A quiet link: the text keeps its look, gets the link pointer and a hover underline, and runs `action`.
  func navLink(_ help: String, action: @escaping () -> Void) -> some View { modifier(NavLink(help: help, action: action)) }
}

private struct NavLink: ViewModifier {
  let help: String
  let action: () -> Void
  @State private var hover = false
  func body(content: Content) -> some View {
    content
      .underline(hover, color: Theme.faint)
      .contentShape(Rectangle())
      .onTapGesture(perform: action)
      .onHover { hover = $0 }
      .pointerStyle(.link)
      .help(help)
      .accessibilityAddTraits(.isLink)
      .accessibilityAction(.default, action)
  }
}
