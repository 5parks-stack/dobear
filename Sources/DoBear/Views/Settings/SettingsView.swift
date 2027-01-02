import DoBearAI
import DoBearCore
import DoBearPlanner
import ServiceManagement
import SwiftUI

/// Lets other screens open Settings on a given pane (the window itself is opened by a SettingsLink).
@MainActor enum SettingsRouter {
  static let notification = Notification.Name("DoBear.selectSettingsPane")
  static var pending: String?
  /// A setting on that pane to scroll to and mark.
  static var pendingSetting: String?
  static func open(_ pane: String, setting: String? = nil) {
    pending = pane
    pendingSetting = setting
    NotificationCenter.default.post(name: notification, object: pane)
  }
}

/// Settings window (03-ai-privacy): a vibrant pane list with coloured icon squares, a canvas pane.
struct SettingsView: View {
  let panes = ["General", "Calendars", "Reminders", "Focus & blocking", "Coach", "Sync", "Data", "Help & support"]
  @State var pane = "General"
  @EnvironmentObject var env: AppEnvironment
  @Namespace private var selection
  @State private var search: String
  /// The setting picked in search: its pane scrolls to it and marks it for a moment.
  @State private var target: String?
  @FocusState private var searching: Bool

  init(pane: String = "General", search: String = "", target: String? = nil) {
    _pane = State(initialValue: pane)
    _search = State(initialValue: search)
    _target = State(initialValue: target)
  }

