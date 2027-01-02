import DoBearCore
import DoBearPlanner
import SwiftUI
import UserNotifications

// MARK: - Environment helpers

extension AppEnvironment {
  /// Auto-check values (matching completed sessions, blocks, tasks) per habit.
  /// Generated habit tasks credit the habit directly, so they are left out of title matching (no double count).
  func habitAuto(_ habit: Habit) -> [Date: Double] {
    let tasks = store.tasks
    var out = HabitStats.autoValues(
      habit: habit, goals: store.data.goals, tasks: tasks.filter { $0.habitId == nil }, blocks: store.blocks,
      sessions: store.sessions, calendar: calendar, preferences: store.settings.planner)
    for (day, v) in HabitTasks.credits(habit: habit, tasks: tasks, calendar: calendar, preferences: store.settings.planner) {
      out[day] = max(out[day] ?? 0, v)
    }
    return out
  }
  /// Creates today's habit tasks (idempotent: deterministic ids, never duplicates, skips rest days).
  func syncHabitTasks() {
    let new = HabitTasks.plan(
      habits: store.habits, tasks: store.data.tasks, today: todayWorkDay, calendar: calendar, now: AppClock.now,
      restDays: store.settings.planner.restDays)
    guard !new.isEmpty else { return }
    store.mutate(undoable: false) { data in
      let ids = Set(data.tasks.map(\.id))
      data.tasks += new.filter { !ids.contains($0.id) }
    }
  }
  func habitSummary(_ habit: Habit) -> HabitStats.Summary {
    HabitStats.streak(HabitStats.withRest(habit, store.settings.planner.restDays, calendar: calendar), auto: habitAuto(habit), today: todayWorkDay, calendar: calendar)
  }
  /// Check (or add one to a count / the target's minutes) for today; tapping a met habit clears today.
  func toggleHabitToday(_ button: Habit) {
    guard let habit = store.habits.first(where: { $0.id == button.id }) else { return }
    var h = habit
    let today = calendar.startOfDay(for: todayWorkDay)
    let auto = habitAuto(habit)
    let current = HabitStats.value(habit, on: today, auto: auto)
    h.skips.remove(today)
    switch habit.target {
    case .check: h.completions[today] = HabitStats.isMet(habit, value: current) ? 0 : 1
    case .count: h.completions[today] = HabitStats.isMet(habit, value: current) ? 0 : current + 1
    case .minutes: h.completions[today] = HabitStats.isMet(habit, value: current) ? 0 : max(current, habit.targetValue)
    }
    store.upsertHabit(h)
    // Keep today's generated task in step with the habit check.
    let met = HabitStats.isMet(habit, value: h.completions[today] ?? 0)
    store.mutate(undoable: false) { data in
      // Weekly sessions share a due date. A tick belongs to one session, and clearing it
      // must never reopen work done on another day.
      if habit.schedule == .timesPerWeek {
        let planner = data.settings.planner
        let onToday = { (d: Date) in self.calendar.isDate(planner.anchorDay(containing: d, calendar: self.calendar), inSameDayAs: today) }
        let booked = Set(data.blocks.filter { !$0.isDeleted && onToday($0.start) }.compactMap(\.taskId))
        let candidates = data.tasks.indices.filter { i in
          let task = data.tasks[i]
          guard task.habitId == habit.id, !task.isDeleted else { return false }
          if !met { return task.completedAt.map(onToday) == true }
          return !task.isDone && (booked.contains(task.id) || task.dueDate.map { self.calendar.isDate($0, inSameDayAs: today) } == true)
        }
        if let i = candidates.first(where: { booked.contains(data.tasks[$0].id) }) ?? candidates.first {
          data.tasks[i].completedAt = met ? AppClock.now : nil
          data.tasks[i].updatedAt = AppClock.now
        }
        return
      }
      for i in data.tasks.indices
      where data.tasks[i].habitId == habit.id && data.tasks[i].deletedAt == nil
        && data.tasks[i].dueDate.map({ self.calendar.isDate($0, inSameDayAs: today) }) == true
        && (data.tasks[i].completedAt != nil) != met {
        data.tasks[i].completedAt = met ? AppClock.now : nil
        data.tasks[i].updatedAt = AppClock.now
      }
    }
  }
  func restHabitToday(_ button: Habit) {
    guard let habit = store.habits.first(where: { $0.id == button.id }) else { return }
    var h = habit
    let today = calendar.startOfDay(for: todayWorkDay)
    if h.skips.contains(today) { h.skips.remove(today) } else { h.skips.insert(today) }
    store.upsertHabit(h)
  }
}

