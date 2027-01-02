import DoBearAI
import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI

/// Week / 3-day / day / month calendar. Mockup 01-week: 52 pt gutter, 58 pt day headers with load bars,
/// 64 pt hours, goal-tinted task blocks with a check circle, grey meetings, hatched private time,
/// dashed indigo proposals, a red now line.
struct CalendarView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @AppStorage("workDaysOnly") var workDaysOnly = Defaults.hideWeekends
  /// Two-finger horizontal swipe over the day headers pages the period.
  @State private var pageSwipe = PageSwipeTracker()
  @State private var hoursOverride: Bool?
  private var fullHours: Bool { hoursOverride ?? (store.settings.planner.showWholeDay == true) }
  static let gutter: CGFloat = 52
  /// Height of the strips above and below the hours that hold the "N earlier" / "N later" chips.
  static let edge: CGFloat = 20

  var days: [Date] {
    Self.days(env.period, on: env.selectedDate, only: workDaysOnly ? store.settings.planner.workDays : nil, calendar: env.calendar)
  }

  /// The days on show. `only` hides the other weekdays of a week; with no work days at all there is nothing to hide.
  static func days(_ period: CalendarPeriod, on date: Date, only: Set<Int>?, calendar cal: Calendar) -> [Date] {
    let start = period == .week ? cal.dateInterval(of: .weekOfYear, for: date)!.start : cal.startOfDay(for: date)
    let all = (0..<(period == .week ? 7 : period == .three ? 3 : 1)).map { cal.date(byAdding: .day, value: $0, to: start)! }
    guard period == .week, let only else { return all }
    let kept = all.filter { only.contains(cal.component(.weekday, from: $0)) }
    return kept.isEmpty ? all : kept
  }

  var body: some View {
    VStack(spacing: 0) {
      toolbar
      Hairline()
      Group {
        if env.period == .today {
          // Today is a mode of the calendar: the old Today screen, unchanged, under the calendar toolbar.
          TodayView(embedded: true).background(Theme.canvas)
            .transition(.pageIn(y: 4))
        } else if env.period == .month {
          MonthGrid().transition(.pageIn(y: 4))
        } else {
          VStack(spacing: 0) {
            dayHeaders
            Hairline()
            AllDayStrip(days: days)
            TimeGrid(days: days, revealed: Binding(get: { fullHours }, set: { hoursOverride = $0 }))
          }
          .transition(.pageIn(y: 4))
        }
      }
      // Today, Month and the time grid cross-fade. Day, 3 Days and Week share one TimeGrid (it keeps its scroll
      // position), so those dip and slide instead. Paging arrows slide in their direction.
      .onChange(of: store.settings.planner.showWholeDay) { hoursOverride = nil }
      .modeFade(env.period)
      .pagingFade(key: env.calendar.startOfDay(for: env.selectedDate).timeIntervalSinceReferenceDate)
      .motion(value: periodKind)
    }
    // The "create here" menu for a grid selection, drawn above every day column.
    .overlay { CreateMenuOverlay() }
    .overlay(alignment: .bottomTrailing) { ReplanBearOverlay() }
    .background(Theme.surface)
    .modifier(RestDayCoachPresentation())
    .onChange(of: env.period) { CalendarMemory.remember(env.period) }
  }

  /// Which top-level body is shown (the transition key). Day, 3 Days and Week are one kind.
  private var periodKind: Int { env.period == .today ? 0 : env.period == .month ? 1 : 2 }

  private var title: String {
    let date = env.selectedDate
    if env.period == .today { return TimeFormat.longDay(AppClock.now) }
    if env.period == .day { return TimeFormat.longDay(date) }
    return date.formatted(.appDate.month(.wide).year())
  }

  private var shortTitle: String {
    let date = env.period == .today ? AppClock.now : env.selectedDate
    if env.period == .today || env.period == .day { return TimeFormat.weekdayDate(date) }
    return date.formatted(.appDate.month(.abbreviated).year())
  }

  /// Day modes only: "25 Nov" when even the abbreviated weekday doesn't fit.
  private var tinyTitle: String {
    let date = env.period == .today ? AppClock.now : env.selectedDate
    if env.period == .today || env.period == .day { return TimeFormat.date(date) }
    return shortTitle
  }

  private func titleText(_ s: String) -> some View {
    Text(s).font(Theme.Font.title).tracking(-0.2).foregroundStyle(Theme.ink).lineLimit(1)
      .contentTransition(.numericText())
  }

  /// Full toolbar when it fits; otherwise a compact one (short title, small segments). Labels never truncate.
  private var toolbar: some View {
    ViewThatFits(in: .horizontal) {
      toolbarRow(title: title, size: .regular)
      toolbarRow(title: shortTitle, size: .small)
      // Narrow (sidebar shown at the minimum window): keep the title, the Coach button goes icon-only.
      toolbarRow(title: shortTitle, size: .small, iconOnly: true)
      toolbarRow(title: tinyTitle, size: .small, iconOnly: true)
      toolbarRow(title: nil, size: .small, iconOnly: true)
    }
    .padding(.trailing, 18)
    .shellHeaderInset(base: 18)
    .frame(height: 52)
  }

  private func toolbarRow(title: String?, size: DSButtonSize, iconOnly: Bool = false) -> some View {
    HStack(spacing: size == .small ? 8 : 12) {
      if let title { titleText(title).fixedSize() }
      if env.period != .today {
        HStack(spacing: 2) {
          IconButton("chevron.left", label: "Previous", size: 24, weight: .semibold) {
            withAnimation(DS.animation(Theme.Motion.surface)) { env.navigate(-1) }
          }
          IconButton("chevron.right", label: "Next", size: 24, weight: .semibold) {
            withAnimation(DS.animation(Theme.Motion.surface)) { env.navigate(1) }
          }
        }
        Button("Today") { withAnimation(DS.animation(Theme.Motion.surface)) { env.selectedDate = AppClock.now } }
          .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      }
      Spacer(minLength: 8)
      // Q5: work that didn't fit stays visible on the week ("2 h not placed").
      if env.period == .week && !iconOnly { NotPlacedChip() }
      // Today is its own sidebar destination; the switcher holds the calendar views only. Picking one from Today
      // opens that view of the calendar, on today's date.
      SegmentedPills(values: [CalendarPeriod.day, .three, .week, .month], selection: calendarPeriod, size: size) { $0.rawValue }
        .fixedSize()
      replanButton(size, iconOnly: iconOnly).fixedSize()
      if env.period == .today || env.period == .day {
        Menu {
          if env.period == .today {
            Button("Daily review") { env.sheet = .daily }
            Button("Weekly review") { env.sheet = .weekly }
            Divider()
          }
          RestDayMenuItems(day: env.period == .today ? AppClock.now : env.selectedDate)
        } label: {
          MoreIcon()
        }
        .iconMenu()
        .help("More")
        .accessibilityLabel("More")
      }
      IconButton("lock.shield", label: "Protected time", size: 28) {
        Workspace.shared.newProtected = .on(env.shownDay, calendar: env.calendar)
      }
      .fixedSize()
      // New: Task / Event (and Quick capture, which this button used to open).
      NewItemMenu(day: env.shownDay, includeNote: false, includeList: false, includeCapture: true) {
        Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.onInk)
          .frame(width: 28, height: 28)
          .background(Theme.primaryFill, in: RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous))
      }
      .buttonStyle(RowButtonStyle(radius: Theme.Radius.control, hoverFill: .clear))
      .help("New task or event")
      .accessibilityLabel("New")
    }
  }

  private var calendarPeriod: Binding<CalendarPeriod> {
    Binding(
      get: { env.period },
      set: { new in
        if env.period == .today { env.selectedDate = AppClock.now }
        env.period = new
      })
  }

  /// Always the one-click, rule-based replan (AI on or off). The coach stays one click away in the top-right.
  @ViewBuilder private func replanButton(_ size: DSButtonSize, iconOnly: Bool = false) -> some View {
    Button("Replan") {
      if env.period == .today { env.selectedDate = AppClock.now }
      env.replan()
    }
    .buttonStyle(.ds(.secondary, size: size))
  }

  private var dayHeaders: some View {
    HStack(spacing: 0) {
      Button { hoursOverride = !fullHours } label: {
        Text("24h").font(.system(size: 12, weight: .semibold))
          .foregroundStyle(fullHours ? Theme.ink : Theme.ink2)
          .controlFace(padding: 7, on: fullHours)
      }
      .buttonStyle(.plain)
      .frame(width: Self.gutter)
      .help(fullHours ? "Show work hours" : "Show all 24 hours")
      .accessibilityLabel("Show all 24 hours")
      .accessibilityAddTraits(fullHours ? .isSelected : [])
      ForEach(days, id: \.self) { date in
        DayHeader(date: date)
          .overlay(alignment: .leading) { Hairline(vertical: true) }
      }
    }
    .frame(height: 58)
    .onScrollWheelHover { e in
      pageSwipe.handle(e) { dir in withAnimation(DS.animation(Theme.Motion.surface)) { env.navigate(dir) } }
    }
  }
}