  static func icon(_ pane: String) -> (symbol: String, color: Color) {
    switch pane {
    case "General": ("gearshape.fill", Color(hex: 0x8E8E93))
    case "Calendars": ("calendar", Color(hex: 0xE5453A))
    case "Reminders": ("checkmark", Color(hex: 0xFF9500))
    case "Focus & blocking": ("timer", Color(hex: 0x34A46B))
    case "Coach": ("", Theme.accent)
    case "Sync": ("arrow.left.arrow.right", Color(hex: 0x007AFF))
    case "Help & support": ("questionmark", Color(hex: 0x5856D6))
    default: ("externaldrive.fill", Color(hex: 0x636366))
    }
  }

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 1) {
        SearchField(text: $search, prompt: "Search settings", width: nil)
          .focused($searching)
          .onSubmit { if let first = SettingsSearch.matches(search).first { open(first) } }
          .onExitCommand { search = ""; searching = false }
          .padding(.bottom, 10)
        if !search.trimmingCharacters(in: .whitespaces).isEmpty {
          results
        } else {
        ForEach(panes, id: \.self) { name in
          let icon = Self.icon(name)
          let selected = name == pane
          Button {
            withAnimation(DS.animation(Theme.Motion.spring)) { pane = name }
          } label: {
            HStack(spacing: 9) {
              Group {
                if name == "Coach" {
                  // The coloured bear on its navy tile (no white-on-indigo bear in the main UI).
              CoachMark(size: 20, mood: .for(context: .coachButton))
                } else {
                  ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).fill(icon.color)
                    Image(systemName: icon.symbol).font(.system(size: 10.5, weight: .bold)).foregroundStyle(.white)
                  }
                }
              }
              .frame(width: 20, height: 20)
              Text(name).font(Theme.Font.uiMedium).foregroundStyle(selected ? Theme.ink : Theme.ink2)
              Spacer()
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background {
              if selected {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.selection)
                  .matchedGeometryEffect(id: "pane", in: selection)
              }
            }
          }
          .buttonStyle(RowButtonStyle(hoverFill: selected ? .clear : Theme.hover))
        }
        }
        Spacer(minLength: 8)
        Text(ReleaseVersion.label).font(Theme.Font.caption).foregroundStyle(Theme.muted).padding(.leading, 10)
      }
      .padding(.horizontal, 10).padding(.top, 44).padding(.bottom, 12)
      .frame(width: 200)
      .frame(maxHeight: .infinity)
      .background(Theme.sidebar)
      .background(VisualEffect())
      Hairline(vertical: true)
      ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          switch pane {
          case "General": GeneralSettings()
          case "Calendars": CalendarSettings()
          case "Reminders": ReminderSettings()
          case "Focus & blocking": FocusSettings()
          case "Coach": AISettingsPane()
          case "Sync": SyncSettings()
          case "Help & support": HelpSettings()
          default: DataSettings()
          }
        }
        .environment(\.settingTarget, target)
        .id(pane)
        .transition(.opacity.combined(with: .offset(y: 4)))
        // The pane runs under the window's title bar (ignoresSafeArea), so the title clears it like the pane list does.
        .padding(.horizontal, 28).padding(.top, 44).padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .background(Theme.canvas)
      .task(id: target) {
        guard let target else { return }
        // The pane has to be on screen before it can scroll to one of its rows.
        try? await Task.sleep(for: .milliseconds(60))
        withAnimation(DS.animation(Theme.Motion.surface)) { proxy.scrollTo(SettingAnchor.id(target), anchor: .center) }
        try? await Task.sleep(for: .seconds(2))
        if !Task.isCancelled { withAnimation(DS.animation(Theme.Motion.surface)) { self.target = nil } }
      }
      }
    }
    .background { Button("") { searching = true }.keyboardShortcut("f", modifiers: .command).opacity(0).accessibilityHidden(true) }
    // Smaller than any rendered size, so the view never overflows its window and gets centred (which clipped the
    // pane list's left edge and the title in the 860×640 shell snapshots).
    .frame(minWidth: 760, minHeight: 560)
    .ignoresSafeArea()
    .overlay(alignment: .bottom) {
      if let notice = env.notice {
        Toast(text: notice, symbol: "exclamationmark.circle") { Button("Dismiss") { env.notice = nil } }
          .padding(18)
      }
    }
    .animation(DS.animation(Theme.Motion.surface), value: env.notice)
    .background(CentredWindow())
    .doBearAppearance()
    .onAppear { takePending() }
    .onReceive(NotificationCenter.default.publisher(for: SettingsRouter.notification)) { _ in takePending() }
  }

  // MARK: Search

  private var results: some View {
    let found = SettingsSearch.matches(search)
    return ScrollView {
      VStack(alignment: .leading, spacing: 1) {
        if found.isEmpty {
          Text("No matching settings").font(Theme.Font.ui).foregroundStyle(Theme.muted).padding(.horizontal, 10).padding(.top, 6)
        }
        ForEach(found) { entry in
          Button { open(entry) } label: {
            VStack(alignment: .leading, spacing: 1) {
              Text(entry.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(2).multilineTextAlignment(.leading)
              if entry.title != entry.pane { Text(entry.pane).font(Theme.Font.caption).foregroundStyle(Theme.muted) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .buttonStyle(RowButtonStyle(hoverFill: Theme.hover))
        }
      }
      .overlayScroller()
    }
    .scrollBounceBehavior(.basedOnSize)
  }

  private func open(_ entry: SettingsEntry) {
    pane = entry.pane
    target = nil
    // A second visit to the same setting marks it again.
    DispatchQueue.main.async { target = entry.title }
  }

  private func takePending() {
    guard let p = SettingsRouter.pending, panes.contains(p) else { return }
    SettingsRouter.pending = nil
    pane = p
    search = ""
    target = SettingsRouter.pendingSetting
    SettingsRouter.pendingSetting = nil
  }
}

private struct SettingTargetKey: EnvironmentKey { static let defaultValue: String? = nil }

extension EnvironmentValues {
  /// The setting that Settings search just opened; nil everywhere else.
  var settingTarget: String? {
    get { self[SettingTargetKey.self] }
    set { self[SettingTargetKey.self] = newValue }
  }
}

/// Marks a setting so search can scroll to it. Draws nothing until it is the target.
struct SettingAnchor: ViewModifier {
  let title: String
  @Environment(\.settingTarget) private var target
  static func id(_ title: String) -> String { "setting:" + title }
  func body(content: Content) -> some View {
    content.background {
      if target == title {
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.selection)
          .padding(.horizontal, -8).id(Self.id(title)).transition(.opacity)
      }
    }
  }
}

extension View {
  func settingAnchor(_ title: String) -> some View { modifier(SettingAnchor(title: title)) }
}

/// Pane title row.
struct PaneTitle<Trailing: View>: View {
  let title: String
  @ViewBuilder var trailing: () -> Trailing
  var body: some View {
    HStack {
      Text(title).font(Theme.Font.page).tracking(-0.4).settingAnchor(title)
      Spacer()
      trailing().environment(\.rowTitle, title)
    }
    .frame(minHeight: 30)
  }
}

extension PaneTitle where Trailing == EmptyView {
  init(_ title: String) { self.init(title: title) { EmptyView() } }
}

/// A white settings group with hairline rows.
struct SettingsGroup<Content: View>: View {
  var title: String?
  @ViewBuilder var content: () -> Content
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let title { SectionHeader(title: title).padding(.leading, 4) }
      VStack(spacing: 0) { content() }
        .padding(.horizontal, 16)
        .surface(radius: Theme.Radius.xl)
    }
  }
}

struct GeneralSettings: View {
  @Environment(\.openWindow) private var openWindow

