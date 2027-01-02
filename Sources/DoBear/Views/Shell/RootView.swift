import AppKit
import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

struct RootView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    Group {
      if !store.settings.onboardingCompleted || env.showOnboarding {
        OnboardingView()
      } else {
        MainShell()
      }
    }
    .background(Theme.canvas)
    .ignoresSafeArea()
    .doBearAppearance()
    .modifier(RootSheets())
    .workspaceOverlays()
    .coachCommandBar()
    .modifier(RootToasts())
    .modifier(RootLifecycle())
    .launchReveal()
    .modifier(StoreSafeModeAlert())
  }
}

/// Round 1: the store opened in safe mode (unreadable or newer data), so saves are blocked. Say so once per launch.
private struct StoreSafeModeAlert: ViewModifier {
  @EnvironmentObject var store: DataStore
  @State private var dismissed = false
  func body(content: Content) -> some View {
    content.alert(
      store.safeMode?.title ?? "",
      isPresented: Binding(get: { store.safeMode != nil && !dismissed }, set: { if !$0 { dismissed = true } })
    ) {
      if let url = store.safeMode?.keptFileURL {
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]); dismissed = true }
      }
      Button("OK", role: .cancel) { dismissed = true }
    } message: {
      Text(store.safeMode?.message ?? "")
    }
  }
}

/// Sidebar, the current screen with the proposal bar, and the calendar's right pane.
private struct MainShell: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @AppStorage(SidebarPrefs.hidden) private var sidebarHidden = false
  var body: some View {
    HStack(spacing: 0) {
      if !sidebarHidden {
        Sidebar()
          .transition(.move(edge: .leading))
        Hairline(vertical: true)
      }
      // The plan strip is docked below the screen in its own reserved space, so it never covers events or the composer.
      VStack(spacing: 0) {
        ScreenSwitch()
          .id(env.screen.transitionKey)
          .transition(.pageIn(y: 5))
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Theme.surface)
        ProposalBar()
      }
      .launchRevealPage()
      // With the sidebar hidden the window's traffic lights and the floating toggle sit over the page's top-left
      // corner. Pages read `shellLeadingInset` and indent any header row that shares that band, so the toggle
      // never covers a title or button. The inset animates with the sidebar (same transaction).
      .environment(\.shellLeadingInset, sidebarHidden ? ShellChrome.leadingInset : 0)
      .overlay(alignment: .topLeading) {
        if sidebarHidden {
          SidebarToggleButton()
            .padding(.leading, ShellChrome.toggleX).padding(.top, ShellChrome.toggleY)
            .transition(.opacity)
        }
      }
      .motion(value: env.screen.transitionKey)
      .animation(DS.animation(Theme.Motion.drawer), value: store.pendingChangeSet?.id)
      if env.screen == .week && env.period != .today {
        Hairline(vertical: true)
        TodayInspector().frame(width: 288)
      }
    }
    .clipped()
    .animation(DS.animation(Theme.Motion.drawer), value: sidebarHidden)
  }
}

/// Geometry of the window chrome that floats over the page when the sidebar is hidden.
enum ShellChrome {
  /// Leading edge of the floating sidebar toggle, just right of the traffic lights.
  static let toggleX: CGFloat = 78
  /// Top of the toggle: centred on the calendar's 52 pt toolbar row (and the window's title-bar band).
  static let toggleY: CGFloat = 14
  /// Where page content may start horizontally in the top band: past the lights and the 24 pt toggle, plus a gap.
  static let leadingInset: CGFloat = toggleX + 24 + 12
  /// Height of the band that the lights and the toggle occupy.
  static let bandHeight: CGFloat = 44
}

private struct ShellLeadingInsetKey: EnvironmentKey { static let defaultValue: CGFloat = 0 }

extension EnvironmentValues {
  /// Absolute leading inset (from the content's left edge) that header rows in the top band must clear.
  /// 0 while the sidebar is shown.
  var shellLeadingInset: CGFloat {
    get { self[ShellLeadingInsetKey.self] }
    set { self[ShellLeadingInsetKey.self] = newValue }
  }
}