/// All-day events above the time grid: one compact column of chips per visible day; hidden when there are none.
private struct AllDayStrip: View {
  let days: [Date]
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let perDay = days.map { env.events.allDay(on: $0, calendar: env.calendar) }
    if perDay.contains(where: { !$0.isEmpty }) {
      VStack(spacing: 0) {
        HStack(alignment: .top, spacing: 0) {
          Text("all-day").font(Theme.Font.number(10, .regular)).foregroundStyle(Theme.faint)
            .frame(width: CalendarView.gutter - 8, alignment: .trailing).padding(.trailing, 8).padding(.top, 5)
          ForEach(Array(days.enumerated()), id: \.element) { i, _ in
            VStack(spacing: 2) { ForEach(perDay[i]) { AllDayChip(event: $0) } }
              .padding(.horizontal, 3).padding(.vertical, 3)
              .frame(maxWidth: .infinity, alignment: .top)
              .overlay(alignment: .leading) { Hairline(vertical: true) }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        Hairline()
      }
    }
  }
}

/// One all-day event, styled like a meeting tile. Click: edit when writable, else details.
struct AllDayChip: View {
  let event: ExternalEvent
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  /// An all-day event's calendar colour; neutral when its calendar is private.
  static func color(_ e: ExternalEvent, calendars: [CalendarInfo], privateIds: Set<String>) -> Color {
    if e.isPrivate || privateIds.contains(e.calendarId) { return Theme.muted }
    return NewEventSheet.color(calendars.first { $0.id == e.calendarId })
  }
  @State private var details = false
  @State private var hovering = false
  var body: some View {
    let hidden = event.isPrivate || store.settings.ai.privateCalendarIds.contains(event.calendarId)
    let tint = Self.color(event, calendars: env.calendars, privateIds: store.settings.ai.privateCalendarIds)
    Button {
      if event.isEditable && !hidden { Workspace.shared.newEvent = .edit(event) } else { details = true }
    } label: {
      Text(hidden ? "Busy" : event.title).font(.system(size: 11, weight: .semibold)).lineLimit(1)
        .foregroundStyle(hidden ? Theme.muted : Theme.ink)
        .padding(.leading, 9).padding(.trailing, 4)
        .frame(maxWidth: .infinity, minHeight: 19, alignment: .leading)
        .background { if !hidden { tint.opacity(0.22) } }
        .background(hidden ? Theme.hatchA : Theme.meetingFill)
        .overlay(alignment: .leading) { Rectangle().fill(hidden ? Theme.meetingEdge : tint).frame(width: 4) }
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .brightness(hovering ? 0.03 : 0)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(hidden ? "Busy" : event.title)
    .onRightClick { details = true }
    .popover(isPresented: $details, arrowEdge: .trailing) {
      EventInspector(event: event, hidden: hidden) { details = false }
    }
  }
}

/// A day's date and free time. A click opens that day on its own.
private struct DayHeader: View {
  let date: Date
  @State private var hovering = false
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    let today = env.calendar.isDate(date, inSameDayAs: AppClock.now)
    let load = DayLoad(day: date, env: env)
    let opens = env.period != .day
    Button {
      guard opens else { return }
      env.selectedDate = date
      withAnimation(DS.animation(Theme.Motion.spring)) { env.period = .day }
    } label: {
      VStack(alignment: .leading, spacing: 0) {
        Text(TimeFormat.weekday(date))
          .font(Theme.Font.captionStrong.weight(.medium)).foregroundStyle(today ? Theme.today : Theme.muted)
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(date.formatted(.appDate.day()))
            .font(.system(size: 20, weight: .semibold)).tracking(-0.4).monospacedDigit()
            .foregroundStyle(today ? Theme.today : Theme.ink)
          if env.isRestDay(date) {
            Text("Rest").font(Theme.Font.captionStrong.weight(.medium)).foregroundStyle(Theme.muted)
          }
        }
        // Same figures and colours as the side panel's bar.
        StackedBar(segments: load.segments, height: 3)
          .padding(.top, 5)
          .help(load.isDayOff ? "Day off" : "\(TimeFormat.duration(minutes: load.free)) free of \(TimeFormat.duration(minutes: load.open))")
      }
      .padding(.horizontal, 10).padding(.top, 9)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background { if hovering && opens { Theme.surface2.opacity(0.6) } }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .pointerStyle(opens ? .link : .default)
    .accessibilityHint(opens ? "Opens this day" : "")
    .contextMenu { RestDayMenuItems(day: date) }
  }
}

// MARK: - Time grid

private struct TimeGrid: View {
  let days: [Date]
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  /// While the grid scrolls, implicit animations are suppressed so a store change can't start a spring
  /// re-layout mid-scroll.
  @State private var scrolling = false
  /// Scrolling against the top or bottom offers an arrow to the hours beyond (true: earlier). Only a click shows them.
  @State private var offer: Bool? = CommandLine.arguments.contains("--preview-hours-arrow") ? true : nil
  @Binding var revealed: Bool
  @State private var anchoredExpansion = false
  /// Hour height, scroll offset and pointer (viewport y) when a pinch began.
  @State private var pinchBase: CGFloat?
  @State private var pinchAnchor: (offset: CGFloat, y: CGFloat)?
  /// Work hours (or whole day), grown to every timed event and block in the shown days, so nothing is hidden.
  private var range: CalendarRange {
    if revealed { return .wholeDay }
    let base = work
    guard !base.isWholeDay, let first = days.first, let last = days.last else { return base }
    let cal = env.calendar
    let window = DateInterval(start: cal.date(byAdding: .day, value: -1, to: cal.startOfDay(for: first))!,
                              end: cal.date(byAdding: .day, value: 2, to: cal.startOfDay(for: last))!)
    let items = env.events.filter { !$0.isAllDay && $0.end > window.start && $0.start < window.end }.map { (start: $0.start, end: $0.end) }
      + store.blocks(in: window).map { (start: $0.start, end: $0.end) }
    return base.expanded(toInclude: items, days: days, calendar: cal)
  }
  /// Work hours, for shading the hours the grid shows beyond them.
  private var work: CalendarRange { CalendarRange.visible(work: store.settings.planner.hours, wholeDay: false) }
  var body: some View {
    let range = range
    ScrollViewReader { reader in
      ScrollView(.vertical) {
        VStack(spacing: 0) {
          Color.clear.frame(height: 0).id("top")
          HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
              Color.clear.frame(width: 1, height: CalendarView.edge)
              // Only the visible hours get a label. Hours past midnight (work hours ending e.g. 1 AM) read
              // "12 AM", "1 AM"; the strips above and below leave room for the label that sits above its line.
              ForEach(range.startHour..<(range.startHour + range.hours), id: \.self) { h in
                Text(TimeFormat.hourLabel(h))
                  .font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.faint)
                  .frame(width: CalendarView.gutter - 8, height: env.hourHeight, alignment: .topTrailing)
                  .offset(y: h == range.startHour ? 0 : -7)
                  .id(h)
              }
              Color.clear.frame(width: 1, height: CalendarView.edge)
            }
            .padding(.trailing, 8)
            ForEach(days, id: \.self) { day in
              CalendarDay(date: day, days: days, range: range, work: work, onReveal: { hour in
                anchoredExpansion = !revealed
                revealed = true
                DispatchQueue.main.async { reader.scrollTo(max(0, min(23, hour - 1)), anchor: .top) }
              })
            }
          }
          .transaction { if scrolling { $0.animation = nil } }
          .coordinateSpace(name: CalendarSelection.space)
          .background { GridScrollProbe() }
          .overlay { GroupDragLayer(hourHeight: env.hourHeight, calendar: env.calendar) }
          .overlay { MarqueeLayer() }
          Color.clear.frame(height: 0).id("bottom")
        }
      }
      // `.never`, not `.hidden`: with "show scroll bars: always" (or a mouse attached) `.hidden` still draws a
      // legacy scroller over the right edge of the last column, clipping the check circles there.
      .scrollIndicators(.never)
      // Hour labels sit 7 pt above their line; a top inset keeps the first visible label clear of the day header.
      .contentMargins(.top, 10, for: .scrollContent)
      .modifier(GridScrollControl())
      .onScrollPhaseChange { _, phase in
        if scrolling != phase.isScrolling { scrolling = phase.isScrolling }
      }
      .onAppear {
        scrollToStart(reader)
        GridScroller.shared.atEdge = { top in extendHours(top: top) }
      }
      .onDisappear {
        GridScroller.shared.atEdge = nil
        offer = nil
      }
      // "↑ 2 earlier" / "↓ 1 later" per column, pinned to the viewport edges; under the selection bar.
      .overlay(alignment: .top) { OffscreenIndicators(days: days, edge: .top) }
      .overlay(alignment: .bottom) { OffscreenIndicators(days: days, edge: .bottom) }
      .overlay(alignment: offer == false ? .bottom : .top) {
        if let top = offer, canExtend(range, top: top) {
          HoursArrow(top: top) { extendHours(top: top) }.padding(8).transition(.opacity)
        }
      }
      .overlay(alignment: .bottom) { SelectionBar() }
      .modifier(CalendarSelectionKeys())
      .onChange(of: days) { _, new in
        offer = nil
        CalendarTileRegistry.shared.keep(only: Set(new))
        // What was selected is out of sight now, so Delete must not reach it.
        CalendarSelection.shared.clear()
      }
      // Pinch to zoom the hour height (persisted); ⌘-scroll does the same.
      .simultaneousGesture(
        MagnifyGesture()
          .onChanged { v in
            let base = pinchBase ?? env.hourHeight
            if pinchBase == nil {
              pinchBase = base
              pinchAnchor = (GridScroller.shared.offset, v.startLocation.y)
            }
            let new = AppEnvironment.clampHourHeight(base * v.magnification)
            guard new != env.hourHeight else { return }
            env.hourHeight = new
            // Zoom around the pointer: the time under it stays put.
            if let a = pinchAnchor, let top = CalendarTileRegistry.shared.gridTop {
              GridScroller.shared.scroll(
                to: CGFloat(
                  CalendarSelectionMath.zoomedOffset(
                    offset: Double(a.offset), pointerY: Double(a.y), gridTop: Double(top), oldHeight: Double(base),
                    newHeight: Double(new))))
            }
          }
          .onEnded { _ in
            pinchBase = nil
            pinchAnchor = nil
          })
      .onScrollWheelHover { e in
        guard e.modifierFlags.contains(.command) else {
          let grid = GridScroller.shared
          if abs(e.scrollingDeltaY) > abs(e.scrollingDeltaX) {
            let top = CalendarRange.pulledEdge(delta: Double(e.scrollingDeltaY), offset: Double(grid.offset),
                                                lower: Double(grid.minOffset), upper: Double(grid.maxOffset))
            if offer != top { withAnimation(DS.animation(Theme.Motion.hover)) { offer = top } }
          }
          return false
        }
        let dy = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY : e.scrollingDeltaY * 8
        if dy != 0 { env.hourHeight = AppEnvironment.clampHourHeight(env.hourHeight + dy * 0.5) }
        return true
      }
      .onChange(of: revealed) { _, expanded in
        offer = nil
        if !expanded || !anchoredExpansion { DispatchQueue.main.async { scrollToStart(reader) } }
        anchoredExpansion = false
      }
    }
  }
  /// Whether the day has hours beyond the ones shown.
  private func canExtend(_ range: CalendarRange, top: Bool) -> Bool {
    !revealed && !range.isWholeDay && (top ? range.startMinute > 0 : range.endMinute < 1440)
  }

  private func extendHours(top: Bool) {
    let old = range
    guard canExtend(old, top: top) else { return }
    let grid = GridScroller.shared
    // Account for the hours inserted above the viewport, then expose one more hour.
    let offset = (top ? grid.minOffset : grid.maxOffset) + CGFloat(old.startHour) * env.hourHeight
    let target = offset + (top ? -env.hourHeight : env.hourHeight)
    anchoredExpansion = true
    revealed = true
    DispatchQueue.main.async { if revealed { grid.scroll(to: target) } }
  }

  /// Work-hours view starts at the top strip; the whole day opens an hour before the work start.
  private func scrollToStart(_ reader: ScrollViewProxy) {
    if revealed {
      let first = max(0, store.settings.planner.hours.startMinute / 60 - 1)
      reader.scrollTo(first, anchor: .top)
      DispatchQueue.main.async { reader.scrollTo(first, anchor: .top) }
    } else {
      reader.scrollTo("top", anchor: .top)
    }
  }
  static func label(_ h: Int) -> String { TimeFormat.hourLabel(h) }
}