  private func runSetup(_ mode: SetupMode) {
    let settings = NSApp.keyWindow?.sheetParent ?? NSApp.keyWindow
    env.pendingSetupMode = mode
    env.showOnboarding = true
    settings?.performClose(nil)
    openWindow(id: "main")
  }

  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var confirmFresh = false
  @State private var freshError: String?
  @AppStorage(AppCalendar.weekStartKey) var sundayStart = 0
  @AppStorage("workDaysOnly") var workDaysOnly = Defaults.hideWeekends
  @AppStorage(TimeFormat.key) var timeFormat = 0
  @AppStorage(AppAppearance.key) var appearance = 0
  @AppStorage(LaunchRevealPolicy.enabledKey) var launchReveal = true
  var body: some View {
    PaneTitle("General")
    ProfileHeader()
    SettingsGroup {
      PresenceSettings()
      FormRow("Week starts on") {
        SegmentedPills(values: [0, 1], selection: $sundayStart) { $0 == 0 ? "Monday" : "Sunday" }
      }
      .onChange(of: sundayStart) { _, _ in env.objectWillChange.send(); env.refreshEvents() }
      FormRow("Time format") {
        SegmentedPills(values: TimeFormat.Style.allCases.map { $0.rawValue }, selection: $timeFormat) {
          TimeFormat.Style(rawValue: $0)?.label ?? ""
        }
      }
      .onChange(of: timeFormat) { _, _ in TimeFormat.apply(); env.objectWillChange.send() }
      FormRow("Appearance") {
        SegmentedPills(values: AppAppearance.Mode.allCases.map { $0.rawValue }, selection: $appearance) {
          AppAppearance.Mode(rawValue: $0)?.label ?? ""
        }
      }
      .onChange(of: appearance) { _, _ in AppAppearance.apply() }
      ColourSettings()
      FormRow("Hide weekends in Week") { DSSwitch(isOn: $workDaysOnly) }
      FormRow("Launch animation") { DSSwitch(isOn: $launchReveal) }
      MilestoneAutoCompleteToggle()
      ShowAllFieldsRow()
      FeedbackSettingsRows()
      FormRow("Feedback card") {
        SegmentedPills(
          values: FeedbackCardMode.allCases,
          selection: Binding(get: { store.settings.feedbackMode }, set: { v in store.updateSettings { $0.feedbackCard = v } })
        ) { $0 == .always ? "Always" : $0 == .focusOnly ? "Focus only" : "Never" }
      }
      JournalTemplateSettings()
    }
    WorkSettings()
    NudgeSettingsGroup()
    HStack {
      Button(env.setupWaiting ? "Continue setup" : "Run setup") { runSetup(.newSeason) }
        .help(env.setupWaiting ? "Pick up where you left off." : "Start a new season. Your data stays.")
      .buttonStyle(.ds(.secondary))
      .settingAnchor("Run setup")
      Button("Start fresh…") { confirmFresh = true }
        .buttonStyle(.ds(.secondary))
        .settingAnchor("Start fresh…")
        .confirmationDialog("Erase everything and start again?", isPresented: $confirmFresh) {
          Button("Back up and start fresh", role: .destructive) {
            do {
              try SetupReset.backUp(store)
              env.engine.endBecauseWorkDone()   // a running focus belongs to the old data, locked or not
              SetupReset.erase(env, removeEvents: true)
              runSetup(.firstTime)
            } catch {
              freshError = "Couldn’t back up your data, so nothing was changed. " + error.localizedDescription
            }
          }
        } message: {
          Text("A backup is saved first.")
        }
    }
    if let freshError { Text(freshError).font(Theme.Font.caption).foregroundStyle(Theme.bad) }
  }
}

struct PresenceSettings: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    FormRow("Show in menu bar") { DSSwitch(isOn: store.binding(\.showInMenuBar)) }
    FormRow("Open at login") {
      DSSwitch(
        isOn: Binding(get: { env.opensAtLogin }, set: { env.setLogin($0) }))
    }
  }
}

struct WorkSettings: View {
  var planningOnly = false
  @EnvironmentObject var store: DataStore
  var body: some View {
    if !planningOnly { workingHours }
    planning
    if !planningOnly { SavedRules() }
  }

  private var workingHours: some View {
    SettingsGroup(title: "Working hours") {
      FormRow("Days") {
        HStack(spacing: 4) {
          ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { d in
            let on = store.settings.planner.workDays.contains(d)
            Button {
              store.updateSettings {
                if on { $0.planner.workDays.remove(d) } else { $0.planner.workDays.insert(d) }
              }
            } label: {
              Text(AppCalendar.current.veryShortWeekdaySymbols[d - 1])
                .font(Theme.Font.bodyMedium)
                .foregroundStyle(on ? Theme.onInk : Theme.ink2)
                .frame(width: 26, height: 26)
                .background(on ? Theme.ink : Theme.surface2, in: Circle())
            }
            .buttonStyle(RowButtonStyle(radius: 13, hoverFill: .clear, pressScale: 0.94))
            .accessibilityLabel(AppCalendar.current.weekdaySymbols[d - 1])
            .accessibilityAddTraits(on ? .isSelected : [])
          }
        }
      }
      time("Work", \.planner.hours.startMinute, \.planner.hours.endMinute)
      FormRow("Show whole day") {
        DSSwitch(
          isOn: Binding(
            get: { store.settings.planner.showWholeDay == true },
            set: { on in store.updateSettings { $0.planner.showWholeDay = on } }))
      }
      FormRow("After midnight", divider: false) {
        Toggle(
          "Count after-midnight hours as part of the previous day",
          isOn: Binding(
            get: { store.settings.planner.lateHoursCountForPreviousDay ?? Defaults.lateHoursCountForPreviousDay },
            set: { on in store.updateSettings { $0.planner.lateHoursCountForPreviousDay = on } })
        )
        .toggleStyle(.switch).controlSize(.small).fixedSize()
        .help("Work after midnight counts as the day before.")
      }
    }
  }