/// Pads a header row so it clears the window chrome when the sidebar is hidden. `base` is the row's own
/// leading padding; the row gets whichever is larger.
struct ShellHeaderInset: ViewModifier {
  var base: CGFloat
  @Environment(\.shellLeadingInset) private var inset
  func body(content: Content) -> some View { content.padding(.leading, max(base, inset)) }
}

extension View {
  func shellHeaderInset(base: CGFloat) -> some View { modifier(ShellHeaderInset(base: base)) }
}

enum SidebarPrefs {
  static let hidden = "shell.sidebarHidden"
}

/// Hides or shows the main sidebar (also ⌘⌃S).
struct SidebarToggleButton: View {
  @AppStorage(SidebarPrefs.hidden) private var hidden = false
  var body: some View {
    Button { withAnimation(DS.animation(Theme.Motion.drawer)) { hidden.toggle() } } label: {
      Image(systemName: hidden ? "chevron.right" : "chevron.left").font(.system(size: 12.5, weight: .semibold)).frame(width: 24, height: 24)
    }
    .buttonStyle(IconButtonStyle())
    .help(hidden ? "Show sidebar  ⌘⌃S" : "Hide sidebar  ⌘⌃S")
    .accessibilityLabel(hidden ? "Show sidebar" : "Hide sidebar")
  }
}

private extension AppEnvironment.Screen {
  /// Today and Week are one CalendarView, so switching between them must not re-create it or fade.
  var transitionKey: AppEnvironment.Screen { self == .today ? .week : self }
}

private struct ScreenSwitch: View {
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    switch env.screen {
    case .week, .today: CalendarView()
    case .goals: GoalsView().flatSurfaces()
    case .habits: HabitsView()
    case .tasks: TasksView().flatSurfaces()
    case .notes: NotesView().flatSurfaces()
    case .journal: JournalView().flatSurfaces()
    case .insights: InsightsView().flatSurfaces()
    case .coach: CoachView().flatSurfaces()
    }
  }
}

private struct ProposalBar: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    // The Coach page pins the proposal above its input instead.
    if let proposal = store.pendingChangeSet, env.screen != .coach {
      if env.screen == .week || env.screen == .today {
        ProposalReview(proposal: proposal, docked: true).id(proposal.id)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      } else {
        let n = proposal.changeCount
        HStack {
          Spacer()
          Button("\(n) change\(n == 1 ? "" : "s") to review") {
            withAnimation(DS.animation(Theme.Motion.spring)) { env.screen = .week }
          }.buttonStyle(.ds(.ghost, size: .small))
        }
        .padding(.horizontal, 16).frame(height: 32)
        .background(Theme.surface).overlay(alignment: .top) { Hairline() }
      }
    }
  }
}

private struct RootSheets: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  func body(content: Content) -> some View {
    content.modifier(CoachRequestPresentation(request: env.automatedCoachRequest)).sheet(isPresented: $env.askingPlanning, onDismiss: env.resumeWeekPlan) {
      PlanningQuestions(preferences: env.store.settings.planner).doBearAppearance()
    }
    .sheet(isPresented: Binding(get: { env.restReview != nil }, set: { if !$0 { env.restReview = nil } })) {
      if let day = env.restReview { RestChoices(day: day).doBearAppearance() }
    }
    .sheet(item: $env.allDayQuestion, onDismiss: { env.nextAllDayQuestion() }) { event in
      AllDayQuestion(event: event).interactiveDismissDisabled().doBearAppearance()
    }
    .sheet(isPresented: $env.reviewingInterrupted) {
      InterruptedReview().doBearAppearance()
    }
    .sheet(item: $env.sheet) { sheet in
      Group {
        switch sheet {
        case .recap: SeasonRecapView()
        case .capture: QuickCaptureView().padding(20)
        case .focus: FocusStartSheet()
        case .daily: DailyReviewView()
        case .weekly: WeeklyReviewView()
        case .manifesto: ManifestoView()
        case .journalNote: JournalNoteSheet()
        case .missed: MissedReviewSheet()
        }
      }
      .doBearAppearance()
    }
  }
}