/// "↑ Earlier hours" / "↓ Later hours": shows the hours outside the work day.
private struct HoursArrow: View {
  let top: Bool
  let action: () -> Void
  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Image(systemName: top ? "arrow.up" : "arrow.down").font(.system(size: 10, weight: .bold))
        Text(top ? "Earlier hours" : "Later hours").font(.system(size: 12, weight: .semibold))
      }
      .foregroundStyle(Theme.ink)
      .controlFace(padding: 12)
      .shadow(color: .black.opacity(0.14), radius: 5, y: 2)
    }
    .buttonStyle(.plain)
  }
}

/// One rendered item in a day column.
struct CalendarItem: Identifiable {
  enum Kind: Equatable { case task, meeting, busy, proposed, removed, protectedWindow }
  let id: String
  var title: String
  var start: Date
  var end: Date
  var kind: Kind
  var goalIndex = 7
  var done = false
  var detail: String?
  var coach = true
  var operationColor: Color?
  var block: Block?
  var event: ExternalEvent?
  /// Where a moved block was.
  var from: Date?
}

private struct CalendarDay: View {
  let date: Date
  /// Every column on screen, to slide a moved block over from its old day.
  var days: [Date] = []
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var selected: Block?
  /// The tile the details popover points at (its layout key).
  @State private var selectedTile: String?
  /// Drop-hover point. A reference held in @State but *not* observed here: only `DropHoverLayer`
  /// observes it, so a drag over the column moves the ghost without re-laying out the day.
  @State var hover = DropHover()
  /// Drag-to-create selection; observed only by `GridSelectionLayer`, never by the day itself.
  @State private var create = GridSelection()
  /// What the current drag on empty space does (decided at its start: ⌥ creates, otherwise marquee).
  @State private var dragMode = GridDragMode()
  static let gridSpace = "calendar-day-grid"
  let range: CalendarRange
  /// Work hours: the rest of the visible range is shaded.
  var work: CalendarRange? = nil
  let onReveal: (Int) -> Void
  var gridHours: Int { range.hours }
  /// The column's span: its visible hours. Columns never overlap, so an item shows in exactly one.
  var interval: DateInterval { range.interval(on: date, calendar: env.calendar) }
  func offset(_ time: Date) -> CGFloat {
    max(0, min(Double(gridHours), CalendarRange.gridMinutes(from: interval.start, to: time, calendar: env.calendar) / 60)) * env.hourHeight
  }

  private func gridDate(_ minutes: Int) -> Date {
    CalendarRange.gridDate(minutes, from: interval.start, calendar: env.calendar)
  }

  /// Items homed in this column that sit outside its visible hours.
  struct Hidden {
    var earlier = 0
    var later = 0
    var firstEarlier: Date?
    var lastLater: Date?
  }

  func gather() -> (items: [CalendarItem], hidden: Hidden) {
    let cal = env.calendar
    var hidden = Hidden()
    /// True when the item renders in this column; otherwise counts it as earlier or later.
    func shown(_ start: Date, _ end: Date) -> Bool {
      switch range.placement(start: start, end: end, on: date, calendar: cal) {
      case .visible: return true
      case .elsewhere: return false
      case .earlier:
        hidden.earlier += 1
        hidden.firstEarlier = min(hidden.firstEarlier ?? start, start)
      case .later:
        hidden.later += 1
        hidden.lastLater = max(hidden.lastLater ?? start, start)
      }
      return false
    }
    let pending = store.pendingChangeSet
    // A proposed new task with a time shows like any other proposed block.
    let ops = (pending?.ops ?? []) + (pending?.edits ?? []).compactMap { e in
      e.block.map { ChangeOp(id: e.id, kind: .add, before: nil, after: $0, reason: e.reason) }
    }
    let coach = pending?.source == .ai
    var out: [CalendarItem] = []
    for event in env.events where !event.isAllDay && shown(event.start, event.end) {
      let isHidden = event.isPrivate || store.settings.ai.privateCalendarIds.contains(event.calendarId)
      out.append(
        CalendarItem(
          id: "e" + event.id, title: isHidden ? "Busy" : event.title, start: event.start, end: event.end,
          kind: isHidden ? .busy : .meeting, event: event))
    }
    for block in store.blocks(in: range.homeInterval(on: date, calendar: cal)) where shown(block.start, block.end) {
      let goal = store.goal(block.goalId)?.colorIndex ?? 7
      if block.kind == .protected && ops.first(where: { $0.before?.id == block.id }) == nil {
        // A protected window is a container drawn behind the blocks placed in it.
        let scoped = block.isScopedProtection ? store.goal(block.goalId)?.colorIndex : nil
        out.append(
          CalendarItem(
            id: "w" + block.id.uuidString,
            title: ProtectedWindows.label(block, goals: store.goals, milestones: store.milestones, tasks: store.tasks),
            start: block.start, end: block.end, kind: .protectedWindow, goalIndex: scoped ?? -1, block: block))
        continue
      }
      if let op = ops.first(where: { $0.before?.id == block.id }) {
        let moved = op.after.map { "→ " + Self.short($0.start) }
        out.append(
          CalendarItem(
            id: "r" + block.id.uuidString, title: block.title, start: block.start, end: block.end, kind: .removed,
            goalIndex: goal, detail: moved ?? "Removed", coach: coach, operationColor: moved == nil ? Theme.muted : Theme.warn, block: block))
      } else {
        let optionalHabit = env.isRestDay(block.start) && store.task(block.taskId)?.habitId != nil && block.completedAt == nil
        out.append(
          CalendarItem(
            id: "b" + block.id.uuidString, title: optionalHabit ? block.title + " · Optional" : block.title,
            start: block.start, end: block.end, kind: .task,
            goalIndex: goal, done: block.completedAt != nil, block: block))
      }
    }
    for op in ops {
      guard let b = op.after, shown(b.start, b.end) else { continue }
      out.append(
        CalendarItem(
          id: "p" + op.id.uuidString, title: b.title, start: b.start, end: b.end, kind: .proposed,
          goalIndex: store.goal(b.goalId)?.colorIndex ?? 7,
          detail: Self.range(b.start, b.end) + (op.kind == .move ? " · moved" : " · proposed"), coach: coach,
          operationColor: op.kind == .move ? Theme.warn : Theme.ok,
          from: op.kind == .move ? op.before?.start : nil))
    }
    return (out, hidden)
  }

  static func short(_ d: Date) -> String {
    TimeFormat.weekday(d) + " " + time(d)
  }
  static func time(_ d: Date) -> String { TimeFormat.time(d) }
  static func range(_ s: Date, _ e: Date) -> String { TimeFormat.range(s, e) }

  static let minColumn: CGFloat = 46

  /// Column-packed frames; items past the columns that fit go into "+N" overflow groups.
  struct Layout {
    var frames: [String: CGRect] = [:]
    var overflow: [(id: String, y: CGFloat, items: [CalendarItem])] = []
  }
  func layout(_ all: [CalendarItem], width: CGFloat) -> Layout {
    let usable = width - 6
    let slots = DayLayout.pack(all.filter { $0.kind != .protectedWindow }.map { .init(id: $0.id, start: $0.start, end: $0.end) })
    var out = Layout()
    var hidden: [CalendarItem] = []
    for item in all {
      if item.kind == .protectedWindow {
        // Full-width background band; the blocks inside lay over it.
        out.frames[item.id] = CGRect(
          x: 1, y: offset(item.start), width: width - 2, height: max(12, offset(item.end) - offset(item.start)))
        continue
      }
      let slot = slots[item.id] ?? .init(column: 0, columns: 1)
      let visible = DayLayout.visibleColumns(
        total: slot.columns, width: Double(usable), minWidth: Double(Self.minColumn))
      guard slot.column < visible else {
        hidden.append(item)
        continue
      }
      // Reserve a slim lane for the "+N" chip when the cluster overflows.
      let lanes = CGFloat(visible) + (visible < slot.columns ? 0.45 : 0)
      let colW = usable / lanes
      let y = offset(item.start) + 1
      out.frames[item.id] = CGRect(
        x: 3 + CGFloat(slot.column) * colW, y: y, width: colW - (slot.columns > 1 ? 2 : 0),
        height: max(12, offset(item.end) - offset(item.start) - 2))
    }
    for item in hidden.sorted(by: { $0.start < $1.start }) {
      if let last = out.overflow.indices.last, out.overflow[last].items.contains(where: { $0.end > item.start }) {
        out.overflow[last].items.append(item)
      } else {
        out.overflow.append((id: item.id, y: offset(item.start) + 1, items: [item]))
      }
    }
    return out
  }