  private var planning: some View {
    SettingsGroup(title: "Planning") {
      time("Focus hours", \.planner.deepWorkStartMinute, \.planner.deepWorkEndMinute)
      FormRow("Keep the next 30 minutes free") {
        DSSwitch(isOn: Binding(get: { store.settings.planner.freezeHorizonMinutes > 0 },
          set: { on in store.updateSettings { $0.planner.freezeHorizonMinutes = on ? 30 : 0 } }))
      }
      WeekdayEditor().settingAnchor("Different hours on some days?")
      MealEditor().settingAnchor("Avoid mealtimes")
      FormRow("Appointment padding") {
        Stepper("\(store.settings.planner.bufferMinutes) min", value: store.binding(\.planner.bufferMinutes), in: 0...60, step: 5)
      }
      FormRow("Work style") { StylePicker(style: store.binding(\.planner.workStyle)) }
      FormRow("Plan around your energy") {
        DSSwitch(isOn: store.binding(\.planner.energyAware))
      }
      FormRow("Split long tasks automatically") {
        DSSwitch(isOn: store.binding(\.planner.splitLongTasksAutomatically))
      }
      FormRow("Replan missed work automatically") {
        DSSwitch(isOn: store.binding(\.autoApply.replanMissedAutomatically))
      }
      FormRow("Leave past events alone", caption: "Don’t offer new times for exams, flights or appointments once they’ve passed.", divider: false) {
        DSSwitch(isOn: store.binding(\.planner.leavePastEventsAlone))
      }
    }
  }

  func time(
    _ label: String, _ start: WritableKeyPath<AppSettings, Int>, _ end: WritableKeyPath<AppSettings, Int>,
    divider: Bool = true
  ) -> some View {
    FormRow(label, divider: divider) {
      HStack(spacing: 6) {
        picker(start)
        Text("to").foregroundStyle(Theme.muted)
        picker(end)
        // End at or before the start means the window ends after midnight.
        if store.settings[keyPath: end] <= store.settings[keyPath: start] {
          Text("(next day)").foregroundStyle(Theme.muted).fixedSize()
        }
      }
    }
  }
  func picker(_ key: WritableKeyPath<AppSettings, Int>) -> some View {
    DatePicker(
      "",
      selection: Binding(
        get: {
          // By the clock, so 09:00 still reads 09:00 on the day the clocks change.
          let c = AppCalendar.current, minute = store.settings[keyPath: key]
          return c.date(bySettingHour: (minute / 60) % 24, minute: minute % 60, second: 0, of: AppClock.now) ?? AppClock.now
        },
        set: { date in
          let c = AppCalendar.current
          store.updateSettings { $0[keyPath: key] = c.component(.hour, from: date) * 60 + c.component(.minute, from: date) }
        }), displayedComponents: .hourAndMinute
    )
    .labelsHidden().datePickerStyle(.field).fixedSize()
  }
}

