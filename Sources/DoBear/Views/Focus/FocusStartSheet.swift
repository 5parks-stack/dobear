import DoBearCore
import DoBearFocus
import SwiftUI

extension FocusSound {
  var label: String {
    switch self {
    case .off: "Off"
    case .lofi: "Lo-fi"
    case .cafe: "Café"
    case .brownNoise: "Brown noise"
    }
  }
}

/// Start focus (02-focus left card): goal square, title and time, then Blocking, Lock, Block list, Sound.
struct FocusStartSheet: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var title = ""
  @State private var minutes = 25
  @State private var mode = BlockingMode.soft
  @State private var sound = FocusSound.off
  @State private var locked = false
  @State private var breakID: UUID?
  @State private var preset = BlockPreset(name: "Custom")
  @State private var site = ""
  @State private var editing = false
  @State private var apps: [InstalledApp]?
  @State private var pomodoroOn = false
  @State private var pomo = PomodoroConfig.classic
  @State private var pomoPreset = PomodoroPreset.classic
  /// Last-used block list and free-form length, so the next session starts the same way.
  @AppStorage("focus.lastPresetId") private var lastPresetId = ""
  @AppStorage("focus.lastMinutes") private var lastMinutes = 25
  /// Snapshot hook: open with the Timer segment preset.
  var initialPomodoro: Bool? = nil
  /// Closes the floating window. Without it this is the sheet in DoBear's own window.
  var close: (() -> Void)? = nil
  /// Ready for a title as it opens.
  var typing = false
  @FocusState private var naming: Bool
  private func dismiss() { if let close { close() } else { env.sheet = nil } }

  enum PomodoroPreset: String, CaseIterable { case classic = "25/5", long = "50/10", custom = "Custom" }
  enum TimerKind: String, CaseIterable { case continuous = "Continuous", pomodoro = "Pomodoro" }

  private var timerKind: Binding<TimerKind> {
    Binding(get: { pomodoroOn ? .pomodoro : .continuous }, set: { pomodoroOn = $0 == .pomodoro })
  }
  private var presetBinding: Binding<PomodoroPreset> {
    Binding(
      get: { pomoPreset },
      set: { p in
        pomoPreset = p
        let relax = pomo.relaxBlockingOnBreaks
        switch p {
        case .classic: pomo = .classic
        case .long: pomo = .long
        case .custom: break
        }
        pomo.relaxBlockingOnBreaks = relax
      })
  }
  private var missingTargets: Bool {
    mode != .off && !preset.hasTargets(excluding: Bundle.main.bundleIdentifier, sitesEnabled: !DemoWorkspace.enabled)
  }

  private var blockTargets: some View {
    let ids = preset.apps.filter { $0 != Bundle.main.bundleIdentifier }
    let names = ids.map { preset.appNames[$0] ?? AppIcons.name($0) }
    let items = names + (DemoWorkspace.enabled ? [] : preset.domains)
    return HStack(spacing: 10) {
      Text(missingTargets ? (DemoWorkspace.enabled ? "Choose an app to block" : "Choose an app or site to block") : items.joined(separator: ", "))
        .lineLimit(2).foregroundStyle(missingTargets ? Theme.warn : Theme.ink2)
        .help(items.joined(separator: ", "))
      Spacer()
      Button(missingTargets ? "Choose apps" : "Edit list") {
        editing = true
      }.buttonStyle(.ds(.secondary, size: .small))
        .popover(isPresented: $editing) {
          VStack(alignment: .trailing, spacing: 8) {
            editor
            Button("Done") { editing = false }.buttonStyle(.ds(.secondary, size: .small))
          }.padding(12).frame(width: 440).doBearAppearance()
            .onDisappear(perform: takeSite)
            .task { apps = await AppCatalog.load() }
        }
    }.padding(.vertical, 6)
  }

  var body: some View {
    let block = env.focusBlock
    let goal = store.goal(block?.goalId)
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        FocusBear(pose: .ready, size: 40)
        VStack(alignment: .leading, spacing: 2) {
          TextField("What are you working on?", text: $title)
            .textFieldStyle(.plain).font(Theme.Font.title).tracking(-0.2).focused($naming)
          HStack(spacing: 6) {
            if let goal { GoalDot(color: Theme.goal(goal.colorIndex).solid, size: 8).help(goal.title) }
            Text(
              (block.map { CalendarTileTime.range($0.start, $0.end) } ?? "Starts now")
                + (pomodoroOn ? " · " + TimeFormat.duration(minutes: pomo.totalMinutes) : "")
            )
            .font(Theme.Font.number(13, .regular)).foregroundStyle(Theme.muted)
          }
        }
        Spacer()
        IconButton("xmark", label: "Cancel", size: 24, action: dismiss)
      }
      // Round 5: the user's own notes for this block, and how it went last time.
      VStack(alignment: .leading, spacing: 8) {
        PinnedNotes(block: block, title: title)
        LastTimeLine(title: title.isEmpty ? (block?.title ?? "") : title, goalId: block?.goalId, compact: true)
      }
      .padding(.top, 12)
      VStack(spacing: 0) {
        if pomodoroOn {
          pomodoroRows.transition(.opacity)
        } else {
          FormRow("Length") {
            ValueStepper(
              text: "\(minutes) min", atMin: minutes <= 5, atMax: minutes >= 480, decrement: { minutes = max(5, minutes - 5) },
              increment: { minutes = min(480, minutes + 5) })
          }
        }
        FormRow("Blocking", divider: false) {
          SegmentedPills(values: BlockingMode.allCases, selection: $mode) { $0.rawValue.capitalized }
        }
        if mode != .off { blockTargets }
        else if !preset.hasTargets(excluding: Bundle.main.bundleIdentifier, sitesEnabled: !DemoWorkspace.enabled) {
          Button("Choose distractions") { mode = .soft; editing = true }
        }
        MoreOptions(startOpen: locked) {
          VStack(spacing: 0) {
                FormRow("Timer") {
                  SegmentedPills(values: TimerKind.allCases, selection: timerKind) { $0.rawValue }
                }
                FormRow("Lock until the end") { DSSwitch(isOn: $locked) }
                if pomodoroOn && mode != .off {
                  FormRow("Break list") {
                    BlockListPicker(label: "Break list", selection: $breakID, presets: store.settings.focus.presets, offLabel: "Same as session", onCard: true)
                  }
                }
                FormRow("Sound", divider: false) {
                  SegmentedPills(values: [FocusSound.lofi, .brownNoise, .cafe, .off], selection: $sound) { $0.label }
                }
          }
        }
        .padding(.top, 10)
      }
      .padding(.top, 14)
      HStack {
        Button("Cancel", action: dismiss).buttonStyle(.ds(.secondary)).keyboardShortcut(.cancelAction)
        Spacer()
        Button("Start focus") { start() }
          .buttonStyle(.ds(.primary, size: .large))
          .keyboardShortcut(.defaultAction)
          .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || env.engine.session != nil || missingTargets)
      }
      .padding(.top, 14)
    }
    .padding(20)
    .frame(width: 440)
    .background(Theme.surface)
    .onAppear {
      title = env.focusBlock?.title ?? ""
      if typing, title.isEmpty { naming = true }
      minutes = min(480, max(5, env.focusBlock?.minutes ?? lastMinutes))
      let prefs = store.settings.focus
      mode = prefs.defaultBlocking
      sound = prefs.defaultSound
      // The task's own block list, then the block's (protected window), then the last one used.
      let block = env.focusBlock
      let own = block?.taskId.flatMap { store.task($0)?.blockingRule?.presetID } ?? block?.blockingPresetID
      if let p = prefs.presets.first(where: { $0.id == own })
        ?? prefs.presets.first(where: { $0.id.uuidString == lastPresetId }) ?? prefs.presets.first { preset = p }
      if !preset.hasTargets(excluding: Bundle.main.bundleIdentifier, sitesEnabled: !DemoWorkspace.enabled) { mode = .off }
      if let saved = prefs.pomodoro {
        pomo = saved
        pomo.roundsCompleted = nil
        pomoPreset =
          saved.workMinutes == 25 && saved.breakMinutes == 5 && saved.rounds == 4 ? .classic
          : saved.workMinutes == 50 && saved.breakMinutes == 10 && saved.rounds == 3 ? .long : .custom
      }
      pomodoroOn = initialPomodoro ?? prefs.usePomodoro ?? false
    }
  }

  @ViewBuilder private var pomodoroRows: some View {
    FormRow("Rounds") {
      HStack(spacing: 8) {
        SegmentedPills(values: PomodoroPreset.allCases, selection: presetBinding) { $0.rawValue }
        ValueStepper(
          text: "\(pomo.rounds)×", atMin: pomo.rounds <= 1, atMax: pomo.rounds >= 12, decrement: { pomo.rounds = max(1, pomo.rounds - 1) },
          increment: { pomo.rounds = min(12, pomo.rounds + 1) })
      }
    }
    if pomoPreset == .custom {
      FormRow("Focus") {
        ValueStepper(
          text: "\(pomo.workMinutes) min", atMin: pomo.workMinutes <= 5, atMax: pomo.workMinutes >= 180, decrement: { pomo.workMinutes = max(5, pomo.workMinutes - 5) },
          increment: { pomo.workMinutes = min(180, pomo.workMinutes + 5) })
      }
      FormRow("Break") {
        ValueStepper(
          text: "\(pomo.breakMinutes) min", atMin: pomo.breakMinutes <= 1, atMax: pomo.breakMinutes >= 60, decrement: { pomo.breakMinutes = max(1, pomo.breakMinutes - 1) },
          increment: { pomo.breakMinutes = min(60, pomo.breakMinutes + 1) })
      }
      FormRow("Long break") {
        HStack(spacing: 8) {
          ValueStepper(
            text: "\(pomo.longBreakMinutes) min", atMin: pomo.longBreakMinutes <= 5, atMax: pomo.longBreakMinutes >= 90, decrement: { pomo.longBreakMinutes = max(5, pomo.longBreakMinutes - 5) },
            increment: { pomo.longBreakMinutes = min(90, pomo.longBreakMinutes + 5) })
          ValueStepper(
            text: pomo.longBreakEvery == 0 ? "Never" : "Every \(pomo.longBreakEvery)", atMin: pomo.longBreakEvery <= 0, atMax: pomo.longBreakEvery >= 8,
            decrement: { pomo.longBreakEvery = max(0, pomo.longBreakEvery - 1) },
            increment: { pomo.longBreakEvery = min(8, pomo.longBreakEvery + 1) })
        }
      }
    }
  }

  private var editor: some View {
    BlockTargetsEditor(
      preset: $preset, presets: store.settings.focus.presets, apps: apps, sites: !DemoWorkspace.enabled,
      pairing: env.engine.bridge.pairing, site: $site)
  }

  /// A website still in its field, without Return.
  private func takeSite() {
    guard let all = ChipField.adding(site, to: preset.domains, clean: siteName) else { return }
    preset.domains = all
    site = ""
  }

  private func start() {
    takeSite()
    guard !missingTargets else { return }
    let block = env.focusBlock
    var session = FocusSession(
      title: title, blockId: block?.id, taskId: block?.taskId, goalId: block?.goalId,
      plannedMinutes: pomodoroOn ? max(1, pomo.totalMinutes) : minutes,
      blocking: mode, locked: locked, blockedApps: preset.apps, blockedDomains: DemoWorkspace.enabled ? [] : preset.domains, sound: sound)
    session.subtaskId = block?.subtaskId ?? store.task(block?.taskId).flatMap(TaskParts.focusPart)?.id
    if pomodoroOn {
      var config = pomo
      config.relaxBlockingOnBreaks = false
      session.breakPreset = store.settings.focus.presets.first { $0.id == breakID }
      session.pomodoro = config
    }
    if store.settings.focus.presets.contains(where: { $0.id == preset.id }) { lastPresetId = preset.id.uuidString }
    if block == nil && !pomodoroOn { lastMinutes = minutes }
    let usePomodoro = pomodoroOn, config = pomo
    store.updateSettings {
      $0.focus.usePomodoro = usePomodoro
      if usePomodoro { $0.focus.pomodoro = config }
    }
    env.cancelStartedNext()
    FocusCompletionWatcher.install(env)
    env.engine.start(session, preferences: store.settings.focus)
    // Starting focus by hand opens the block's "Open at start" files too (once per block).
    if let block { OpenAtStart.shared.fire(block, env: env, startFocus: false) }
    dismiss()
    if store.settings.focus.showFloatingWidget { env.panels.widget() }
  }
}

/// The list, apps and websites for one focus session.
struct BlockTargetsEditor: View {
  @Binding var preset: BlockPreset
  let presets: [BlockPreset]
  let apps: [InstalledApp]?
  var sites = true
  let pairing: BrowserPairing
  @Binding var site: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      if presets.isEmpty {
        BlockListPicker(label: "Block list", selection: .constant(nil), presets: [])
      } else {
        FlowLayout(spacing: 6) {
          ForEach(presets) { p in
            Button { preset = p } label: {
              Chip(text: p.name, symbol: preset.id == p.id ? "checkmark" : nil, style: preset.id == p.id ? .selected : .outlined)
            }
            .buttonStyle(RowButtonStyle(radius: 12))
          }
        }
      }
      SectionHeader(title: "Apps")
      AppPicker(preset: $preset, apps: apps, height: 180)
      if sites {
        SectionHeader(title: "Websites")
        ChipField(placeholder: "example.com", values: $preset.domains, clean: siteName, draft: $site)
        ExtensionNote(pairing: pairing)
      }
    }
    .padding(12)
    .background(Theme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .padding(.bottom, 12)
  }
}