  /// After Replan a moved block slides over from its old place; everything else fades in.
  private func arrival(_ item: CalendarItem, column: CGFloat) -> AnyTransition {
    let fade = AnyTransition.scale(scale: 0.92, anchor: .top).combined(with: .opacity)
    guard ReplanBear.shared.shoving, let from = item.from, let here = days.firstIndex(of: date) else { return fade }
    // Off the left edge when the old day isn't shown.
    let there = days.firstIndex { env.calendar.isDate($0, inSameDayAs: from) } ?? -1
    func clock(_ d: Date) -> CGFloat { CGFloat(env.calendar.component(.hour, from: d) * 60 + env.calendar.component(.minute, from: d)) / 60 }
    let away = CGSize(width: CGFloat(there - here) * column, height: (clock(from) - clock(item.start)) * env.hourHeight)
    return .asymmetric(insertion: .offset(away), removal: fade)
  }

  /// Cheap animation key: changes exactly when the rendered items can change.
  private var animationKey: CalendarAnimationKey {
    CalendarAnimationKey(revision: store.revision, pending: store.pendingChangeSet?.id, events: env.events.count)
  }

  var body: some View {
    let gathered = Perf.measure("CalendarDay.items") { gather() }
    let all = gathered.items
    VStack(spacing: 0) {
      topStrip(gathered.hidden)
      grid(all)
      bottomStrip(gathered.hidden)
    }
    .overlay(alignment: .leading) { Hairline(vertical: true) }
  }