private struct RootToasts: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  func body(content: Content) -> some View {
    content
      .overlay(alignment: .top) {
        VStack(spacing: 8) {
          SaveProblemToast(store: env.store)
          if let notice = env.notice {
            Toast(text: notice, symbol: "exclamationmark.circle") {
              if env.canUnpinMissed { Button("Unpin and replan") { env.unpinMissedAndReplan() } }
              Button("Dismiss") { env.notice = nil }
            }
            .transition(.move(edge: .top).combined(with: .opacity))
          }
        }
        .padding(.top, 14)
      }
      .overlay(alignment: .bottomTrailing) {
        VStack(alignment: .trailing, spacing: 8) {
          if let toast = env.autoToast {
            Toast(text: toast, symbol: "arrow.uturn.backward") {
              Button("Undo") { env.undoAutomatic() }
              Button("Dismiss") { env.autoToast = nil }
            }
          }
          // The floating timer carries this itself; without it, the main window does.
          if env.startedNext != nil, !env.store.settings.focus.showFloatingWidget, let session = env.engine.session {
            Toast(text: "Started · " + session.title) {
              Button("Undo") { env.undoStartedNext() }
            }
          }
          DeleteUndoToast()
        }
        .padding(18)
        .padding(.bottom, env.store.pendingChangeSet == nil ? 0 : 52)
      }
      .animation(DS.animation(Theme.Motion.surface), value: env.notice)
      .animation(DS.animation(Theme.Motion.surface), value: env.autoToast)
  }
}

/// Stays until a save works, with no Dismiss: closing DoBear now would lose the changes.
struct SaveProblemToast: View {
  @ObservedObject var store: DataStore
  var body: some View {
    if let problem = store.saveProblem {
      Toast(text: problem + ". Keep DoBear open.", symbol: "exclamationmark.triangle.fill") {
        Button("Try again") { store.saveNow() }
        Button("Save a copy…") { SaveProblem.saveCopy(store) }
      }
      .transition(.move(edge: .top).combined(with: .opacity))
    }
  }
}

private struct RootLifecycle: ViewModifier {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @Environment(\.openWindow) private var openWindow
  func body(content: Content) -> some View {
    content
      .onAppear {
        env.mainAction = { openWindow(id: "main") }
        FocusCompletionWatcher.install(env)
        env.syncHabitTasks()
      }
      // r7 integration: milestone auto-complete runs app-wide, not only after Goals opens.
      .milestoneAutoComplete()
      .onChange(of: HabitTaskKey(store: store)) { env.syncHabitTasks() }
      // Bug 1: a proposal that changes nothing never shows a bar; say so and clear it.
      .onChange(of: store.pendingChangeSet?.id) { clearEmptyProposal() }
      .onChange(of: store.settings.ai.enabled) {
        if !store.settings.ai.enabled && env.screen == .coach { env.screen = .week }
      }
      .onChange(of: env.selectedDate) { env.refreshEvents() }
  }
  private func clearEmptyProposal() {
    guard store.pendingChangeSet != nil, ChangeSetHygiene.effective(store.pendingChangeSet) == nil else { return }
    store.propose(nil)
    env.briefly("Nothing to change")
  }
}

extension AppEnvironment.Screen {
  /// Sidebar label and SF Symbol (mockup 01-week nav).
  var navTitle: String { self == .week ? "Calendar" : title }
  /// Sidebar and ⌘-number order: Today (⌘1) sits above Calendar (⌘2); Notes is its own tab after Tasks.
  /// Today is still drawn by the calendar shell (`period == .today`) but is its own destination in the sidebar.
  static var navCases: [Self] { [.today, .week, .goals, .tasks, .notes, .habits, .journal, .insights, .coach] }
  var symbol: String {
    switch self {
    case .today: "sun.max"
    case .week: "calendar"
    case .goals: "target"
    case .habits: "square.grid.3x3"
    case .tasks: "checklist"
    case .notes: "note.text"
    case .journal: "book.closed"
    case .insights: "chart.bar"
    case .coach: "point.topleft.down.to.point.bottomright.curvepath"
    }
  }
}

struct SidebarHeader: View {
  var body: some View {
    HStack(spacing: 8) {
      BearMark(mood: .alert, size: 28, tile: true).launchRevealLogoAnchor()
      Text(DemoWorkspace.preview ? "Preview" : DemoWorkspace.enabled ? "DoBear Demo" : "DoBear").font(.system(size: 17, weight: .semibold)).tracking(-0.3).foregroundStyle(Theme.ink)
        .lineLimit(1).fixedSize()
      Spacer(minLength: 0)
      SidebarToggleButton()
    }
  }
}