struct CalendarSettings: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @AppStorage("hideAllCalendars") var hideAll = false
  var embedded = false
  var body: some View {
    if !embedded {
      PaneTitle("Calendars")
      CalendarSyncStatus(sync: env.sync)
    }
    let doBearId = store.settings.doBearCalendarId
    let all = env.calendars
    // Every calendar DoBear reads (subscribed and holiday calendars included). Only a dedicated "DoBear" write
    // calendar is left out; a personal calendar chosen as the destination still holds the user's own events.
    let calendars = all.filter { !($0.id == doBearId && $0.title == Defaults.calendarName) }
    let groups = Dictionary(grouping: calendars, by: \.sourceTitle)
      .map { (source: $0.key, items: $0.value.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }) }
      .sorted { $0.source.localizedCaseInsensitiveCompare($1.source) == .orderedAscending }
    if all.isEmpty {
      Card(radius: Theme.Radius.xl) {
        EmptyState(
          symbol: "calendar", title: "Connect your calendars",
          message: "DoBear reads your events to find free time and writes blocks to its own calendar."
        ) {
          Button("Connect calendars") { Task { await env.connectCalendar() } }.buttonStyle(.ds(.primary))
        }
      }
    } else {
      ForEach(groups, id: \.source) { group in
        SettingsGroup(title: group.source.isEmpty ? "Other" : group.source) {
          HStack {
            Text("Calendar")
            Spacer()
            Text("Show").frame(width: 44)
            Text("Keep busy").frame(width: 72)
            Text("Private").frame(width: 50)
            if !embedded {
              Group {
                // One anchor for search, in the first group.
                if group.source == groups.first?.source { Text("Follow-ups").settingAnchor("Follow-ups") } else { Text("Follow-ups") }
              }
              .frame(width: 68)
            }
          }
          .font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
          .frame(height: 32)
          Hairline()
          ForEach(Array(group.items.enumerated()), id: \.element.id) { index, c in
            row(c, calendars: calendars)
              .overlay(alignment: .bottom) { if index < group.items.count - 1 { Hairline() } }
          }
        }
      }
      SettingsGroup(title: "Writes to") {
        HStack {
          Text("Write blocks to")
          Spacer()
          Picker("Write blocks to", selection: Binding(
            get: { doBearId ?? "" },
            set: { chooseWriteCalendar($0) })) {
            if !all.contains(where: { $0.title == Defaults.calendarName && $0.isWritable }) {
              Text("New “DoBear” calendar").tag("")
            }
            ForEach(all.filter(\.isWritable)) { c in Text("\(c.title) · \(c.sourceTitle)".menuTitle(40)).tag(c.id) }
          }.dsMenu()
        }
        .frame(minHeight: 46)
      }
    }
  }

  /// "" = create (or reuse) the dedicated DoBear calendar.
  private func chooseWriteCalendar(_ id: String) {
    guard let service = env.calendarService else { return }
    do {
      let destination = try service.ensureDoBearCalendar(existingId: id)
      store.updateSettings { $0.doBearCalendarId = destination }
      env.refreshEvents()
    } catch {
      env.notice = "Couldn’t use that calendar. Choose another writable calendar."
    }
  }

  private func dot(_ c: CalendarInfo) -> some View {
    Circle().fill(Color(hex: UInt32(c.colorHex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0x8E8E93))
      .frame(width: 9, height: 9)
  }

  /// Shown = not in `hiddenCalendarIds`; `hideAllCalendars` covers "none shown".
  private func row(_ c: CalendarInfo, calendars: [CalendarInfo]) -> some View {
    HStack(spacing: 10) {
      dot(c)
      Text(c.title).font(Theme.Font.uiMedium).lineLimit(1)
      if !c.isWritable { StatusPill(text: "Read-only", tone: .neutral) }
      Spacer()
      DSSwitch(
        isOn: Binding(
          get: { !hideAll && store.settings.isCalendarVisible(c.id) },
          set: { enabled in
            store.updateSettings { st in
              if hideAll {
                // Leaving "hide all": show only this one.
                st.hiddenCalendarIds = Set(calendars.map(\.id)).subtracting([c.id])
              } else if enabled {
                st.hiddenCalendarIds.remove(c.id)
              } else {
                st.hiddenCalendarIds.insert(c.id)
              }
              // Forget calendars that no longer exist.
              st.hiddenCalendarIds.formIntersection(Set(calendars.map(\.id)))
            }
            hideAll = !calendars.contains { store.settings.isCalendarVisible($0.id) }
            if hideAll { store.updateSettings { $0.hiddenCalendarIds = [] } }
            env.refreshEvents()
          })
      )
      .frame(width: 44)
      DSSwitch(isOn: Binding(get: { store.settings.keepsBusy(c.id) }, set: { busy in
        store.updateSettings { settings in
          var free = settings.freeCalendars ?? []
          if busy { free.remove(c.id) } else { free.insert(c.id) }
          settings.freeCalendars = free
        }
        env.refreshEvents()
      })).frame(width: 72)
      DSSwitch(
        isOn: Binding(
          get: { store.settings.ai.privateCalendarIds.contains(c.id) },
          set: { enabled in
            store.updateSettings {
              if enabled { $0.ai.privateCalendarIds.insert(c.id) } else { $0.ai.privateCalendarIds.remove(c.id) }
            }
            env.refreshEvents()
          })
      )
      .frame(width: 50)
      if !embedded {
        DSSwitch(isOn: Binding(get: { store.settings.asksFollowUps(c.id) }, set: { asks in
          store.updateSettings { settings in
            var ids = settings.followUpCalendars ?? []
            if asks { ids.insert(c.id) } else { ids.remove(c.id) }
            settings.followUpCalendars = ids.isEmpty ? nil : ids
          }
        }))
        .accessibilityLabel("Follow-ups").frame(width: 68)
      }
    }
    .frame(minHeight: 46)
  }
}

struct ReminderSettings: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var choosing = false
  /// Some Macs have lists but no default one, so there is nothing for "Default list" to mean.
  @State private var hasDefault = true
  var body: some View {
    PaneTitle("Reminders")
    ReminderSyncStatus(sync: env.sync)
    SettingsGroup {
      FormRow("List") {
        Button {
          // Lists added in Reminders since the last sync.
          if let lists = env.remindersService?.lists() { env.lists = lists }
          choosing = true
        } label: {
          HStack(spacing: 6) {
            Text(env.lists.first { $0.id == store.settings.remindersListId }?.title
              ?? (store.settings.remindersListId == nil && hasDefault ? "Default list" : "Choose a list"))
            Image(systemName: "chevron.up.chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
          }
        }
        .buttonStyle(.ds(.secondary, size: .small))
        .popover(isPresented: $choosing) {
          VStack(alignment: .leading, spacing: 2) {
            if hasDefault { listRow("Default list", id: nil) }
            ForEach(env.lists) { listRow($0.title, id: $0.id) }
            if env.lists.isEmpty && !hasDefault {
              Text("No lists found. Add one in the Reminders app.").font(Theme.Font.body).foregroundStyle(Theme.muted).padding(8)
            }
          }
          .padding(8).frame(width: 220).doBearAppearance()
        }
      }
      FormRow("Two-way sync", divider: false) { DSSwitch(isOn: store.binding(\.syncReminders)) }
    }
    .onChange(of: store.settings.syncReminders) { _, on in if on { env.backgroundSync() } }
    .onChange(of: store.settings.remindersListId) { _, _ in env.backgroundSync() }
    .onAppear(perform: readDefault)
    .onChange(of: env.lists) { _, _ in readDefault() }
    Button("Sync now") { Task { await env.syncReminders() } }
      .buttonStyle(.ds(.secondary))
      .disabled(!store.settings.syncReminders)
  }
  private func readDefault() {
    guard let service = env.remindersService, service.remindersAccess() == .granted else { return }
    hasDefault = service.defaultListId() != nil
  }
  private func listRow(_ title: String, id: String?) -> some View {
    Button {
      store.updateSettings { $0.remindersListId = id }
      choosing = false
    } label: {
      HStack {
        Text(title).font(Theme.Font.ui)
        Spacer()
        if store.settings.remindersListId == id { Image(systemName: "checkmark").font(Theme.Font.check) }
      }
      .padding(.horizontal, 8).frame(height: 28)
    }
    .buttonStyle(RowButtonStyle(radius: 6))
  }
}