  private func chip(_ text: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(text)
        .font(Theme.Font.number(10.5, .semibold)).foregroundStyle(Theme.ink2)
        .padding(.horizontal, 8).frame(height: 16)
        .background(Theme.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.line2, lineWidth: 0.5) }
        // The whole width of the day takes the click, not just the small label.
        .frame(maxWidth: .infinity).contentShape(Rectangle())
    }
    .buttonStyle(.plain).pointerStyle(.link)
  }

  @ViewBuilder private func topStrip(_ h: Hidden) -> some View {
    ZStack {
      if h.earlier > 0, let first = h.firstEarlier {
        chip("\(h.earlier) earlier") { onReveal(env.calendar.component(.hour, from: first)) }
          .accessibilityLabel("\(h.earlier) earlier, show all hours")

      }
    }
    .frame(height: CalendarView.edge)
  }

  @ViewBuilder private func bottomStrip(_ h: Hidden) -> some View {
    ZStack {
      if h.later > 0, let last = h.lastLater {
        chip("\(h.later) later") { onReveal(env.calendar.component(.hour, from: last)) }
          .accessibilityLabel("\(h.later) later, show all hours")
      }
    }
    .frame(height: CalendarView.edge)
  }

  private func grid(_ all: [CalendarItem]) -> some View {
    GeometryReader { geo in
      let layout = Perf.measure("CalendarDay.layout") { layout(all, width: geo.size.width) }
      let _ = register(all, layout)
      ZStack(alignment: .topLeading) {
        // Empty grid space: drag draws a selection marquee (⌥-drag selects a range to create in); double-click
        // creates; click clears the selection. Tiles and bands sit above, so their own drag, resize and click keep
        // working; scrolling is a scroll-wheel event, not a drag.
        Color.clear.contentShape(Rectangle())
          .gesture(gridGesture)
          .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { createDefault(at: $0.location.y) })
          .simultaneousGesture(TapGesture().onEnded { CalendarSelection.shared.clear() })
        ForEach(all.filter { $0.kind == .protectedWindow }) { item in
          if let frame = layout.frames[item.id], item.block == nil {
            Text(item.title)
              .font(Theme.Font.captionStrong).foregroundStyle(Theme.muted)
              .padding(.horizontal, 8)
              .frame(width: frame.width, height: frame.height, alignment: .leading)
              .background(Theme.surface3.opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
              .offset(x: frame.minX, y: frame.minY)
          } else if let frame = layout.frames[item.id], let block = item.block {
            ProtectedBand(block: block, title: item.title, colorIndex: item.goalIndex >= 0 ? item.goalIndex : nil, height: frame.height)
              .frame(width: frame.width)
              .modifier(DragSourceHidden(id: item.id))
              .overlay { SelectionRing(id: item.id, radius: 7) }
              .gesture(gridGesture)
              .simultaneousGesture(SpatialTapGesture(count: 2).onEnded { createDefault(at: frame.minY + $0.location.y) })
              .simultaneousGesture(
                TapGesture().modifiers(.command).onEnded { CalendarSelection.shared.toggle(item.id) })
              .offset(x: frame.minX, y: frame.minY)
          }
        }
        // Under the tiles, so a selection across a block never covers its title.
        GridSelectionLayer(selection: create,
                           geometry: GridSelectionGeometry(dayStart: interval.start, hourHeight: env.hourHeight, totalMinutes: gridHours * 60))
        { action, interval in GridCreate.open(action, interval) }
        ForEach(all.filter { $0.kind != .protectedWindow }) { item in
          if let frame = layout.frames[item.id] {
            CalendarTile(
              item: item, height: frame.height, width: frame.width, hourHeight: env.hourHeight,
              onSelect: { selectedTile = item.id; selected = $0 },
              onResize: { block, delta in resize(block, by: delta) },
              onResizeEvent: { event, delta in
                let end = CalendarSnap.resizedEnd(start: event.start, end: event.end, delta: delta, hourHeight: env.hourHeight)
                env.retimeEvent(event, start: event.start, end: end)
              },
              onToggle: { block in Actions.setDone(block.completedAt == nil, block: block, env: env) }
            )
            .frame(width: frame.width)
            .offset(x: frame.minX, y: frame.minY)
            .transition(arrival(item, column: geo.size.width))
          }
        }
        ForEach(layout.overflow, id: \.id) { group in
          OverflowChip(items: group.items)
            .offset(x: geo.size.width - 3 - OverflowChip.width, y: group.y)
        }
        if GridSelection.inlineMenu {
          GridSelectionLayer(selection: create, pick: { _, _ in }, menuOnly: true).allowsHitTesting(false)
        }
        DropHoverLayer(hover: hover) { y in dropGhost(y: y, width: geo.size.width - 6) }.allowsHitTesting(false)
        if interval.includes(AppClock.now) {
          TimelineView(.periodic(from: .now, by: 60)) { _ in
            NowLine().offset(y: offset(AppClock.now) - 3.5)
          }
          .allowsHitTesting(false)
        }
      }
      // Anchored to the clicked tile, not the column: the column's anchor put the arrow halfway down the visible day.
      .popover(
        item: $selected,
        attachmentAnchor: .rect(.rect(selectedTile.flatMap { layout.frames[$0] } ?? .zero)),
        arrowEdge: .trailing
      ) { BlockInspector(block: $0) { selected = nil } }
    }
    .coordinateSpace(name: Self.gridSpace)
    .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(CalendarSelection.space)).origin } action: {
      CalendarTileRegistry.shared.setOrigin(date, $0)
    }
    .onDisappear { CalendarTileRegistry.shared.remove(date) }
    .frame(maxWidth: .infinity)
    .frame(height: CGFloat(gridHours) * env.hourHeight)
    .onAppear {
      if let p = GridSelection.preset, interval.includes(p.start) {
        create.open(.init(y0: offset(p.start), y1: offset(p.end), start: p.start, end: p.end))
      }
    }
    .background {
      Canvas { ctx, size in
        if let work, !work.isWholeDay {
          let hh = env.hourHeight
          let top = CGFloat(max(0, work.startMinute - range.startMinute)) / 60 * hh
          let bottom = CGFloat(max(0, min(range.endMinute, work.endMinute) - range.startMinute)) / 60 * hh
          if top > 0 { ctx.fill(Path(CGRect(x: 0, y: 0, width: size.width, height: top)), with: .color(Theme.surface2.opacity(0.6))) }
          if bottom < size.height {
            ctx.fill(Path(CGRect(x: 0, y: bottom, width: size.width, height: size.height - bottom)), with: .color(Theme.surface2.opacity(0.6)))
          }
        }
        for h in 1..<gridHours {
          let y = CGFloat(h) * env.hourHeight - 0.5
          ctx.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Theme.line))
        }
      }
    }
    .background { DropHoverBackground(hover: hover) }
    .animation(DS.animation(Theme.Motion.spring.delay(ReplanBear.shared.shoving ? ReplanScene.shove : 0)), value: animationKey)
    .onDrop(of: [.utf8PlainText, .plainText, .text], delegate: DayDropDelegate(day: self))
  }

  /// Drag on empty space. Plain: a free-form marquee across columns that selects every tile it touches (⌘ or ⇧
  /// held at the start adds to the selection). ⌥: the snapped create range (5 min under an hour, else 15; ⌘ free),
  /// with the "create here" menu on release.
  private var gridGesture: some Gesture {
    DragGesture(minimumDistance: 4, coordinateSpace: .named(CalendarSelection.space))
      .onChanged { v in
        if dragMode.mode == nil {
          let flags = NSEvent.modifierFlags
          dragMode.mode = flags.contains(.option) ? .create : .marquee
          if dragMode.mode == .marquee {
            let marquee = MarqueeState.shared
            marquee.base = flags.contains(.command) || flags.contains(.shift) ? CalendarSelection.shared.ids : []
          }
        }
        switch dragMode.mode {
        case .create?:
          // Column-local y: grid coordinates minus this column's origin.
          let top = CalendarTileRegistry.shared.origin(date)?.y ?? 0
          let total = gridHours * 60
          let r = GridSelectionSnap.range(
            fromY: Double(v.startLocation.y - top), toY: Double(v.location.y - top), hourHeight: Double(env.hourHeight),
            totalMinutes: total, free: CalendarSnap.freeHeld)
          let start = gridDate(r.start)
          let end = gridDate(r.end)
          guard end > start else { return }
          create.update(.init(y0: offset(start), y1: offset(end), start: start, end: end))
        case .marquee?:
          let anchor = v.startLocation
          MarqueeState.shared.update(from: anchor, to: v.location)
          // Near the top or bottom edge the grid scrolls; the rect grows in content coordinates as it does.
          GridScroller.shared.track(v.location) { p in MarqueeState.shared.update(from: anchor, to: p) }
        case nil: break
        }
      }
      .onEnded { _ in
        GridScroller.shared.endDrag()
        if dragMode.mode == .create { create.commit() }
        MarqueeState.shared.rect = nil
        dragMode.mode = nil
      }
  }

  /// Double-click on empty space: the "create here" menu for 30 minutes from the clicked quarter hour.
  private func createDefault(at y: CGFloat) {
    let total = gridHours * 60
    let minute = max(0, min(total - 15, Int(y / env.hourHeight * 60) / 15 * 15))
    let start = gridDate(minute)
    let end = min(interval.end, start.addingTimeInterval(1800))
    guard end > start else { return }
    CalendarSelection.shared.clear()
    create.open(.init(y0: offset(start), y1: offset(end), start: start, end: end))
  }

  /// Hands this column's selectable tile frames to the marquee / ⌘A registry (plain storage, no publish).
  private func register(_ all: [CalendarItem], _ layout: Layout) {
    var frames: [String: CGRect] = [:]
    var windows = Set<String>()
    for item in all {
      guard CalendarSelection.id(for: item) != nil, let f = layout.frames[item.id] else { continue }
      frames[item.id] = f
      if item.kind == .protectedWindow { windows.insert(item.id) }
    }
    CalendarTileRegistry.shared.setFrames(date, frames: frames, windows: windows)
    CalendarTileRegistry.shared.setInterval(date, interval)
  }

  /// Snapped start for a drop at `y`, clamped to the day. Short blocks snap to 5 minutes, longer ones to
  /// 15; holding ⌘ places freely (to the minute). Applied on drop only; the ghost itself follows the pointer.
  func snappedStart(_ y: CGFloat, minutes length: Int? = nil) -> Date {
    let length = length ?? CalendarDrag.shared.minutes
    let event = CalendarDrag.shared.payload?.hasPrefix("event:") == true
    let step = event ? (CalendarSnap.freeHeld ? 1 : 5) : CalendarSnap.step(minutes: length, free: CalendarSnap.freeHeld)
    let minutes = DayLayout.snap(minutes: Double(y / env.hourHeight * 60), step: step)
    return gridDate(min(gridHours * 60 - min(length, 15), max(0, minutes)))
  }

  @ViewBuilder private func dropGhost(y: CGFloat, width: CGFloat) -> some View {
    if let item = CalendarDrag.shared.item { movingTile(item, y: y, width: width) } else { newBlockGhost(y: y) }
  }

  /// The dragged tile itself, solid and lifted, with the times it would land on.
  private func movingTile(_ item: CalendarItem, y: CGFloat, width: CGFloat) -> some View {
    var moved = item
    moved.start = snappedStart(y)
    moved.end = moved.start.addingTimeInterval(item.end.timeIntervalSince(item.start))
    moved.done = false
    let height = max(16, CGFloat(item.end.timeIntervalSince(item.start) / 3600) * env.hourHeight - 2)
    return CalendarTile(item: moved, height: height, width: width, hourHeight: env.hourHeight, lifted: true)
      .frame(width: width)
      .shadow(color: .black.opacity(0.22), radius: 10, y: 5)
      .offset(x: 3, y: max(0, min(CGFloat(gridHours) * env.hourHeight - 16, y)) + 1)
      .transaction { $0.animation = nil }
  }

  /// Something new dragged onto the grid, such as a task from Up Next.
  private func newBlockGhost(y: CGFloat) -> some View {
    let drag = CalendarDrag.shared
    let start = snappedStart(y)
    let end = start.addingTimeInterval(Double(drag.minutes) * 60)
    let g = Theme.goal(drag.goalIndex)
    // The ghost tracks the pointer continuously (no snapping, no implicit animation); a thin mark shows
    // where the block will land, and the label shows the snapped times.
    let rawY = max(0, min(CGFloat(gridHours) * env.hourHeight - 16, y))
    return ZStack(alignment: .topLeading) {
      Rectangle().fill(g.solid.opacity(0.7)).frame(height: 1.5)
        .padding(.horizontal, 3)
        .offset(y: offset(start))
      ghostBody(drag: drag, start: start, end: end, g: g)
        .offset(y: rawY + 1)
    }
  }

  private func ghostBody(drag: CalendarDrag, start: Date, end: Date, g: (solid: Color, surface: Color, text: Color)) -> some View {
    HStack(alignment: .center, spacing: 6) {
      Text(drag.title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
      Spacer(minLength: 0)
      Text(CalendarTileTime.range(start, end)).font(Theme.Font.number(11, .medium)).fixedSize()
    }
    .foregroundStyle(g.text)
    .padding(.horizontal, 8)
    .frame(height: max(16, CGFloat(drag.minutes) / 60 * env.hourHeight - 2))
    .frame(maxWidth: .infinity)
    .background(g.surface.opacity(0.85), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .strokeBorder(g.solid, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
    }
    .padding(.horizontal, 3)
  }

  func resize(_ block: Block, by delta: CGFloat) {
    var b = block
    let end = CalendarSnap.resizedEnd(start: block.start, end: block.end, delta: delta, hourHeight: env.hourHeight)
    b.end = end
    guard b.end != block.end else { return }
    env.apply(.edit, before: block, after: b, reason: "Resize block")
  }

  /// The group-move delta for a selected tile `payload` hovering or dropped at `y` (5-minute snap, ⌘ free), or nil
  /// when the payload isn't part of a multi-selection.
  func groupDelta(_ payload: String, at y: CGFloat) -> GroupDrag.Delta? {
    let ids = groupIds(payload)
    guard ids.count > 1 else { return nil }
    let from: Date
    if payload.hasPrefix("event:") {
      let id = String(payload.dropFirst(6))
      guard ids.contains("e" + id), let e = env.events.first(where: { $0.id == id }) else { return nil }
      from = e.start
    } else if payload.hasPrefix("block:"), let id = UUID(uuidString: String(payload.dropFirst(6))),
      ids.contains("b" + id.uuidString), let b = store.block(id)
    {
      from = b.start
    } else {
      return nil
    }
    let to = CalendarSelectionMath.groupDropStart(
      y: Double(y), hourHeight: Double(env.hourHeight), intervalStart: interval.start, gridMinutes: gridHours * 60,
      free: CalendarSnap.freeHeld)
    let d = CalendarSelectionMath.delta(from: from, to: to, calendar: env.calendar)
    return .init(days: d.days, minutes: d.minutes)
  }

  /// The ids a drag of `payload` carries: the snapshot taken when the group drag began (immune to the selection
  /// changing mid-drag), else the live selection (e.g. a drag that began off the main thread).
  private func groupIds(_ payload: String) -> Set<String> {
    let group = GroupDrag.shared
    return group.isActive ? group.ids : CalendarSelection.shared.ids
  }

  /// Sets the live group-drag preview for a hover at `y` (no-op outside a group drag).
  func previewGroup(at y: CGFloat) {
    let group = GroupDrag.shared
    guard group.isActive, let payload = CalendarDrag.shared.payload else { return }
    group.setDelta(groupDelta(payload, at: y))
  }

  /// A drop of one selected tile moves the whole selection by the same delta (⌥ duplicates the selected blocks).
  /// Uses the delta the ghosts show, so the drop lands exactly on the preview. Nil when not a multi-selection.
  private func groupDrop(_ payload: String, at y: CGFloat) -> Bool? {
    let preview = GroupDrag.shared.isActive ? GroupDrag.shared.delta : nil
    guard let delta = preview ?? groupDelta(payload, at: y) else { return nil }
    let ids = groupIds(payload)
    let duplicate = NSEvent.modifierFlags.contains(.option)
    CalendarSelectionActions.move(days: delta.days, minutes: delta.minutes, env: env, ids: ids, duplicate: duplicate)
    // Keep the moved group selected (a duplicate selects its copies itself).
    if !duplicate { CalendarSelection.shared.set(ids) }
    return true
  }

  func drop(_ payload: String, at y: CGFloat) -> Bool {
    if let handled = groupDrop(payload, at: y) { return handled }
    // An editable calendar event: move it (5-minute snap, ⌘ free), keeping its length.
    if payload.hasPrefix("event:") {
      let id = String(payload.dropFirst(6))
      guard let e = env.events.first(where: { $0.id == id }), e.isEditable, !e.isAllDay else { return false }
      let length = Int(e.end.timeIntervalSince(e.start) / 60)
      let minutes = DayLayout.snap(minutes: Double(y / env.hourHeight * 60), step: CalendarSnap.freeHeld ? 1 : 5)
      let start = gridDate(min(gridHours * 60 - min(length, 15), max(0, minutes)))
      return env.retimeEvent(e, start: start, end: start.addingTimeInterval(e.end.timeIntervalSince(e.start))) || start == e.start
    }
    let parts = payload.split(separator: ":")
    guard parts.count >= 2, let id = UUID(uuidString: String(parts[1])) else { return false }
    let start = snappedStart(y)
    if let drag = TaskDragPayload.parse(payload), let partId = drag.partId {
      guard let task = store.task(drag.taskId) else { return false }
      return PartDropFlow.schedule(task: task, partId: partId, start: start, env: env)
    } else if parts[0] == "task", parts.count == 2, let task = store.task(id) {
      let part = TaskParts.remaining(task)
      let minutes = part?.estimateMinutes ?? max(5, min(240, TaskRules.remainingMinutes(task)))
      var block = Block(title: task.title, taskId: id, goalId: task.goalId, start: start,
                        end: start.addingTimeInterval(Double(minutes) * 60))
      if let part { TaskParts.link(&block, to: part, of: task) }
      env.apply(.add, before: nil, after: block, reason: "Schedule task")
    } else if parts[0] == "block", parts.count == 2, let old = store.block(id) {
      var b = old
      let duplicate = NSEvent.modifierFlags.contains(.option)
      if duplicate {
        b.id = UUID()
        b.calendarEventId = nil
        b.completedAt = nil
        b.seriesId = nil
        b.seriesDay = nil
      }
      guard duplicate || start != old.start else { return true }
      b.start = start
      b.end = start.addingTimeInterval(old.duration)
      env.apply(
        duplicate ? .add : .move, before: duplicate ? nil : old, after: b,
        reason: duplicate ? "Duplicate block" : "Move block")
    } else {
      return false
    }
    return true
  }
}

/// Tracks the hover point for the live drop ghost and performs the drop with 15-minute snapping.
private struct DayDropDelegate: DropDelegate {
  let day: CalendarDay
  func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.utf8PlainText, .plainText, .text]) }
  func dropEntered(info: DropInfo) { hover(info.location) }
  func dropUpdated(info: DropInfo) -> DropProposal? {
    hover(info.location)
    return DropProposal(operation: .move)
  }
  func dropExited(info: DropInfo) {
    day.hover.set(nil)
    DragSource.shared.over(false)
    GroupDrag.shared.setDelta(nil)
    GridScroller.shared.stop()
  }
  /// Moves the ghost(s) and, near the grid's top or bottom edge, auto-scrolls; each scroll step re-aims them at
  /// the time now under the still pointer.
  private func hover(_ p: CGPoint) {
    let grab = CalendarDrag.shared.grab
    DragSource.shared.over(true)
    day.hover.set(p.y - grab)
    day.previewGroup(at: p.y - grab)
    guard let origin = CalendarTileRegistry.shared.origin(day.date) else { return }
    let day = day
    GridScroller.shared.track(CGPoint(x: p.x + origin.x, y: p.y + origin.y)) { c in
      let y = c.y - origin.y - grab
      day.hover.set(y)
      day.previewGroup(at: y)
    }
  }
  func performDrop(info: DropInfo) -> Bool {
    let y = info.location.y - CalendarDrag.shared.grab
    GridScroller.shared.stop()
    day.hover.set(nil)
    // In-app drags carry their payload in `CalendarDrag`: apply it synchronously, inside the drop
    // transaction. The old path always went through `NSItemProvider.loadObject`, whose callback hops to
    // main *after* `performDrop` returns, while AppKit is still concluding the drag session over this
    // column, so the store changed (Up Next redrew) but the grid's update was not flushed until the next
    // event, e.g. the next drag. External drags (another app) still load asynchronously.
    if let payload = CalendarDrag.shared.payload {
      let moved = withAnimation(DS.animation(Theme.Motion.spring)) { day.drop(payload, at: y) }
      CalendarDrag.shared.end()
      return moved
    }
    return CalendarDrag.load(info) { payload in
      withAnimation(DS.animation(Theme.Motion.spring)) { _ = day.drop(payload, at: y) }
      CalendarDrag.shared.end()
    }
  }
}