struct Sidebar: View {
  var initialAnchor: UnitPoint = .top
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @Namespace private var selection
  var goals: [Goal] {
    store.goals.filter { $0.seasonId == env.displayedSeason?.id && !$0.isSupportArea && !$0.archived }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 1) {
      SidebarHeader()
      .padding(.leading, 6).padding(.trailing, 2)
      .padding(.top, 40).padding(.bottom, 18)

      SidebarSearchField().padding(.bottom, 10)

      // Custom lists live in the Tasks rail; smart lists sit under the navigation.
      ForEach(AppEnvironment.Screen.navCases) { item in
        navRow(item)
      }

      // Smart lists and goals scroll when the window is short, so Season and Settings always fit.
      ScrollView {
        VStack(alignment: .leading, spacing: 1) {
          SmartListsSection()

          if let season = env.displayedSeason {
            SectionHeader(title: "\(season.title) goals").padding(.horizontal, 9).padding(.top, 18).padding(.bottom, 6)
          }
          ForEach(goals) { goal in
            Button {
              env.selectedGoal = goal.id
              withAnimation(DS.animation(Theme.Motion.spring)) { env.screen = .goals }
            } label: {
              HStack(spacing: 9) {
                GoalDot(goal: goal).frame(width: 16)
                Text(goal.title).font(Theme.Font.ui).foregroundStyle(goal.isCompleted ? Theme.muted : Theme.ink2).lineLimit(1)
                Spacer(minLength: 4)
                if goal.isCompleted {
                  Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.ok)
                    .accessibilityLabel("Done")
                } else {
                  Circle().fill(GoalProgress(goal: goal, env: env).color).frame(width: 7, height: 7)
                }
              }
              .padding(.horizontal, 9).frame(height: 30)
            }
            .buttonStyle(RowButtonStyle())
          }
        }
      }
      .defaultScrollAnchor(initialAnchor, for: .initialOffset)
      .scrollIndicators(.visible)
      .scrollBounceBehavior(.basedOnSize)
      .frame(minHeight: 0, maxHeight: .infinity)
      .clipped()
      .padding(.bottom, 8)
      SetupLaterCard()
      if let season = env.displayedSeason {
        Button {
          withAnimation(DS.animation(Theme.Motion.spring)) { env.screen = .goals }
        } label: {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text(season.title).font(Theme.Font.bodyMedium.weight(.semibold)).foregroundStyle(Theme.ink)
              Spacer()
              Text(season.weekLabel).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
            }
            ProgressTrack(value: season.fractionElapsed(), color: Theme.progress, height: 4, track: .black.opacity(0.08))
          }
          .padding(12)
          .background(.black.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(CardButtonStyle(radius: 10))
      }
      SettingsLink {
        HStack(spacing: 10) {
          Image(systemName: "gearshape").font(.system(size: 13, weight: .medium)).frame(width: 18)
          Text("Settings").font(Theme.Font.ui)
          Spacer(minLength: 0)
          Text("⌘,").font(Theme.Font.caption).foregroundStyle(Theme.faint)
        }
        .foregroundStyle(Theme.ink2)
        .padding(.horizontal, 9).frame(height: 30).contentShape(Rectangle())
      }
      .buttonStyle(RowButtonStyle())
      .padding(.top, 6)
    }
    .padding(.horizontal, 10).padding(.bottom, 12)
    .frame(width: 212)
    .frame(maxHeight: .infinity, alignment: .top)
    .background(Theme.sidebar)
    .background(VisualEffect())
  }

  private func navRow(_ item: AppEnvironment.Screen) -> some View {
    let selected = CalendarMemory.isSelected(item, env: env)
    return Button {
      // Clicking Goals while a goal page is open returns to the overview.
      if item == .goals && env.screen == .goals { NotificationCenter.default.post(name: .doBearGoalsHome, object: nil) }
      withAnimation(DS.animation(Theme.Motion.spring)) { CalendarMemory.open(item, env: env) }
    } label: {
      HStack(spacing: 9) {
        Group {
          if item == .coach {
            // A plain monochrome glyph like the other rows (the bear appears enough elsewhere); a pending AI
            // proposal shows as the count badge on the right.
            RouteMark(color: selected ? Theme.ink : Theme.muted, size: 16)
          } else {
            Image(systemName: item.symbol).font(.system(size: 13.5, weight: .regular))
          }
        }
        .frame(width: 16)
        .foregroundStyle(selected ? Theme.ink : Theme.muted)
        Text(item.navTitle).font(Theme.Font.uiMedium).foregroundStyle(selected ? Theme.ink : Theme.ink2)
        Spacer()
        if item == .coach, !selected {
          CoachBusyBadge(chat: env.coachChat).transition(.identity)
        }
        if item == .coach, let pending = store.pendingChangeSet, pending.source == .ai {
          Text("\(pending.changeCount)").font(Theme.Font.number(11, .medium)).foregroundStyle(Theme.ink2)
            .padding(.horizontal, 6).frame(height: 18).background(Theme.surface2, in: Capsule())
            .accessibilityLabel("\(pending.changeCount) proposed changes")
        }
      }
      .padding(.horizontal, 9).frame(height: 30)
      .background {
        if selected {
          RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.selection)
            .matchedGeometryEffect(id: "nav", in: selection)
        }
      }
    }
    .buttonStyle(RowButtonStyle(hoverFill: selected ? .clear : Theme.hover))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// Today and Calendar share one CalendarView (`period == .today` is Today), but they are separate sidebar