/// The one privacy claim the app makes, true for the provider in use.
enum PrivacyCopy {
  static func line(_ ai: AISettings) -> String {
    let saved = "Everything is saved on this Mac, and DoBear never sees it. "
    return ai.enabled && ai.provider == .lmStudio ? saved + "Coach runs on this Mac too, with LM Studio."
      : saved + "If you turn on Coach, only what you choose to share goes straight to the AI provider you pick, under their terms."
  }
}

struct SyncSettings: View {
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    PaneTitle("Sync")
    Text("Apple Calendar").font(Theme.Font.captionStrong).foregroundStyle(Theme.label).settingAnchor("Apple Calendar")
    CalendarSyncStatus(sync: env.sync)
    Text("Apple Reminders").font(Theme.Font.captionStrong).foregroundStyle(Theme.label).settingAnchor("Apple Reminders")
    ReminderSyncStatus(sync: env.sync)
    Text("Apple Notes").font(Theme.Font.captionStrong).foregroundStyle(Theme.label)
    NotesSyncSettings(sync: env.sync)
    Card(radius: Theme.Radius.xl) {
      HStack(spacing: 14) {
        Image(systemName: "laptopcomputer").font(.system(size: 20, weight: .regular)).foregroundStyle(Theme.ink2)
          .frame(width: 44, height: 44)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        VStack(alignment: .leading, spacing: 3) {
          Text("Privacy").font(Theme.Font.bodyLargeStrong)
          Text(PrivacyCopy.line(env.store.settings.ai))
            .font(Theme.Font.ui).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
        }
        Spacer(minLength: 0)
      }
    }
  }
}

struct DataSettings: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State var confirm = false
  var body: some View {
    PaneTitle("Data")
    SettingsGroup {
      FormRow("Export everything as JSON", caption: "Saves one file with everything in DoBear, for your records.") {
        Button("Export") {
          let panel = NSSavePanel()
          panel.nameFieldStringValue = "DoBear.json"
          panel.present { url in
            do { try store.exportJSON().write(to: url, options: .atomic) } catch {
              env.notice = "Couldn’t export. " + error.localizedDescription
            }
          }
        }
        .buttonStyle(.ds(.secondary, size: .small))
      }
      TidyTitlesRow()
      FormRow("Delete all data on this Mac", caption: "Erases your planner and starts setup again. You can’t undo this.", divider: false) {
        Button("Delete…") { confirm = true }
          .buttonStyle(.ds(.destructive, size: .small))
          .confirmationDialog("Delete all DoBear data on this Mac?", isPresented: $confirm) {
            if env.sync.mirroredCount > 0 {
              Button("Delete everything and its calendar events", role: .destructive) { eraseEverything(removeEvents: true) }
            }
            Button(env.sync.mirroredCount > 0 ? "Delete everything, keep calendar events" : "Delete everything", role: .destructive) {
              eraseEverything(removeEvents: false)
            }
          } message: {
            Text(env.sync.mirroredCount > 0
                 ? "This erases goals, tasks, blocks and reviews. You can also remove \(env.sync.mirroredCount) block\(env.sync.mirroredCount == 1 ? "" : "s") from Apple Calendar. You can’t undo this."
                 : "This erases goals, tasks, blocks and reviews. You can’t undo this.")
          }
      }
    }
  }
  private func eraseEverything(removeEvents: Bool) {
    SetupReset.erase(env, removeEvents: removeEvents)
    SetupDraft.remove(store)
    env.pendingSetupMode = .firstTime
    env.showOnboarding = true
  }
}

/// Settings › Data › "Tidy task titles…": preview, apply in one undo step, and undo.
struct TidyTitlesRow: View {
  @EnvironmentObject var store: DataStore
  @State private var preview: [TaskTitleTidy.Change]?
  @State private var applied: [TaskTitleTidy.Change] = []
  var body: some View {
    FormRow("Tidy long task titles", caption: "Shortens titles over \(TaskTitleTidy.maxWords) words and keeps the full text in the task’s notes. You choose which.") {
      HStack(spacing: 8) {
        if !applied.isEmpty {
          Button("Undo") {
            store.mutate { TaskTitleTidy.revert(applied, in: &$0) }
            applied = []
          }
          .buttonStyle(.ds(.ghost, size: .small))
        }
        Button("Tidy task titles…") { preview = TaskTitleTidy.changes(store.tasks) }
          .buttonStyle(.ds(.secondary, size: .small))
      }
    }
    .sheet(isPresented: Binding(get: { preview != nil }, set: { if !$0 { preview = nil } })) {
      TidyTitlesSheet(changes: preview ?? [], close: { preview = nil }) { picked in
        store.mutate { TaskTitleTidy.apply(picked, to: &$0) }
        applied = picked
        preview = nil
      }
    }
  }
}