/// Hashable stand-in for the old `all.map { "\(id)\(start)…" }` animation value: O(1) to build and diff.
/// Snapping rules for calendar moves. Short blocks (under an hour) use 5-minute steps so a 5-minute
/// task stays 5 minutes; longer blocks use 15. Holding ⌘ places freely, to the minute (⌥ already means
/// duplicate on drop). Snapping happens on drop / release only.
enum CalendarSnap {
  static func step(minutes: Int, free: Bool) -> Double { free ? 1 : minutes < 60 ? 5 : 15 }
  static var freeHeld: Bool {
    let f = NSEvent.modifierFlags
    return f.contains(.command)
  }
  /// The snapped end for a resize of `delta` points; never shorter than 5 minutes (or the original, if shorter).
  static func resizedEnd(start: Date, end: Date, delta: CGFloat, hourHeight: CGFloat, free: Bool = freeHeld) -> Date {
    DayLayout.resizedEnd(start: start, end: end, deltaMinutes: Double(delta / hourHeight * 60),
                         precise: free || NSEvent.modifierFlags.contains(.option))
  }
}

struct CalendarAnimationKey: Hashable {
  let revision: Int
  let pending: UUID?
  let events: Int
}

/// Drop-hover state for one day column, observed only by the ghost and the tinted background.
final class DropHover: ObservableObject {
  @Published private(set) var y: CGFloat?
  /// Publishes on whole-point moves so the ghost follows the pointer smoothly. Only the ghost layer and the
  /// tinted background observe this, so the day column itself never re-lays out during a drag.
  func set(_ value: CGFloat?) {
    guard value.map({ $0.rounded() }) != y.map({ $0.rounded() }) else { return }
    y = value
  }
}

private struct DropHoverLayer<Ghost: View>: View {
  @ObservedObject var hover: DropHover
  @ObservedObject var drag = CalendarDrag.shared
  @ViewBuilder var ghost: (CGFloat) -> Ghost
  var body: some View {
    if let y = hover.y, drag.payload != nil, !GroupDrag.shared.isActive { ghost(y) }
  }
}

private struct DropHoverBackground: View {
  @ObservedObject var hover: DropHover
  var body: some View { hover.y != nil ? Theme.surface2.opacity(0.5) : Theme.surface }
}

/// "+N" for blocks that don't fit beside their neighbours; expands to the full list.
private struct OverflowChip: View {
  static let width: CGFloat = 26
  let items: [CalendarItem]
  @State private var open = false
  @State private var hovering = false
  @State private var inspected: CalendarItem.ID?
  @EnvironmentObject var store: DataStore
  var body: some View {
    Button { open.toggle() } label: {
      Text("+\(items.count)")
        .font(Theme.Font.number(10.5, .semibold)).foregroundStyle(Theme.ink2)
        .frame(width: Self.width, height: 18)
        .background(hovering ? Theme.surface3 : Theme.surface2, in: Capsule())
        .overlay { Capsule().strokeBorder(Theme.line2, lineWidth: 0.5) }
        .scaleEffect(hovering ? 1.06 : 1)
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .animation(DS.animation(Theme.Motion.hover), value: hovering)
    .accessibilityLabel("\(items.count) more")
    .popover(isPresented: $open, arrowEdge: .trailing) {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(items) { item in
          let color =
            item.kind == .task ? Theme.goal(item.goalIndex).solid : Theme.meetingEdge
          HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(color).frame(width: 3, height: 26)
            VStack(alignment: .leading, spacing: 1) {
              Text(item.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).strikethrough(item.done)
              Text(CalendarTileTime.range(item.start, item.end))
                .font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
          }
          .padding(.horizontal, 6).padding(.vertical, 4)
          .contentShape(Rectangle())
          // A proposed booking is answered in Review; there is nothing to open yet.
          .onTapGesture { if item.block != nil || item.event != nil { inspected = item.id } }
          .popover(
            isPresented: Binding(get: { inspected == item.id }, set: { if !$0 { inspected = nil } }),
            arrowEdge: .trailing
          ) {
            if let b = item.block, b.kind == .hold {
              HoldInspector(blockId: b.id) { inspected = nil }
            } else if let b = item.block {
              BlockInspector(block: b) { inspected = nil }
            } else if let e = item.event {
              EventInspector(event: e, hidden: item.kind == .busy) { inspected = nil }
            }
          }
          .modifier(OverflowDrag(item: item))
        }
      }
      .padding(8).frame(width: 240).doBearAppearance()
    }
  }
  private struct OverflowDrag: ViewModifier {
    let item: CalendarItem
    func body(content: Content) -> some View {
      if let b = item.block, item.kind == .task {
        content.onDrag {
          CalendarDrag.shared.begin(
            "block:" + b.id.uuidString, title: b.title, minutes: b.minutes, goalIndex: item.goalIndex)
        }
      } else {
        content
      }
    }
  }
}

private struct NowLine: View {
  var body: some View {
    ZStack(alignment: .leading) {
      Rectangle().fill(Theme.today).frame(height: 1)
      Circle().fill(Theme.today).frame(width: 7, height: 7).offset(x: -3.5)
    }
    .frame(height: 7)
  }
}

/// A calendar block (`.ev`).
struct CalendarTile: View {
  let item: CalendarItem
  let height: CGFloat
  var width: CGFloat = 200
  var hourHeight: CGFloat = 64
  var onSelect: (Block) -> Void = { _ in }
  var onResize: (Block, CGFloat) -> Void = { _, _ in }
  var onResizeEvent: (ExternalEvent, CGFloat) -> Void = { _, _ in }
  var onToggle: (Block) -> Void = { _ in }
  /// Snapshot harness only: render in the hovered state.
  var previewHover = false
  /// The copy that follows the pointer during a drag.
  var lifted = false
  @State private var hovering = false
  @State private var stretch: CGFloat = 0
  @State private var resizing = false
  @State private var details = false
  /// Narrow columns show a colour bar and a clipped short title instead of an ellipsis.
  private var compact: Bool { width < 72 }
  /// Live resize: the tile follows the pointer exactly (clamped to the 5-minute minimum height); snapping
  /// applies on release only, and `liveEnd` (the label) shows the snapped end time meanwhile.
  private var liveStretch: CGFloat { max(stretch, min(0, -(height + 2) + hourHeight / 12)) }
  private var liveEnd: Date {
    CalendarSnap.resizedEnd(start: item.start, end: item.end, delta: stretch, hourHeight: hourHeight)
  }

  /// A tentative hold: dashed outline, neutral fill, no check (see HoldInspector).
  private var isHold: Bool { item.block?.kind == .hold }