extension Habit {
  var scheduleText: String {
    switch schedule {
    case .daily: return "Every day"
    case .timesPerWeek: return "\(timesPerWeek)× a week"
    case .weekdays:
      let cal = AppCalendar.current
      let days = weekdays.sorted { (($0 + 5) % 7) < (($1 + 5) % 7) }
      return days.isEmpty ? "Every day" : days.map { cal.shortWeekdaySymbols[$0 - 1] }.joined(separator: " ")
    }
  }
  var targetText: String? {
    switch target {
    case .check: nil
    case .count: "\(Int(targetValue))×"
    case .minutes: "\(Int(targetValue)) min"
    }
  }
}

/// Changes when habit tasks may need generating: the habits, or the day.
struct HabitTaskKey: Equatable {
  let habits: [Date]
  let day: Date
  @MainActor init(store: DataStore) {
    habits = store.habits.map(\.updatedAt)
    day = AppCalendar.today(now: AppClock.now)
  }
}

// MARK: - Reminders

enum HabitReminders {
  /// What the reminders depend on, so an entry for another day doesn't book them again.
  struct Wanted: Equatable {
    let id: UUID, title: String, minute: Int, days: [Int?], body: String
    /// Today, when the habit is already done or resting: no reminder is needed, and the next ones stay.
    let quietDay: Date?
    @MainActor init?(_ h: Habit, now: Date = AppClock.now) {
      guard let minute = h.reminderMinute, !h.isDeleted, !h.archived else { return nil }
      id = h.id
      title = h.title
      self.minute = minute
      days = h.schedule == .weekdays && !h.weekdays.isEmpty ? h.weekdays.sorted() : [nil]
      body = h.targetText ?? "Time for it"
      let today = AppCalendar.current.startOfDay(for: now)
      quietDay = h.skips.contains(today) || HabitStats.isMet(h, value: h.completions[today] ?? 0) ? today : nil
    }
    private func weekly(_ day: Int?) -> DateComponents { DateComponents(hour: minute / 60, minute: minute % 60, weekday: day) }
    /// The same times every day or week.
    var usual: [(key: String, at: DateComponents, repeats: Bool)] { days.map { ("\($0 ?? 0)", weekly($0), true) } }
    /// When to remind. Every time repeats each day or week, except that a quiet day's weekday waits for the next two weeks.
    @MainActor var times: [(key: String, at: DateComponents, repeats: Bool)] {
      let cal = AppCalendar.current
      guard let quietDay else { return usual }
      let off = cal.component(.weekday, from: quietDay)
      return (days == [nil] ? Array(1...7) : days.compactMap { $0 }).flatMap { day -> [(key: String, at: DateComponents, repeats: Bool)] in
        guard day == off else { return [("\(day)", weekly(day), true)] }
        return [1, 2].compactMap { week in
          guard let date = cal.date(byAdding: .day, value: 7 * week, to: quietDay) else { return nil }
          var at = cal.dateComponents([.year, .month, .day], from: date)
          at.hour = minute / 60
          at.minute = minute % 60
          return ("\(day).\(week)", at, false)
        }
      }
    }
  }
  /// Repeating local notifications at each habit's reminder time (scheduled weekdays only). The data drives them, so a
  /// habit changed by undo, the Coach or an import is covered too.
  @MainActor private static var revision = 0
  @MainActor private static var writing: Task<Void, Never>?
  @MainActor static func update(_ wanted: [Wanted]) {
    guard Bundle.main.bundleURL.pathExtension == "app" else { return }
    revision += 1
    let token = revision, before = writing
    writing = Task {
      // One at a time: a reminder still being added by the last one would be missed below, and go on for a deleted habit.
      await before?.value
      guard token == revision else { return }
      let center = UNUserNotificationCenter.current()
      let pending = await center.pendingNotificationRequests()
      guard token == revision else { return }
      center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("habit.") })
      guard !wanted.isEmpty, await BlockNotifications.isAllowed() else { return }
      // The system keeps a limited number. With very many habits, a done one rings again rather than another going missing.
      let fits = wanted.reduce(0) { $0 + $1.times.count } <= 50
      for h in wanted {
        for time in fits ? h.times : h.usual {
          // A newer change (a deleted habit) replaces this one.
          guard token == revision else { return }
          let content = UNMutableNotificationContent()
          content.title = h.title
          content.body = h.body
          content.sound = .default
          let id = "habit.\(h.id.uuidString).\(time.key)"
          try? await center.add(
            .init(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: time.at, repeats: time.repeats)))
        }
      }
    }
  }
}