/// destinations. Calendar reopens the view it was last left in.
@MainActor enum CalendarMemory {
  static let key = "calendar.lastPeriod"
  static var lastPeriod: CalendarPeriod {
    let raw = UserDefaults.standard.string(forKey: key)
    return raw.flatMap(CalendarPeriod.init(rawValue:)).flatMap { $0 == .today ? nil : $0 } ?? .week
  }
  static func remember(_ period: CalendarPeriod) {
    guard period != .today else { return }
    UserDefaults.standard.set(period.rawValue, forKey: key)
  }
  static func isSelected(_ item: AppEnvironment.Screen, env: AppEnvironment) -> Bool {
    switch item {
    case .today: env.screen == .week && env.period == .today
    case .week: env.screen == .week && env.period != .today
    default: env.screen == item
    }
  }
  static func open(_ item: AppEnvironment.Screen, env: AppEnvironment) {
    switch item {
    case .today:
      // Today always shows today: bring the date (and so the loaded event window) back from wherever Calendar was.
      if !env.calendar.isDate(env.selectedDate, inSameDayAs: AppClock.now) { env.selectedDate = AppClock.now }
      env.period = .today; env.screen = .week
    case .week:
      if env.period == .today { env.period = lastPeriod }
      env.screen = .week
    default: env.screen = item
    }
  }
}

extension Season {
  var weekLabel: String { "Week \(max(1, (dayNumber() + 6) / 7)) of \((totalDays + 6) / 7)" }
}

extension View {
  func panel() -> some View { Card { self } }
}

enum ReleaseVersion {
  static func label(info: [String: Any]) -> String {
    ["CFBundleShortVersionString", "DoBearReleaseChannel"].compactMap { info[$0] as? String }.joined(separator: " ")
  }
  static var label: String { label(info: Bundle.main.infoDictionary ?? [:]) }
}