  private var palette: (fill: Color, text: Color, edge: Color?) {
    if isHold { return (Theme.surface2.opacity(0.7), Theme.ink2, nil) }
    switch item.kind {
    case .task:
      let g = Theme.goal(item.goalIndex)
      return (g.surface, g.text, nil)
    case .meeting: return (Theme.surface, Theme.meetingText, nil)
    case .busy: return (Theme.hatchA, Theme.muted, Theme.meetingEdge)
    case .proposed:
      return (Theme.proposedWash(item.goalIndex), Theme.goal(item.goalIndex).text, nil)
    case .removed: return (Theme.proposedWash(item.goalIndex), Theme.muted, nil)
    case .protectedWindow: return (.clear, Theme.muted, nil)
    }
  }

  var body: some View {
    let p = palette
    let h = max(12, height + liveStretch)
    let shape = RoundedRectangle(cornerRadius: h < 34 ? 5 : 9, style: .continuous)
    let showTime = h >= 40 && !compact
    content(p, showTime: showTime, h: h)
      .frame(maxWidth: .infinity, alignment: h < 34 ? .leading : .topLeading)
      .frame(height: h, alignment: h < 34 ? .leading : .topLeading)
      .background {
        // Opaque canvas under the tint: same look, but grid lines don't show through the tile.
        ZStack {
          Theme.surface
          if item.kind == .busy { Hatch() } else { p.fill }
          if item.kind == .removed { Hatch().opacity(0.35) }
        }
      }
      .overlay(alignment: .leading) {
        if let edge = p.edge { Rectangle().fill(edge).frame(width: 3) }
      }
      .clipShape(shape)
      .overlay { SelectionRing(id: CalendarSelection.id(for: item)) }
      .overlay {
        if isHold {
          shape.strokeBorder(Theme.ink2.opacity(0.55), style: StrokeStyle(lineWidth: 1.25, dash: [4, 3]))
        } else if item.kind == .meeting {
          shape.strokeBorder(Theme.meetingEdge, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
        } else if item.kind == .proposed || item.kind == .removed {
          shape.strokeBorder(
            item.kind == .removed ? Theme.line2 : Theme.goal(item.goalIndex).solid,
            style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }
      }
      .opacity(lifted ? 1 : item.done ? 0.55 : item.end < AppClock.now && (item.kind == .task || item.kind == .meeting) ? 0.78 : 1)
      .overlay(alignment: .bottomTrailing) {
        if let color = item.operationColor, h >= 34, width >= 64 {
          Circle().fill(color).overlay(Circle().strokeBorder(Theme.surface, lineWidth: 1))
            .frame(width: 8, height: 8).padding(4).allowsHitTesting(false)
        }
      }
      .overlay(alignment: .trailing) { checkbox(p, h: h) }
      .overlay(alignment: .topTrailing) {
        if let b = item.block, item.kind == .task, h >= 34, width >= 90 {
          NoteBadge(itemRef: .block(b.id)).padding(.trailing, showsCheck ? checkSize(h) + 8 : 2).padding(.top, 2)
        }
      }
      .brightness(hovering && item.kind == .task ? 0.03 : 0)
      .zIndex(resizing || hovering ? 1 : 0)
      .animation(resizing ? nil : DS.animation(Theme.Motion.hover), value: hovering)
      .overlay(alignment: .bottomTrailing) {
        if resizing {
          Text(CalendarTileTime.range(item.start, liveEnd) + " · " + TimeFormat.duration(minutes: Int(liveEnd.timeIntervalSince(item.start) / 60)))
            .font(Theme.Font.number(10.5, .semibold)).foregroundStyle(Theme.onInk)
            .padding(.horizontal, 6).frame(height: 18)
            .background(Theme.ink, in: Capsule())
            .fixedSize()
            .offset(y: 22)
            .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
      }
      .overlay(alignment: .bottom) { resizeHandle }
      // Hover actions never sit on the check: the feedback icon keeps clear of the check column.
      .overlay(alignment: .bottomTrailing) {
        DoneTileFeedback(item: item, hovering: hovering, height: h).padding(.trailing, checkReserve(h))
      }
      // The whole tile is the grab area: the drag source sits directly on the full content shape, and the
      // click-to-open is a simultaneous tap so it no longer holds the mouse-down (an exclusive tap made AppKit
      // wait for the tap to fail before starting the drag, so quick grabs were lost).
      .contentShape(shape)
      .modifier(Draggable(item: item))
      .onHover { hovering = $0 }
      .onContinuousHover { if case .active(let point) = $0 { CalendarDrag.shared.pointerY = point.y } }
      .focusOrigin(lifted ? nil : item.block.map { FocusOriginKey.calendar($0.id) })
      .onAppear { if previewHover { hovering = true } }
      .modifier(DragSourceHidden(id: lifted ? nil : CalendarSelection.id(for: item)))
      .simultaneousGesture(SpatialTapGesture().onEnded { tap in select(at: tap.location, h: h) })
      .onRightClick {
        let selection = CalendarSelection.shared
        if selection.ids.count > 1, let id = CalendarSelection.id(for: item), selection.contains(id) {
          CalendarSelectionActions.showMenu(env: AppEnvironment.shared)
        } else if item.block != nil && item.kind == .task || item.event != nil {
          // Right-click opens the details straight away (no one-item menu).
          details = true
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: .openHold)) { note in
        if let id = note.object as? UUID, id == item.block?.id { details = true }
      }
      .popover(isPresented: $details, arrowEdge: .trailing) {
        if let b = item.block, b.kind == .hold {
          HoldInspector(blockId: b.id) { details = false }
        } else if let b = item.block {
          BlockInspector(block: b) { details = false }
        } else if let e = item.event {
          EventInspector(event: e, hidden: item.kind == .busy) { details = false }
        }
      }
      .pointerStyle(item.kind == .task ? .grabIdle : .default)
      .accessibilityElement(children: .contain)
      .accessibilityLabel(item.title)
      .accessibilityAddTraits(item.kind == .task ? .isButton : [])
      .modifier(JustAppliedGlow(blockID: item.kind == .task ? item.block?.id : nil,
                                color: Theme.goal(item.goalIndex).solid, radius: h < 34 ? 5 : 9))
  }

  private func checkSize(_ h: CGFloat) -> CGFloat { min(14, max(8, h - 8)) }
  /// Width of the trailing check column that nothing else may cover.
  private func checkReserve(_ h: CGFloat) -> CGFloat { showsCheck ? checkSize(h) + 8 : 0 }

  /// A click opens the details; the mouse-up that ends a drag, or a click on the check column, never does.
  private func select(at point: CGPoint, h: CGFloat) {
    // ⌘-click toggles the tile in the selection, ⇧-click adds it; a plain click clears the selection.
    // The tap that rides along a tile drag (it ends right after the drag begins, or on its mouse-up) is not a
    // click: it must not clear the selection, or a group drag collapses to the grabbed tile.
    let flags = NSEvent.modifierFlags
    let id = CalendarSelection.id(for: item)
    switch CalendarSelectionMath.tileClick(
      command: flags.contains(.command), shift: flags.contains(.shift), selectable: id != nil,
      dragging: !CalendarDrag.shared.clickAllowed)
    {
    case .ignore: return
    case .toggle, .add:
      guard let id else { return }
      if showsCheck && point.x >= width - checkReserve(h) - 2 { return }
      if flags.contains(.command) { CalendarSelection.shared.toggle(id) } else { CalendarSelection.shared.add(id) }
      return
    case .clearAndOpen: break
    }
    CalendarSelection.shared.clear()
    // An event: editable ones open the editor, read-only ones the details (with the read-only hint).
    if let e = item.event, item.block == nil {
      if e.isEditable && item.kind != .busy { Workspace.shared.newEvent = .edit(e) } else { details = true }
      return
    }
    guard let b = item.block, item.kind == .task else { return }
    if isHold { details = true; return }   // a hold opens its own panel; it never starts focus
    if showsCheck && point.x >= width - checkReserve(h) - 2 { return }
    // Remember where the tile is on screen, so a focus session started from it can grow out of it.
    let mouse = NSEvent.mouseLocation
    FocusLaunchSource.record(
      FocusLaunchGeometry.tileRect(mouse: mouse, local: point, size: CGSize(width: width, height: h)),
      key: FocusOriginKey.calendar(b.id), blockId: b.id, taskId: b.taskId)
    onSelect(b)
  }
  private var showsCheck: Bool { item.kind == .task && item.block != nil && !isHold && width >= 40 }

  @ViewBuilder private func checkbox(_ p: (fill: Color, text: Color, edge: Color?), h: CGFloat) -> some View {
    if showsCheck, let b = item.block {
      BlockCheck(done: item.done, color: p.text, size: checkSize(h)) { onToggle(b) }
        .padding(.trailing, compact ? 0 : 2)
    }
  }

  @ViewBuilder private func content(_ p: (fill: Color, text: Color, edge: Color?), showTime: Bool, h: CGFloat) -> some View {
    let short = h < 34
    let fontSize: CGFloat = h < 18 ? 10.5 : compact ? 11 : 12
    let reserve = showsCheck ? checkSize(h) + 8 : 0
    if compact {
      // Clip, never ellipsis: a narrow tile shows as much of the title as fits.
      // The fixed-size title sits in an overlay, so its width never widens the tile.
      Color.clear.frame(maxWidth: .infinity).frame(height: 16)
        .overlay(alignment: .leading) {
          Text(item.title)
            .font(.system(size: fontSize, weight: .semibold))
            .strikethrough(item.done || item.kind == .removed)
            .lineLimit(1).fixedSize()
        }
        .clipped()
        .foregroundStyle(p.text)
        .padding(.leading, p.edge == nil ? 5 : 6).padding(.trailing, reserve)
        .padding(.top, short ? 0 : 4)
    } else {
      VStack(alignment: .leading, spacing: 1) {
        HStack(spacing: 5) {
          Text(item.title)
            .font(.system(size: fontSize, weight: .semibold))
            .strikethrough(item.done || item.kind == .removed)
            .lineLimit(showTime ? 2 : 1)
          if short && !showTime && width > 150 && h >= 16 {
            CalendarTileTime.Fitting(start: item.start, end: item.end)
              .font(Theme.Font.number(10.5, .regular)).opacity(0.75).layoutPriority(-1)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if showTime {
          Group {
            if let detail = item.detail, item.kind == .proposed {
              // "9:00 – 11:00 · proposed": the time must stay whole; the suffix goes only if it fits.
              ViewThatFits(in: .horizontal) {
                Text(detail).fixedSize()
                CalendarTileTime.Fitting(start: item.start, end: item.end)
              }
            } else if let detail = item.detail {
              Text(detail).lineLimit(1)
            } else {
              // Never a cut-off time: full range, then compact ("9–10:30"), then the start alone.
              CalendarTileTime.Fitting(start: item.start, end: resizing ? liveEnd : item.end)
            }
          }
          .font(Theme.Font.number(11, .regular)).opacity(0.8)
        }
      }
      .foregroundStyle(p.text)
      .padding(.leading, p.edge == nil ? 8 : 10).padding(.trailing, 4 + reserve)
      .padding(.top, short ? 0 : 6)
    }
  }

  /// A calendar event DoBear may move or resize (writable, timed, not a block).
  private var movableEvent: ExternalEvent? {
    guard item.block == nil, item.kind != .busy, let e = item.event, e.isEditable, !e.isAllDay else { return nil }
    return e
  }

  @ViewBuilder private var resizeHandle: some View {
    if item.block != nil && item.kind == .task || movableEvent != nil {
      Capsule().fill(Theme.ink.opacity(hovering || resizing ? 0.25 : 0)).frame(width: 18, height: 3)
        .frame(maxWidth: .infinity).frame(height: height >= 24 ? 7 : 5)
        // Stop short of the check column so the handle never covers the check on short tiles.
        .padding(.trailing, checkReserve(max(12, height)))
        .contentShape(Rectangle())
        .pointerStyle(.frameResize(position: .bottom))
        .highPriorityGesture(
          // The handle moves with the tile. Measure in a stationary coordinate space.
          DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { value in
              resizing = true
              stretch = value.translation.height
            }
            .onEnded { value in
              let delta = value.translation.height
              // Keep the grid's revision spring from replaying the resize on release.
              var transaction = Transaction(animation: nil)
              transaction.disablesAnimations = true
              withTransaction(transaction) {
                resizing = false
                stretch = 0
                if let block = item.block { onResize(block, delta) } else if let e = movableEvent { onResizeEvent(e, delta) }
              }
            })
    }
  }

  /// The grid draws the moving tile itself (`dropGhost`), so the system's floating copy stays empty: one tile, not two.
  private struct Draggable: ViewModifier {
    let item: CalendarItem
    private var movable: Bool {
      if item.block != nil { return item.kind == .task }
      return item.kind != .busy && item.event.map { $0.isEditable && !$0.isAllDay } ?? false
    }
    func body(content: Content) -> some View {
      if movable {
        content.onDrag {
          CalendarDrag.shared.beginTile(item) ?? NSItemProvider()
        } preview: {
          Color.clear.frame(width: 1, height: 1)
        }
      } else {
        content
      }
    }
  }
}

enum CalendarTileTime {
  /// "2:30–3:00 PM" or "14:30–15:00" (Settings › General › Time format).
  static func range(_ s: Date, _ e: Date) -> String { TimeFormat.range(s, e) }
  /// "9–10:30", "9:15–9:45": whole hours drop ":00" and the dash loses its spaces.
  static func compact(_ s: Date, _ e: Date) -> String { TimeFormat.compact(s, e) }
  static func start(_ s: Date) -> String { String(TimeFormat.compact(s, s).split(separator: "–").first ?? "") }

  /// The longest time label that fits unclipped; none at all if even the start time doesn't fit.
  struct Fitting: View {
    @EnvironmentObject var store: DataStore
    let start: Date
    let end: Date
    var body: some View {
      ViewThatFits(in: .horizontal) {
        let cal = AppCalendar.current
        let p = store.settings.planner
        let yesterday = cal.date(byAdding: .day, value: -1, to: start)!
        let spill = p.hours(on: yesterday, calendar: cal).window(on: yesterday, calendar: cal).end
        let day = start < spill ? TimeFormat.weekday(start) + " " : ""
        Text(day + CalendarTileTime.range(start, end)).fixedSize()
        Text(day + CalendarTileTime.compact(start, end)).fixedSize()
        Text(day + CalendarTileTime.start(start)).fixedSize()
        Color.clear.frame(width: 0, height: 0)
      }
    }
  }
}

/// Diagonal stripes for private time (`.ev.priv`).
struct Hatch: View {
  var body: some View {
    Canvas { ctx, size in
      ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.hatchA))
      var x: CGFloat = -size.height
      while x < size.width {
        var p = Path()
        p.move(to: CGPoint(x: x, y: size.height))
        p.addLine(to: CGPoint(x: x + size.height, y: 0))
        ctx.stroke(p, with: .color(Theme.hatchB), lineWidth: 5)
        x += 14
      }
    }
  }
}

// MARK: - Month

private struct MonthGrid: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    let cal = env.calendar
    let month = cal.dateInterval(of: .month, for: env.selectedDate)!
    let start = cal.dateInterval(of: .weekOfYear, for: month.start)!.start
    let weeks = Int(ceil(Double(cal.dateComponents([.day], from: start, to: month.end).day ?? 35) / 7))
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        ForEach(0..<7, id: \.self) { i in
          Text(TimeFormat.weekday(cal.date(byAdding: .day, value: i, to: start)!))
            .font(Theme.Font.captionStrong.weight(.medium)).foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10)
        }
      }
      .frame(height: 30)
      Hairline()
      GeometryReader { geo in
        VStack(spacing: 0) {
          ForEach(0..<weeks, id: \.self) { w in
            HStack(spacing: 0) {
              ForEach(0..<7, id: \.self) { d in
                let date = cal.date(byAdding: .day, value: w * 7 + d, to: start)!
                MonthCell(date: date, inMonth: month.includes(date))
                  .overlay(alignment: .leading) { if d > 0 { Hairline(vertical: true) } }
              }
            }
            .frame(height: geo.size.height / CGFloat(weeks))
            .overlay(alignment: .bottom) { if w < weeks - 1 { Hairline() } }
          }
        }
      }
    }
  }
}