struct TidyTitlesSheet: View {
  let changes: [TaskTitleTidy.Change]
  let close: () -> Void
  let apply: ([TaskTitleTidy.Change]) -> Void
  @State private var skipped: Set<UUID> = []
  var body: some View {
    SheetChrome(title: "Tidy task titles", eyebrow: "\(changes.count) long titles", width: 560, close: close) {
      if changes.isEmpty {
        Text("No titles longer than \(TaskTitleTidy.maxWords) words.").font(Theme.Font.ui).foregroundStyle(Theme.muted)
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 0) {
            ForEach(changes) { c in
              HStack(alignment: .top, spacing: 10) {
                Toggle("", isOn: Binding(get: { !skipped.contains(c.id) }, set: { if $0 { skipped.remove(c.id) } else { skipped.insert(c.id) } }))
                  .toggleStyle(CheckToggleStyle()).labelsHidden()
                VStack(alignment: .leading, spacing: 3) {
                  HStack(spacing: 6) {
                    Text(c.newTitle).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
                    if c.newEstimate != c.oldEstimate {
                      Text(TimeFormat.duration(minutes: c.oldEstimate) + " → " + TimeFormat.duration(minutes: c.newEstimate)).font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.muted)
                    }
                  }
                  Text(c.oldTitle).font(Theme.Font.body).foregroundStyle(Theme.muted).strikethrough(color: Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
              }
              .padding(.vertical, 8)
              .overlay(alignment: .bottom) { Hairline() }
            }
          }
        }
        .frame(maxHeight: 380)
      }
    } footer: {
      Spacer()
      Button("Cancel", action: close).buttonStyle(.ds(.secondary))
      Button("Tidy \(changes.count - skipped.count)") { apply(changes.filter { !skipped.contains($0.id) }) }
        .buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
        .disabled(changes.count == skipped.count)
    }
    .onExitCommand(perform: close)
  }
}

/// "Start fresh": a full copy of the store goes to backups/ before anything is erased.
@MainActor enum SetupReset {
  static func erase(_ env: AppEnvironment, removeEvents: Bool) {
    env.store.propose(nil)
    if removeEvents { env.sync.removeAllMirrors() }
    env.store.eraseAll()
    guard env.store.safeMode == nil else { return }
    // A locked timer still has to run out, but its checkpoints belong to the erased planner.
    env.erasedFocusID = env.engine.session?.id
    env.engine.cancel()
    env.clearCalendarData()
  }

  static func backUp(_ store: DataStore) throws {
    let fm = FileManager.default
    let dir = store.fileURL.deletingLastPathComponent().appendingPathComponent("backups", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let stamp = Date.now.formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
    let target = dir.appendingPathComponent("store-before-fresh-start-\(stamp).json")
    store.saveNow()
    // The copy is made from the file, so a save that failed would leave the latest changes out of it.
    if let problem = store.saveProblem { throw NSError(domain: "DoBear", code: 1, userInfo: [NSLocalizedDescriptionKey: problem + "."]) }
    guard fm.fileExists(atPath: store.fileURL.path) else { return }
    try fm.copyItem(at: store.fileURL, to: target)
    SetupDraft.remove(store)
  }
}

private struct StylePicker: View {
  @Binding var style: WorkStyle
  var body: some View {
    SegmentedPills(values: [WorkStyle.mix, .finishFirst], selection: $style) { $0 == .mix ? "Mixed" : "Finish one thing first" }
  }
}

struct PlanningQuestions: View {
  @EnvironmentObject private var store: DataStore
  @Environment(\.dismiss) private var dismiss
  @State private var style: WorkStyle
  @State private var energy: Bool

  init(preferences: PlannerPreferences) {
    _style = State(initialValue: preferences.workStyle)
    _energy = State(initialValue: preferences.energyAware)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      BrandHeader("Planning preferences")
      VStack(alignment: .leading, spacing: 8) {
        Text("How do you like to work?").font(Theme.Font.bodyLargeStrong)
        StylePicker(style: $style)
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("Plan around your energy?").font(Theme.Font.bodyLargeStrong)
        SegmentedPills(values: [true, false], selection: $energy) { $0 ? "Yes" : "No" }
      }
      HStack {
        Spacer()
        Button("Skip") { finish(skip: true) }.buttonStyle(.ds(.secondary)).keyboardShortcut(.cancelAction)
        Button("Continue") { finish(skip: false) }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
      }
    }
    .foregroundStyle(Theme.ink).padding(24).frame(width: 400).background(Theme.canvas)
    .interactiveDismissDisabled()
  }

  private func finish(skip: Bool) {
    store.updateSettings { $0.planner.answerPlanning(style: skip ? nil : style, energy: skip ? nil : energy) }
    dismiss()
  }
}

struct OutsideWorkSwitch: View {
  @EnvironmentObject var store: DataStore
  var body: some View {
    FormRow("Reminders outside work hours?") {
      DSSwitch(isOn: Binding(get: { store.settings.planner.remindersOutsideWork == true },
        set: { on in store.updateSettings { $0.planner.remindersOutsideWork = on } }))
    }
  }
}