struct AppCommands: Commands {
  @ObservedObject var env: AppEnvironment
  @Environment(\.openWindow) private var openWindow
  @AppStorage(SidebarPrefs.hidden) private var sidebarHidden = false
  var body: some Commands {
    // Listed in the menu bar so they can be found (and reached with VoiceOver), not hidden buttons.
    CommandGroup(replacing: .appInfo) {
      Button("About DoBear") {
        openWindow(id: "about")
      }
    }
    CommandGroup(replacing: .help) {
      Button("DoBear website") { DoBearLink.website.open() }
      Button("Download latest version") { DoBearLink.download.open() }
      Button("Send feedback…") { SupportMail.open() }
    }
    CommandGroup(replacing: .newItem) {
      Button("New task") { if Workspace.shared.newTask == nil { Workspace.shared.newTask = NewTaskSeed.current() } }
        .keyboardShortcut("n", modifiers: .command)
      Button("New event") {
        if Workspace.shared.newEvent == nil {
          Workspace.shared.newEvent = NewEventSeed(day: env.shownDay)
        }
      }
      .keyboardShortcut("n", modifiers: [.command, .option])
      Button("New journal note") { env.sheet = .journalNote }.keyboardShortcut("j", modifiers: [.command, .shift])
    }
    CommandMenu("Navigate") {
      Button("Search") { CoachProactive.shared.commandBarOpen = false; Workspace.shared.searchOpen.toggle() }.keyboardShortcut("k", modifiers: .command)
      Button("Ask Coach") {
        if env.store.settings.ai.enabled { Workspace.shared.searchOpen = false; CoachProactive.shared.commandBarOpen.toggle() }
        else { env.go(.coach) }
      }
        .keyboardShortcut("j", modifiers: .command)
      Divider()
      // ⌘1 Today, ⌘2 Calendar (its last Day / 3 Days / Week / Month view), then the sidebar order.
      ForEach(Array(AppEnvironment.Screen.navCases.enumerated()), id: \.element) { n, screen in
        Button(screen.navTitle) { CalendarMemory.open(screen, env: env) }
          .keyboardShortcut(KeyEquivalent(Character(String(n + 1))))
      }
      Divider()
      Button(sidebarHidden ? "Show sidebar" : "Hide sidebar") {
        withAnimation(DS.animation(Theme.Motion.drawer)) { sidebarHidden.toggle() }
      }.keyboardShortcut("s", modifiers: [.command, .control])
      // Bare keys act only when no text is being edited; while typing they reach the text field as usual.
      Button("Go to today") { if !TypingKeys.forwardText("t") { env.selectedDate = AppClock.now } }.keyboardShortcut("t", modifiers: [])
      Button("Previous period") { if !TypingKeys.forward(#selector(NSResponder.moveLeft(_:))) { env.navigate(-1) } }
        .keyboardShortcut(.leftArrow, modifiers: [])
      Button("Next period") { if !TypingKeys.forward(#selector(NSResponder.moveRight(_:))) { env.navigate(1) } }
        .keyboardShortcut(.rightArrow, modifiers: [])
      Button("Zoom in") { env.hourHeight = min(128, env.hourHeight + 8) }.keyboardShortcut("+")
      Button("Zoom out") { env.hourHeight = max(32, env.hourHeight - 8) }.keyboardShortcut("-")
      Button("Quick capture") { env.panels.capture() }.keyboardShortcut("a", modifiers: [.command, .shift])
    }
    // Text first: while a text field or editor has focus, ⌘Z / ⇧⌘Z edit its text (the system behaviour).
    // Elsewhere they undo and redo the last change to your data.
    CommandGroup(replacing: .undoRedo) {
      Button("Undo") { if !DraftUndo.send(undo: true) { env.undo() } }.keyboardShortcut("z")
      Button("Redo") { if !DraftUndo.send(undo: false) { env.redo() } }
        .keyboardShortcut("z", modifiers: [.command, .shift])
    }
  }
}


/// Menu shortcuts that would otherwise steal keys from a text field: while text is being edited, the key's normal
/// text action runs instead and the shortcut is skipped.
@MainActor enum TypingKeys {
  private static var editor: NSTextView? {
    guard let text = NSApp.keyWindow?.firstResponder as? NSTextView, text.isEditable else { return nil }
    return text
  }
  static var isTyping: Bool { editor != nil }
  /// A ⌘ key was pressed, rather than its button clicked.
  static var isShortcut: Bool {
    guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
    return event.modifierFlags.contains(.command)
  }
  /// Sends `action` to the text being edited. Returns true when there was one.
  static func forward(_ action: Selector) -> Bool {
    guard let text = editor else { return false }
    text.doCommand(by: action)
    return true
  }
  /// Types `string` into the text being edited. Returns true when there was one.
  static func forwardText(_ string: String) -> Bool {
    guard let text = editor else { return false }
    text.insertText(string, replacementRange: text.selectedRange())
    return true
  }
}