private struct MonthCell: View {
  let date: Date
  let inMonth: Bool
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    let cal = env.calendar
    let today = cal.isDate(date, inSameDayAs: AppClock.now)
    let day = cal.dateInterval(of: .day, for: date)!
    let blocks = store.blocks(in: day)
    // Month cells show everything on the day: all-day events, timed events and blocks (by start time).
    let allDay = env.events.allDay(on: date, calendar: cal)
    let timed = env.events.filter { !$0.isAllDay && $0.start < day.end && $0.end > day.start }
    let privateIds = store.settings.ai.privateCalendarIds
    let items: [MonthItem] =
      allDay.map { MonthItem(event: $0, privateIds: privateIds) }
      + (timed.map { MonthItem(event: $0, privateIds: privateIds) }
        + blocks.map { MonthItem(block: $0, store: store) }).sorted { ($0.start, $0.id) < ($1.start, $1.id) }
    Button {
      env.selectedDate = date
      withAnimation(DS.animation(Theme.Motion.spring)) { env.period = .day }
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(date.formatted(.appDate.day()))
          .font(Theme.Font.number(12, today ? .bold : .medium))
          .foregroundStyle(today ? Theme.onToday : (inMonth ? Theme.ink : Theme.faint))
          .frame(width: 22, height: 22)
          .background(today ? Theme.today : .clear, in: Circle())
          .padding(.bottom, 2)
        ForEach(items.prefix(3)) { item in
          HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 1).fill(item.edge).frame(width: 2.5, height: 11)
            Text(item.title).font(.system(size: 11, weight: .medium)).foregroundStyle(item.text).lineLimit(1)
          }
          .padding(.horizontal, 4).padding(.vertical, 1.5)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(item.fill, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
          .opacity(item.dimmed ? 0.55 : 1)
        }
        if items.count > 3 {
          Text("\(items.count - 3) more").font(Theme.Font.caption).foregroundStyle(Theme.muted).padding(.leading, 4)
        }
        Spacer(minLength: 0)
      }
      .padding(6)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .opacity(inMonth ? 1 : 0.55)
    }
    .buttonStyle(RowButtonStyle(radius: 0, pressScale: 1))
  }
}

/// One row in a month cell: an event (all-day or timed) or a block.
private struct MonthItem: Identifiable {
  let id: String, title: String, start: Date
  let edge: Color, text: Color, fill: Color, dimmed: Bool
  init(event e: ExternalEvent, privateIds: Set<String>) {
    let hidden = e.isPrivate || privateIds.contains(e.calendarId)
    id = "e" + e.id; title = hidden ? "Busy" : e.title; start = e.isAllDay ? .distantPast : e.start
    edge = Theme.meetingEdge; text = hidden ? Theme.muted : Theme.meetingText
    fill = hidden ? Theme.hatchA : Theme.meetingFill; dimmed = false
  }
  @MainActor init(block b: Block, store: DataStore) {
    let g = Theme.goal(store.goal(b.goalId)?.colorIndex ?? 7)
    id = "b" + b.id.uuidString; title = b.title; start = b.start
    edge = g.solid; text = g.text; fill = g.surface; dimmed = b.completedAt != nil
  }
}

// MARK: - Block details popover


struct AllDayQuestion: View {
  let event: ExternalEvent
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    PromptCard(title: "All-day event") {
      Text("Keep \(TimeFormat.weekday(event.start, wide: true)) free for “\(event.isPrivate ? "Busy" : event.title)”?")
        .fixedSize(horizontal: false, vertical: true)
    } footer: {
      Button("No") { answer(false) }.buttonStyle(.ds(.secondary, size: .small))
      Button("Yes") { answer(true) }.buttonStyle(.ds(.primary, size: .small))
    }
  }
  private func answer(_ yes: Bool) {
    store.updateSettings { s in
      var answers = s.planner.workFreeOccurrences ?? [:]
      answers[event.id] = yes
      s.planner.workFreeOccurrences = answers
    }
    env.allDayQuestion = nil
  }
}