/// What Coach was asked to remember. The planner keeps to the ones with times, also with AI off.
struct SavedRules: View {
  @EnvironmentObject var store: DataStore
  var body: some View {
    let rules = store.settings.planner.savedRules ?? []
    if !rules.isEmpty {
      SettingsGroup(title: "Your rules") {
        ForEach(rules) { rule in
          VStack(spacing: 0) {
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 2) {
                Text(rule.text).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                Text(detail(rule)).font(Theme.Font.caption).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
              }
              Spacer(minLength: 12)
              Button("Forget") {
                store.updateSettings { s in
                  s.planner.savedRules?.removeAll { $0.id == rule.id }
                  if s.planner.savedRules?.isEmpty == true { s.planner.savedRules = nil }
                }
              }
              .buttonStyle(.ds(.ghost, size: .small)).accessibilityLabel("Forget \(rule.text)")
            }
            .padding(.vertical, 8).frame(minHeight: 44)
            if rule.id != rules.last?.id { Hairline() }
          }
        }
      }
      .settingAnchor("Your rules")
    }
  }
  private func detail(_ rule: PlanRule) -> String {
    let about = rule.taskId.flatMap { id in store.tasks.first { $0.id == id }?.title }
      ?? rule.goalId.flatMap { id in store.goals.first { $0.id == id }?.title } ?? "All work"
    let times = rule.times()
    return about + " · " + (times.isEmpty ? "Coach follows this" : times)
  }
}

struct WeekdayEditor: View {
  @EnvironmentObject var store: DataStore
  @State var expanded = false
  var body: some View {
    let p = store.settings.planner
    let days = [2, 3, 4, 5, 6, 7, 1].filter(p.workDays.contains)
    DisclosureGroup(isExpanded: $expanded) {
      VStack(spacing: 0) {
        ForEach(days, id: \.self) { day in
          let custom = p.weekdayHours?[day] != nil
          HStack(spacing: 8) {
            Text(AppCalendar.current.weekdaySymbols[day - 1]).foregroundStyle(custom ? Theme.ink : Theme.ink2)
            Spacer(minLength: 12)
            if custom {
              Button("Reset") { store.updateSettings { $0.planner.weekdayHours?[day] = nil } }
                .buttonStyle(.ds(.ghost, size: .small)).accessibilityLabel("Reset \(AppCalendar.current.weekdaySymbols[day - 1])")
            }
            minute(day, \.startMinute)
            Image(systemName: "arrow.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.faint)
            minute(day, \.endMinute)
          }
          .frame(minHeight: 40)
          if day != days.last { Hairline() }
        }
      }
      .padding(.leading, 16).padding(.top, 6)
    } label: {
      Text("Different hours on some days?").foregroundStyle(Theme.ink).padding(.leading, 2)
    }
    .font(Theme.Font.uiMedium).padding(.vertical, 8)
  }

  private func minute(_ day: Int, _ key: WritableKeyPath<WorkHours, Int>) -> some View {
    let p = store.settings.planner
    let hours = p.weekdayHours?[day] ?? p.hours
    return TimeMenu(minute: Binding(get: { hours[keyPath: key] }, set: { value in
      store.updateSettings { s in
        var overrides = s.planner.weekdayHours ?? [:]
        var custom = overrides[day] ?? s.planner.hours
        custom[keyPath: key] = value
        overrides[day] = custom
        s.planner.weekdayHours = overrides
      }
    }))
  }
}

/// A time of day in quarter hours: a quiet field in the app's style that opens the usual menu.
struct TimeMenu: View {
  var label = "Time"
  @Binding var minute: Int
  var body: some View {
    let times = Set(stride(from: 0, to: 1440, by: 15)).union([minute]).sorted()
    Picker(label, selection: $minute) {
      ForEach(times, id: \.self) { Text(TimeFormat.minuteLabel($0)).tag($0) }
    }
    .dsMenu(width: 96)
  }
}

/// "Avoid mealtimes" and, when it's on, each meal's time and length.
struct MealEditor: View {
  @EnvironmentObject var store: DataStore
  private var meals: [MealBreak] { store.settings.planner.meals ?? [] }
  var body: some View {
    let on = store.settings.planner.avoidsMeals
    FormRow("Avoid mealtimes") {
      DSSwitch(isOn: Binding(get: { on }, set: { value in store.updateSettings { $0.planner.avoidsMeals = value } }))
    }
    if on {
      ForEach(meals.indices, id: \.self) { i in
        let meal = meals[i]
        FormRow(meal.title) {
          HStack(spacing: 10) {
            TimeMenu(label: meal.title, minute: Binding(get: { meal.minute }, set: { time in
              store.updateSettings { $0.planner.meals?[i].minute = time }
            }))
            Stepper(meal.minutes == 0 ? "Off" : "\(meal.minutes) min", value: Binding(
              get: { meal.minutes }, set: { duration in store.updateSettings { $0.planner.meals?[i].minutes = duration } }
            ), in: 0...120, step: 5).fixedSize()
          }
        }
      }
    }
  }
}