// MARK: - Screen

struct HabitsView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var editing: Habit?

  /// A link from elsewhere (Today) asked for one habit: open it.
  private func openFocused() {
    guard let id = env.focusHabit else { return }
    env.focusHabit = nil
    editing = store.habits.first { $0.id == id }
  }
  static let weeks = 13

  var body: some View {
    let habits = store.habits
    let autos = Dictionary(uniqueKeysWithValues: habits.map { ($0.id, env.habitAuto($0)) })
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        PageHeader("Habits") {
          Button { editing = Habit(title: "", colorIndex: habits.count % 8, order: habits.count) } label: {
            Label("New habit", systemImage: "plus")
          }
          .buttonStyle(.ds(.secondary))
        }
        if habits.isEmpty {
          Card {
            EmptyState(symbol: "square.grid.3x3", title: "No habits yet") {
              Button("New habit") { editing = Habit(title: "") }.buttonStyle(.ds(.secondary))
            }
          }
        } else {
          combined(habits, autos: autos).dsReveal(0)
          VStack(spacing: 0) {
            ForEach(Array(habits.enumerated()), id: \.element.id) { i, habit in
              Hairline()
              HabitCard(habit: habit, auto: autos[habit.id] ?? [:], edit: { editing = habit }).dsReveal(i + 1)
            }
          }
        }
        let archived = (store.data.habits ?? []).filter { $0.archived && !$0.isDeleted }
        if !archived.isEmpty {
          ArchivedChips(items: archived.map { .init(id: $0.id, title: $0.title, dot: Theme.goal($0.colorIndex).solid) }) { id in
            guard var h = archived.first(where: { $0.id == id }) else { return }
            h.archived = false
            store.upsertHabit(h)
          }
        }
      }
      .pageColumn(bottom: 18)
    }.background(Theme.surface)
    .onAppear { openFocused() }
    .onChange(of: env.focusHabit) { openFocused() }
    .sheet(item: $editing) { habit in
      HabitEditor(habit: habit) { saved in
        if let saved { store.upsertHabit(saved) }
        editing = nil
      }
      .doBearAppearance()
    }
  }

  private func combined(_ habits: [Habit], autos: [UUID: [Date: Double]]) -> some View {
    let days = HabitStats.combinedGrid(habits, auto: autos, weeks: Self.weeks, today: env.todayWorkDay, calendar: env.calendar)
    let today = env.calendar.startOfDay(for: env.todayWorkDay)
    func met(_ h: Habit) -> Bool { HabitStats.isMet(h, value: HabitStats.value(h, on: today, auto: autos[h.id] ?? [:])) }
    // A habit you're resting, or that isn't due today, isn't waiting to be done.
    let due = habits.filter { met($0) || HabitStats.isDue($0, on: today, calendar: env.calendar) && !$0.skips.contains(today) }.count
    let done = habits.filter(met).count
    let perfect = days.filter { $0.state == .done }.count
    return HStack(spacing: 16) {
      ZStack {
        Circle().stroke(Theme.surface3, lineWidth: 5)
        Circle().trim(from: 0, to: CGFloat(done) / CGFloat(max(due, 1)))
          .stroke(Theme.ok, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
        Text(due == 0 ? "–" : "\(done)/\(due)").font(Theme.Font.number(17, .semibold))
      }.frame(width: 62, height: 62).padding(.leading, 3)
      VStack(alignment: .leading, spacing: 5) {
        Text("Completed today").font(Theme.Font.heading)
        Text("\(perfect) full \(perfect == 1 ? "day" : "days") in the last \(Self.weeks) weeks")
          .font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
      Spacer(minLength: 0)
      HStack(spacing: 18) {
        Text("Current streak").frame(width: 96)
        Text("Best streak").frame(width: 96)
        ConsistencyGrid(days: days, color: Theme.ok, calendar: env.calendar, cell: 10)
          .padding(.leading, -15)
      }.font(Theme.Font.uiMedium).foregroundStyle(Theme.muted)
        .padding(.trailing, 44)
    }
    .padding(.vertical, 4)
  }
}

private struct HabitCard: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  let habit: Habit
  let auto: [Date: Double]
  let edit: () -> Void
  var body: some View {
    let cal = env.calendar
    let s = HabitStats.streak(HabitStats.withRest(habit, store.settings.planner.restDays, calendar: cal), auto: auto, today: env.todayWorkDay, calendar: cal)
    let color = Theme.goal(habit.colorIndex).solid
    let today = cal.startOfDay(for: env.todayWorkDay)
    let resting = habit.skips.contains(today)
    let unit = s.unit == .days ? "day" : "week"
    HStack(alignment: .center, spacing: 18) {
      HabitCheck(done: s.doneToday, resting: resting, color: color, partial: s.todayValue > 0 && !s.doneToday) {
        withAnimation(DS.animation(Theme.Motion.snappy)) { Actions.toggleHabitToday(habit, env: env) }
      }
      VStack(alignment: .leading, spacing: 4) {
        Text(habit.title).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink).lineLimit(1)
        HStack(spacing: 6) {
          Text([habit.scheduleText, habit.targetText, area?.name].compactMap { $0 }.joined(separator: " · "))
            .font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1)
          if habit.link != nil && !auto.isEmpty {
            Image(systemName: "link").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(Theme.faint)
              .help("Auto-checks from \(habit.link ?? "")")
          }
        }
        if habit.schedule == .timesPerWeek { metric("\(s.thisWeek)/\(habit.timesPerWeek)", "this week", strong: false) }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle()).onTapGesture(perform: edit)
      streakValue(s.current, unit: unit)
      streakValue(s.best, unit: unit)
      ConsistencyGrid(
        days: HabitStats.grid(habit, auto: auto, weeks: HabitsView.weeks, today: env.todayWorkDay, calendar: cal),
        color: color, calendar: cal, cell: 10, showLabels: false)
      Menu {
        Button("Edit", action: edit)
        Button(resting ? "Undo rest day" : "Rest today") { env.restHabitToday(habit) }
        Divider()
        Button("Archive") {
          var h = habit
          h.archived = true
          store.upsertHabit(h)
        }
        Button("Delete", role: .destructive) {
          var h = habit
          h.deletedAt = AppClock.now
          store.upsertHabit(h)
          let store = store
          DeleteUndo.shared.show("Habit deleted") {
            h.deletedAt = nil
            store.upsertHabit(h)
          }
        }
      } label: {
        MoreIcon()
      }
      .iconMenu()
    }
    .padding(.vertical, 10)
  }
  private var area: LifeArea? {
    let id = habit.areaId ?? store.goal(habit.goalId)?.areaId
    return store.settings.areas.first { $0.id == id }
  }
  private func streakValue(_ count: Int, unit: String) -> some View {
    Text(count == 0 ? "–" : "\(count) \(unit)" + (count == 1 ? "" : "s"))
      .font(Theme.Font.number(14, .medium)).foregroundStyle(count > 0 ? Theme.ink : Theme.muted)
      .frame(width: 96)
  }

  private func metric(_ value: String, _ label: String, strong: Bool) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 4) {
      Text(value).font(Theme.Font.number(13, .semibold)).foregroundStyle(strong ? Theme.ink : Theme.ink2)
      Text(label).font(Theme.Font.caption).foregroundStyle(Theme.muted)
    }
  }
}

/// Round check: filled when done, a dashed ring on a rest day.
struct HabitCheck: View {
  let done: Bool
  var resting = false
  let color: Color
  var partial = false
  var size: CGFloat = 30
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      ZStack {
        if done {
          Circle().fill(color)
          Image(systemName: "checkmark").font(.system(size: size * 0.4, weight: .bold)).foregroundStyle(.white)
        } else if resting {
          Circle().strokeBorder(Theme.line2, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
          Image(systemName: "moon.zzz").font(.system(size: size * 0.36, weight: .medium)).foregroundStyle(Theme.faint)
        } else {
          Circle().strokeBorder(partial ? color : Theme.line2, lineWidth: 1.8)
          if partial { Circle().fill(color.opacity(0.22)).padding(4) }
        }
      }
      .frame(width: size, height: size)
      .contentShape(Circle())
    }
    .buttonStyle(RowButtonStyle(radius: size / 2, hoverFill: .clear, pressScale: 0.9))
    .accessibilityLabel(done ? "Done today" : "Mark done today")
  }
}

/// GitHub-style grid: one column per week, rows are weekdays.
struct ConsistencyGrid: View {
  let days: [HabitStats.GridDay]
  let color: Color
  let calendar: Calendar
  var cell: CGFloat = 12
  var showLabels = true
  var body: some View {
    let weeks = stride(from: 0, to: days.count, by: 7).map { Array(days[$0..<min(days.count, $0 + 7)]) }
    let names = (0..<7).map { calendar.veryShortWeekdaySymbols[($0 + calendar.firstWeekday - 1) % 7] }
    VStack(alignment: .leading, spacing: 4) {
      if showLabels {
        HStack(spacing: 3) {
          Color.clear.frame(width: 12, height: 10)
          ForEach(weeks.indices, id: \.self) { w in
            let first = weeks[w].first!.date
            let month = { (i: Int) in calendar.component(.month, from: weeks[i].first!.date) }
            // The first column only gets a label when its month lasts long enough not to collide ("AugSep").
            let showMonth = w == 0
              ? month(min(2, weeks.count - 1)) == month(0)
              : month(w) != month(w - 1)
            Text(showMonth ? first.formatted(.appDate.month(.abbreviated)) : "")
              .font(.system(size: 9.5)).foregroundStyle(Theme.faint).fixedSize()
              .frame(width: cell, alignment: .leading)
          }
        }
      }
      HStack(alignment: .top, spacing: 3) {
        if showLabels {
          VStack(spacing: 3) {
            ForEach(0..<7, id: \.self) { d in
              Text(d % 2 == 0 ? names[d] : "").font(.system(size: 9)).foregroundStyle(Theme.faint)
                .frame(width: 12, height: cell)
            }
          }
        }
        ForEach(weeks.indices, id: \.self) { w in
          VStack(spacing: 3) {
            ForEach(weeks[w]) { day in
              RoundedRectangle(cornerRadius: cell / 4, style: .continuous)
                .fill(fill(day))
                .overlay {
                  if day.state == .skipped {
                    RoundedRectangle(cornerRadius: cell / 4, style: .continuous)
                      .strokeBorder(Theme.line2, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                  }
                }
                .frame(width: cell, height: cell)
                .help(TimeFormat.date(day.date))
            }
          }
        }
      }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Days done: \(days.filter { $0.state == .done }.count)")
  }
  private func fill(_ day: HabitStats.GridDay) -> Color {
    switch day.state {
    case .future, .skipped: return .clear
    case .done: return color
    case .partial: return color.opacity(0.25 + 0.5 * day.level)
    case .missed: return Theme.line
    case .open: return Theme.surface2
    }
  }
}

// MARK: - Editor

struct HabitEditor: View {
  @EnvironmentObject var store: DataStore
  @State var habit: Habit
  private let isNew: Bool
  let done: (Habit?) -> Void
  @State private var reminderOn = false
  @State private var reminder = AppCalendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date())!

  init(habit: Habit, done: @escaping (Habit?) -> Void) {
    _habit = State(initialValue: habit)
    isNew = habit.title.isEmpty
    self.done = done
  }

  var body: some View {
    SheetChrome(title: isNew ? "New habit" : "Edit habit", width: 500, close: { done(nil) }, draft: true) {
      VStack(spacing: 0) {
        TextField("Habit", text: $habit.title).fieldWell(height: 34).padding(.bottom, 8)
        FormRow("Schedule") {
          SegmentedPills(values: HabitScheduleKind.allCases, selection: $habit.schedule) {
            switch $0 { case .daily: "Every day"; case .weekdays: "On set days"; case .timesPerWeek: "Times a week" }
          }
        }
        if habit.schedule == .weekdays {
          FormRow("Days") {
            HStack(spacing: 4) {
              ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { d in
                let on = habit.weekdays.contains(d)
                Button {
                  if on { habit.weekdays.remove(d) } else { habit.weekdays.insert(d) }
                } label: {
                  Text(AppCalendar.current.veryShortWeekdaySymbols[d - 1]).font(Theme.Font.bodyMedium)
                    .foregroundStyle(on ? Theme.onInk : Theme.ink2)
                    .frame(width: 26, height: 26)
                    .background(on ? Theme.ink : Theme.surface2, in: Circle())
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
        if habit.schedule == .timesPerWeek {
          FormRow("Times a week") {
            ValueStepper(
              text: "\(habit.timesPerWeek)×", atMin: habit.timesPerWeek <= 1, atMax: habit.timesPerWeek >= 7, decrement: { habit.timesPerWeek = max(1, habit.timesPerWeek - 1) },
              increment: { habit.timesPerWeek = min(7, habit.timesPerWeek + 1) })
          }
        }
        FormRow("Time", divider: false) {
          HStack(spacing: 8) {
            if reminderOn {
              DatePicker("Time", selection: $reminder, displayedComponents: .hourAndMinute).labelsHidden()
            }
            DSSwitch(isOn: $reminderOn)
          }
        }
        MoreOptions(startOpen: habit.target != .check || habit.goalId != nil || habit.areaId != nil || habit.link != nil) {
          VStack(spacing: 0) {
                FormRow("Takes") {
                  ValueStepper(
                    text: "\(habit.sessionMinutes) min", atMin: habit.sessionMinutes <= 5, atMax: habit.sessionMinutes >= 480,
                    decrement: { habit.durationMinutes = max(5, habit.sessionMinutes - 5) },
                    increment: { habit.durationMinutes = min(480, habit.sessionMinutes + 5) })
                  .help(habit.schedule == .timesPerWeek ? "Length of each session; one block per session is planned" : "Length of the block planned for it")
                }
                FormRow("Target") {
                  HStack(spacing: 8) {
                    SegmentedPills(values: HabitTargetKind.allCases, selection: $habit.target) {
                      switch $0 { case .check: "Done"; case .count: "Count"; case .minutes: "Minutes" }
                    }
                    if habit.target != .check {
                      let step: Double = habit.target == .minutes ? 5 : 1
                      ValueStepper(
                        text: habit.target == .minutes ? "\(Int(habit.targetValue)) min" : "\(Int(habit.targetValue))×", atMin: habit.targetValue <= step, atMax: habit.targetValue >= 600,
                        decrement: { habit.targetValue = max(step, ((habit.targetValue / step).rounded(.up) - 1) * step) },
                        increment: { habit.targetValue = min(600, ((habit.targetValue / step).rounded(.down) + 1) * step) })
                    }
                  }
                }
                FormRow("Goal") {
                  Picker("Goal", selection: $habit.goalId) {
                    Text("None").tag(UUID?.none)
                    ForEach(store.goals) { Text($0.title.menuTitle()).tag(Optional($0.id)) }
                  }
                  .dsMenu()
                }
                FormRow("Area") {
                  Picker("Area", selection: $habit.areaId) {
                    Text(store.goal(habit.goalId).flatMap { g in store.settings.areas.first { $0.id == g.areaId }?.name.menuTitle() } ?? "From goal")
                      .tag(UUID?.none)
                    ForEach(store.settings.areas) { Text($0.name.menuTitle()).tag(Optional($0.id)) }
                  }
                  .dsMenu()
                }
                FormRow("Auto-check from") {
                  TextField("Routine or task title", text: Binding(get: { habit.link ?? "" }, set: { habit.link = $0.isEmpty ? nil : $0 }))
                    .fieldWell(height: 28).frame(width: 220)
                }
                FormRow("Colour", divider: false) {
                  HStack(spacing: 6) {
                    ForEach(0..<8, id: \.self) { i in
                      Button { habit.colorIndex = i } label: {
                        Circle().fill(Theme.goal(i).solid).frame(width: 16, height: 16)
                          .overlay(Circle().strokeBorder(Theme.ink, lineWidth: habit.colorIndex == i ? 2 : 0).padding(-3))
                      }
                      .buttonStyle(.plain)
                      .accessibilityLabel(Theme.goalColorNames[i])
                    }
                  }
                }
          }
        }
        .padding(.top, 10)
      }
    } footer: {
      Button("Cancel") { done(nil) }.buttonStyle(.ds(.secondary))
      Button("Save") {
        var h = habit
        h.title = h.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = AppCalendar.current.dateComponents([.hour, .minute], from: reminder)
        h.reminderMinute = reminderOn ? (parts.hour ?? 8) * 60 + (parts.minute ?? 0) : nil
        // Ticks and rest days made while this was open stay.
        if let now = store.habits.first(where: { $0.id == h.id }) { h.completions = now.completions; h.skips = now.skips }
        done(h)
      }
      .buttonStyle(.ds(.primary))
      .keyboardShortcut(.defaultAction)
      .disabled(habit.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .onAppear {
      if let m = habit.reminderMinute {
        reminderOn = true
        reminder = AppCalendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date())!
      }
    }
  }
}

// MARK: - Today strip
