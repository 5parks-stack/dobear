import DoBearAI
import DoBearCore
import SwiftUI

/// Models offered per provider. LM Studio lists whatever is loaded on this Mac.
enum ProviderModels {
  struct Option: Hashable {
    let id: String?
    let name: String
  }
  static func options(_ provider: AIProviderKind) -> [Option] {
    switch provider {
    case .claudeCode:
      [
        Option(id: nil, name: "Default"),
        Option(id: "claude-opus-5-6", name: "Opus 5.6"),
        Option(id: "claude-sonnet-5-6", name: "Sonnet 5.6"),
      ]
    case .codex: [Option(id: nil, name: "Default")]
    case .lmStudio: [Option(id: nil, name: "First loaded model")]
    }
  }
  /// The Claude options, plus a model picked in an earlier version, so that choice stays visible and in use.
  static func claude(current: String?) -> [Option] {
    let list = options(.claudeCode)
    guard let current, !list.contains(where: { $0.id == current }) else { return list }
    let old = ["claude-opus-5-5": "Opus 5.5", "claude-sonnet-5-5": "Sonnet 5.5"]
    return list + [Option(id: current, name: old[current] ?? current)]
  }
  /// Claude and Codex choices are kept here until `AISettings` gains per-provider model fields
  /// LM Studio uses `AISettings.lmStudioModel`.
  static func defaultsKey(_ provider: AIProviderKind) -> String { "ai.model." + provider.rawValue }
}

extension AIProviderKind {
  var setupName: String { self == .claudeCode ? "Claude Code" : displayName }
  var setupRequirement: String {
    switch self {
    case .claudeCode: "Needs Claude Code installed and signed in."
    case .codex: "Needs Codex installed and signed in."
    case .lmStudio: "Runs on this Mac for free with LM Studio."
    }
  }
}

struct CoachSetupCard: View {
  @EnvironmentObject private var env: AppEnvironment

  var body: some View {
    Card {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          CoachMark(size: 22, mood: .for(context: .coachHeader))
          Text("Set up Coach").font(Theme.Font.heading).foregroundStyle(Theme.ink)
          Spacer()
          Button("Not now") { env.coachSetupDismissed = true }.disabled(env.checkingCoach != nil).buttonStyle(.ds(.ghost, size: .small))
        }
        if let error = env.coachSetupError {
          Text(error).font(Theme.Font.body).foregroundStyle(Theme.warn).lineLimit(1)
        }
        ForEach(AIProviderKind.allCases) { provider in
          HStack(spacing: 12) {
            ProviderMark(provider: provider, size: 22)
            VStack(alignment: .leading, spacing: 2) {
              Text(provider.setupName).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
              Text(provider.setupRequirement).font(Theme.Font.body).foregroundStyle(Theme.muted)
            }
            Spacer()
            Button(env.checkingCoach == provider ? "Checking…" : "Set up") {
              env.checkingCoach = provider
              env.coachSetupError = nil
              Task {
                defer { env.checkingCoach = nil }
                env.coachSetupError = await env.coach.setUp(provider) { change in
                  env.store.updateSettings { change(&$0.ai) }
                }
              }
            }
            .disabled(env.checkingCoach != nil)
            .buttonStyle(.ds(.secondary, size: .small))
            .accessibilityLabel("Set up \(provider.setupName)")
          }
        }
      }
    }
  }
}

extension AppEnvironment {
  func prepareCoach(_ provider: AIProviderKind) {
    store.updateSettings {
      $0.ai.provider = provider
      $0.ai.providerChosen = true
    }
  }
}

struct AISettingsPane: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State var statuses: [AIProviderKind: ProviderStatus] = [:]
  @State var privateItems = false
  @State var history = false

  var body: some View {
    let ai = store.settings.ai
    PaneTitle(title: "Coach") { DSSwitch(isOn: Binding(
      get: { store.settings.ai.enabled },
      set: { value in store.updateSettings { $0.ai.enabled = value; $0.ai.providerChosen = true } })) }
    CoachAutomationSettings()
    CoachRulesEditor().settingAnchor("Coach rules")
    if ai.needsSetup && !env.coachSetupDismissed { CoachSetupCard() }
    HStack(spacing: 12) {
      ForEach(AIProviderKind.allCases) { p in providerCard(p, selected: ai.provider == p) }
    }
    .padding(.top, -2)
    if ai.provider == .claudeCode {
      HStack(spacing: 6) {
        Text("Model").font(.system(size: 12.5)).foregroundStyle(Theme.ink2)
        Spacer(minLength: 8)
        let models = ProviderModels.claude(current: ai.claudeModel)
        SegmentedPills(values: models.map(\.id), selection: store.binding(\.ai.claudeModel)) { id in
          models.first { $0.id == id }?.name ?? "Default"
        }
      }
      .padding(.horizontal, 16).padding(.bottom, 12)
      .settingAnchor("Model")
    } else {
      ModelPicker(provider: ai.provider)
    }
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        Text("Smart Model").font(Theme.Font.uiStrong)
        SettingCaption("Coach reads more of your chat and plan before it answers. Turn it on for Claude, Codex or a large local model.")
      }
      .font(Theme.Font.body)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      DSSwitch(isOn: Binding(
        get: { ai.isSmartModel },
        set: { value in store.updateSettings { $0.ai.smartModel = value } }))
        .accessibilityLabel("Smart Model")
    }
    .settingAnchor("Smart Model")
    .padding(16)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.xl))
    sharingGroup
    historyCard
    lastRequest
    .task(id: ai.enabled ? ai.provider : nil) {
      guard ai.enabled else {
        statuses = [:]
        return
      }
      let result = await env.coach.providerStatuses()
      if !Task.isCancelled { statuses = result }
    }
    .sheet(isPresented: $history) { historySheet }
    .sheet(isPresented: $privateItems) { privateSheet }
  }

  // MARK: Providers

  private func providerCard(_ p: AIProviderKind, selected: Bool) -> some View {
    let status = statuses[p]
    let tint: Color =
      switch p {
      case .claudeCode: Color(light: 0xF6EDE8, dark: 0xD97757, darkOpacity: 0.16)
      case .codex: Theme.surface2
      case .lmStudio: Color(light: 0xEFEFFA, dark: 0x7C6BFF, darkOpacity: 0.16)
      }
    return Button {
      withAnimation(DS.animation(Theme.Motion.snappy)) { env.prepareCoach(p) }
    } label: {
      VStack(alignment: .leading, spacing: 10) {
        ProviderMark(provider: p)
          .frame(width: 40, height: 40)
          .background(tint, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        Text(p.displayName).font(Theme.Font.bodyLargeStrong).foregroundStyle(Theme.ink)
        HStack(spacing: 6) {
          Circle().fill(status == nil ? Theme.faint : (status!.available ? Theme.ok : Theme.warn)).frame(width: 7, height: 7)
          Text(status?.detail ?? (ai.enabled && selected ? "Checking…" : (p.runsOnDevice ? "On this Mac" : "Off")))
            .font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1)
        }
      }
      .padding(16)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.Radius.xl, style: .continuous)
          .strokeBorder(selected ? Theme.ink : Theme.line, lineWidth: selected ? 2 : 1)
      )
      .overlay(alignment: .topTrailing) {
        if selected {
          Image(systemName: "checkmark").font(Theme.Font.check).foregroundStyle(Theme.onInk)
            .frame(width: 20, height: 20).background(Theme.ink, in: Circle())
            .padding(14)
            .transition(.scale.combined(with: .opacity))
        }
      }
    }
    .buttonStyle(CardButtonStyle(radius: Theme.Radius.xl))
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
  private var ai: AISettings { store.settings.ai }

  // MARK: Sharing

  private var sharingGroup: some View {
    let categories = DataCategory.allCases
    let names =
      store.goals.filter { $0.isPrivate || ai.privateGoalIds.contains($0.id) }.map(\.title)
      + env.calendars.filter { ai.privateCalendarIds.contains($0.id) }.map(\.title)
      + ai.privateTags.sorted().map { "#" + $0 }
    return GroupCard {
      Text("What Coach can see").settingAnchor("What Coach can see")
    } content: {
      SettingCaption("Choose what goes with your message when you ask Coach something.")
        .padding(.horizontal, 16).padding(.vertical, 10)
      Hairline()
      Grid(horizontalSpacing: 0, verticalSpacing: 0) {
        ForEach(0..<3, id: \.self) { row in
          GridRow {
            ForEach(0..<2, id: \.self) { col in
              let category = categories[row * 2 + col]
              // Nothing lets you pick single journal entries, so the journal is all or nothing.
              let levels: [ShareLevel] = category == .journal ? [.off, .full] : ShareLevel.allCases
              let level = category == .journal && ai.sharing[category] != .full ? .off : ai.sharing[category] ?? .off
              VStack(alignment: .leading, spacing: 10) {
                Text(category.displayName).font(Theme.Font.uiStrong)
                SegmentedPills(
                  values: levels,
                  selection: Binding(
                    get: { level },
                    set: { value in store.updateSettings { $0.ai.sharing[category] = value } }),
                  stretch: true, track: Theme.surface2
                ) { level in
                  level == .basic && category == .calendar ? "Busy" : level == .full && category == .journal ? "On" : level.rawValue.capitalized
                }
                SettingCaption(Self.shares(category, level))
              }
              .padding(.horizontal, 16).padding(.vertical, 14)
              .frame(maxHeight: .infinity, alignment: .top)  // a line that wraps keeps its neighbour level
              .overlay(alignment: .trailing) { if col == 0 { Hairline(vertical: true) } }
              .overlay(alignment: .bottom) { Hairline() }
            }
          }
        }
      }
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Private").font(Theme.Font.uiStrong)
          SettingCaption("Goals, calendars and tags Coach never sees.")
        }
        Spacer(minLength: 8)
        ForEach(Array(names.prefix(5).enumerated()), id: \.offset) { _, name in Chip(text: name) }
        Button { privateItems = true } label: { Chip(text: names.isEmpty ? "Add" : "Edit", style: .dashed) }
          .buttonStyle(RowButtonStyle(radius: 12))
      }
      .padding(.horizontal, 16).padding(.vertical, 12)
      .settingAnchor("Private")
      Hairline()
      HStack(spacing: 6) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Hide titles from Coach").font(Theme.Font.uiStrong)
          SettingCaption("Sends codes such as T1 instead of names. Coach can’t read what you type while this is on.")
        }
        Spacer(minLength: 8)
        DSSwitch(isOn: Binding(
          get: { store.settings.ai.isLabelsOnly },
          set: { value in store.updateSettings { $0.ai.labelsOnly = value } }))
          .accessibilityLabel("Hide titles from Coach")
      }
      .padding(.horizontal, 16).padding(.vertical, 12)
      .settingAnchor("Hide titles from Coach")
      Hairline()
      StandingPermissions().padding(.horizontal, 16).padding(.vertical, 12)
    }
  }

  /// What the chosen level sends, in a few words.
  static func shares(_ category: DataCategory, _ level: ShareLevel) -> String {
    switch (category, level) {
    case (_, .off): "Nothing is sent."
    case (.goals, .basic): "Names, dates and pace."
    case (.goals, .full): "Names, dates, milestones and notes."
    case (.tasks, .basic): "Names, lengths and dates."
    case (.tasks, .full): "Names, lengths, dates, parts and notes."
    case (.calendar, .basic): "When you’re busy, without event names."
    case (.calendar, .full): "When you’re busy, with event names."
    case (.focusEnergy, .basic): "Total focus time and energy levels."
    case (.focusEnergy, .full): "Totals and each focus session."
    case (.appActivity, .basic): "Minutes by type of app."
    case (.appActivity, .full): "Minutes by type of app, and app names."
    case (.journal, _): "What you wrote in your journal."
    }
  }

  // MARK: Requests

  private var lastEntry: AIRequestLogEntry? { store.data.aiLog.max { $0.date < $1.date } }

  private var lastRequest: some View {
    GroupCard(radius: Theme.Radius.card) {
      Text("Last request" + (lastEntry.map { ": " + Self.skillName($0.skill) } ?? ""))
      Spacer()
      if let entry = lastEntry {
        ProviderMini(provider: entry.provider)
        Text(entry.provider.displayName + " · " + Self.when(entry.date))
          .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
      }
    } content: {
      if let entry = lastEntry {
        let lines = entry.sharedSummary
        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
          let parts = line.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
          HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(parts.count == 2 ? parts[0] : "").font(Theme.Font.body).foregroundStyle(Theme.muted).frame(width: 74, alignment: .leading)
            Text(parts.count == 2 ? parts[1] : line).font(Theme.Font.ui).foregroundStyle(Theme.ink)
          }
          .padding(.horizontal, 16).padding(.vertical, 9)
          .frame(maxWidth: .infinity, alignment: .leading)
          .overlay(alignment: .bottom) { if index < lines.count - 1 { Hairline() } }
        }
      } else {
        EmptyState(symbol: "tray", title: "Nothing sent yet", message: "Every request shows here, line by line.")
      }
    }
  }

  private var historyCard: some View {
    let entries = Array(store.data.aiLog.sorted { $0.date > $1.date }.prefix(5))
    return GroupCard(radius: Theme.Radius.card) {
      Text("History").settingAnchor("History")
      Spacer()
      if !entries.isEmpty {
        Button("All") { history = true }.buttonStyle(.ds(.ghost, size: .small))
      }
    } content: {
      if entries.isEmpty {
        EmptyState(symbol: "clock", title: "No history")
      }
      ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
        historyRow(entry).overlay(alignment: .bottom) { if index < entries.count - 1 { Hairline() } }
      }
    }
  }

  private func historyRow(_ entry: AIRequestLogEntry) -> some View {
    HStack(spacing: 10) {
      ProviderMini(provider: entry.provider)
      Text(Self.skillName(entry.skill)).font(.system(size: 12.5)).lineLimit(1).layoutPriority(1)
      Spacer(minLength: 6)
      let outcome = entry.outcome.lowercased()
      if outcome.hasPrefix("failed") {
        StatusPill(text: outcome.contains("retrying") ? "Retrying" : "Failed", tone: .warn)
          .help(entry.outcome)
      } else if !entry.outcome.isEmpty {
        let label = switch outcome {
        case "sent (retry)": "Sent on retry"
        case "sent": "Sent"
        case "cancelled": "Cancelled"
        case "ok", "success": "Success"
        default: "Details"
        }
        StatusPill(text: label, tone: .neutral)
          .help(entry.outcome)
      }
      Text(Self.when(entry.date)).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
    }
    .padding(.horizontal, 16).frame(height: 40)
  }

  static func skillName(_ raw: String) -> String {
    if raw == CoachSkill.draftManifesto.rawValue { return "Draft season letter" }
    var out = ""
    for ch in raw {
      if ch.isUppercase && !out.isEmpty { out += " " + ch.lowercased() } else { out.append(ch) }
    }
    return out.prefix(1).uppercased() + out.dropFirst()
  }
  static func when(_ date: Date) -> String {
    AppCalendar.current.isDate(date, inSameDayAs: AppClock.now)  // lint:ok label only
      ? TimeFormat.time(date)
      : TimeFormat.weekday(date)
  }

  private var historySheet: some View {
    SheetChrome(title: "Request history", width: 520, close: { history = false }) {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(store.data.aiLog.sorted { $0.date > $1.date }) { entry in
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 8) {
                ProviderMini(provider: entry.provider)
                Text(Self.skillName(entry.skill)).font(Theme.Font.uiStrong)
                Spacer()
                Text(TimeFormat.dayTime(entry.date)).font(Theme.Font.number(12, .regular))
                  .foregroundStyle(Theme.muted)
              }
              VStack(alignment: .leading, spacing: 4) {
                if !entry.outcome.isEmpty { Text(entry.outcome).foregroundStyle(Theme.muted) }
                Text(entry.sharedSummary.joined(separator: "\n")).foregroundStyle(Theme.ink2)
              }
              .font(Theme.Font.body)
              .textSelection(.enabled)
              .padding(.leading, 30)
            }
            .padding(.vertical, 10)
            .overlay(alignment: .bottom) { Hairline() }
          }
        }
      }
      .frame(height: 360)
    } footer: {
      Button("Done") { history = false }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
    }
  }

  private var privateSheet: some View {
    SheetChrome(title: "Private items", width: 460, close: { privateItems = false }) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          SettingsGroup(title: "Goals") {
            ForEach(Array(store.goals.enumerated()), id: \.element.id) { index, g in
              FormRow(g.title, divider: index < store.goals.count - 1) {
                DSSwitch(
                  isOn: Binding(
                    get: { g.isPrivate || store.settings.ai.privateGoalIds.contains(g.id) },
                    set: { value in
                      var goal = g
                      goal.isPrivate = value
                      store.upsert(goal, in: \.goals)
                      store.updateSettings {
                        if value { $0.ai.privateGoalIds.insert(g.id) } else { $0.ai.privateGoalIds.remove(g.id) }
                      }
                    }))
              }
            }
          }
          VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Tags").padding(.leading, 4)
            ChipField(
              placeholder: "Add a tag",
              values: Binding(
                get: { store.settings.ai.privateTags.sorted() },
                set: { tags in store.updateSettings { $0.ai.privateTags = Set(tags) } }))
          }
          CalendarSettings(embedded: true)
        }
      }
      .frame(height: 380)
    } footer: {
      Button("Done") { privateItems = false }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
    }
  }
}

/// Model picker for the selected provider.
struct ModelPicker: View {
  let provider: AIProviderKind
  @EnvironmentObject var store: DataStore
  @State private var open = false
  @State private var loaded: [String] = []
  @State private var custom = ""
  @State private var starting = false
  @State private var setupNote: String?
  @State private var setupFailed = false

  private var current: String? {
    provider == .lmStudio
      ? store.settings.ai.lmStudioModel : UserDefaults.standard.string(forKey: ProviderModels.defaultsKey(provider))
  }
  private var options: [ProviderModels.Option] {
    var list = ProviderModels.options(provider)
    if provider == .lmStudio { list += loaded.map { .init(id: $0, name: $0) } }
    if let current, !list.contains(where: { $0.id == current }) { list.append(.init(id: current, name: current)) }
    return list
  }
  private var currentName: String { options.first { $0.id == current }?.name ?? "Default" }

  var body: some View {
    SettingsGroup {
      FormRow("Model", divider: false) {
        Button { open = true } label: {
          HStack(spacing: 8) {
            ProviderMark(provider: provider, size: 14)
            Text(currentName)
            Image(systemName: "chevron.up.chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.muted)
          }
        }
        .buttonStyle(.ds(.secondary, size: .small))
        .popover(isPresented: $open, arrowEdge: .bottom) { list }
        .accessibilityLabel("Model for \(provider.displayName)")
      }
      if provider == .lmStudio && LMStudioProvider.canStartServer {
        FormRow("Recommended setup", divider: false) {
          HStack(spacing: 8) {
            if starting { ProgressView().controlSize(.small) }
            Button(starting ? "Starting…" : "Start Gemma 4 12B") { startRecommended() }
              .help("Start LM Studio, load Gemma 4 12B alone and select it (Smart Model off)")
              .buttonStyle(.ds(.secondary, size: .small)).disabled(starting)
          }
        }
        if let setupNote {
          Text(setupNote).font(Theme.Font.caption).foregroundStyle(setupFailed ? Theme.warn : Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .task(id: store.settings.ai.enabled ? provider : nil) {
      guard provider == .lmStudio, store.settings.ai.enabled else { return }
      loaded = (try? await LMStudioProvider(settings: store.settings.ai).models()) ?? []
    }
  }

  private var list: some View {
    VStack(alignment: .leading, spacing: 2) {
      SectionHeader(title: provider.displayName + " models").padding(.horizontal, 8).padding(.bottom, 4)
      ForEach(options, id: \.self) { option in
        Button { choose(option.id) } label: {
          HStack {
            VStack(alignment: .leading, spacing: 1) {
              Text(option.name).font(Theme.Font.ui).foregroundStyle(Theme.ink)
              if let id = option.id, id != option.name {
                Text(id).font(Theme.Font.caption).foregroundStyle(Theme.faint)
              }
            }
            Spacer()
            if option.id == current { Image(systemName: "checkmark").font(Theme.Font.check) }
          }
          .padding(.horizontal, 8).padding(.vertical, 5)
        }
        .buttonStyle(RowButtonStyle(radius: 6))
      }
      if provider == .lmStudio && loaded.isEmpty {
        Text("Load a model in LM Studio to see it here.").font(Theme.Font.body).foregroundStyle(Theme.muted)
          .padding(.horizontal, 8).padding(.vertical, 4)
      }
      if provider != .lmStudio {
        Hairline().padding(.vertical, 4)
        TextField("Model ID", text: $custom).fieldWell(height: 28)
          .onSubmit {
            let id = custom.trimmingCharacters(in: .whitespaces)
            if !id.isEmpty { choose(id) }
          }
          .padding(.horizontal, 4)
      }
    }
    .padding(8).frame(width: 260).doBearAppearance()
  }

  private func startRecommended() {
    starting = true
    setupNote = "Starting LM Studio and loading the model. This can take a minute."
    setupFailed = false
    Task {
      do {
        try await LMStudioProvider.startRecommended()
        store.updateSettings {
          $0.ai.lmStudioModel = LMStudioProvider.recommendedModel
          $0.ai.smartModel = false
        }
        loaded = (try? await LMStudioProvider(settings: store.settings.ai).models()) ?? loaded
        setupNote = "Ready: Gemma 4 12B is loaded and selected."
      } catch {
        setupNote = error.localizedDescription
        setupFailed = true
      }
      starting = false
    }
  }

  private func choose(_ id: String?) {
    if provider == .lmStudio {
      store.updateSettings { $0.ai.lmStudioModel = id }
    } else if let id {
      UserDefaults.standard.set(id, forKey: ProviderModels.defaultsKey(provider))
    } else {
      UserDefaults.standard.removeObject(forKey: ProviderModels.defaultsKey(provider))
    }
    custom = ""
    open = false
  }
}

/// 20 pt provider mark in a tinted square (history rows).
struct ProviderMini: View {
  let provider: AIProviderKind
  var body: some View {
    ProviderMark(provider: provider, size: 14)
      .frame(width: 20, height: 20)
      .background(
        provider == .claudeCode ? Color(light: 0xF6EDE8, dark: 0xD97757, darkOpacity: 0.16) : provider == .codex ? Theme.surface2 : Color(light: 0xEFEFFA, dark: 0x7C6BFF, darkOpacity: 0.16),
        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }
}

struct CoachRulesEditor: View {
  @State var expanded = false
  @EnvironmentObject var store: DataStore
  var body: some View {
    DisclosureGroup(isExpanded: $expanded) {
      TextField("One rule per line", text: Binding(
        get: { store.settings.ai.coachRules ?? "" },
        set: { rules in store.updateSettings { $0.ai.coachRules = String(rules.prefix(500)) } }
      ), axis: .vertical).lineLimit(2...6)
    } label: {
      Button("Coach rules") { expanded.toggle() }.buttonStyle(.plain)
    }.font(Theme.Font.uiMedium)
  }
}

struct CoachAutomationSettings: View {
  @EnvironmentObject var store: DataStore
  var body: some View {
    let on = store.settings.ai.enabled
    VStack(spacing: 0) {
      FormRow("Morning briefing", caption: "The first time you open DoBear on a work morning, Coach sums up your day in its chat.") {
        DSSwitch(isOn: Binding(get: { store.settings.ai.morningBriefing ?? Defaults.morningBriefing },
          set: { on in store.updateSettings { $0.ai.morningBriefing = on } }))
      }
      FormRow("Coach wording for reminders", caption: "Coach rephrases nudges on Today and Coach. Times and amounts never change.") {
        Picker("Coach wording for reminders", selection: Binding(get: { store.settings.ai.reminderWording ?? Defaults.reminderWording },
          set: { mode in store.updateSettings { $0.ai.reminderWording = mode } })) {
          ForEach(ReminderWording.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.dsMenu()
      }
    }
    .disabled(!on).opacity(on ? 1 : 0.5)
  }
}

struct StandingPermissions: View {
  @EnvironmentObject var store: DataStore
  var body: some View {
    let ai = store.settings.ai
    VStack(alignment: .leading, spacing: 12) {
      VStack(alignment: .leading, spacing: 2) {
        Text("Send without asking").font(Theme.Font.uiStrong).settingAnchor("Send without asking")
        SettingCaption("Coach normally shows you what it will send and waits for Send. Turn one on to skip that. It asks again if you change what’s shared.")
      }
      ForEach(CoachAction.allCases, id: \.self) { action in
        HStack {
          Text(action.rawValue).font(Theme.Font.uiMedium).frame(width: 135, alignment: .leading)
          Text(action.detail(ai)).font(Theme.Font.caption).foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
          Spacer()
          DSSwitch(isOn: Binding(get: { action.allowed(ai) }, set: { on in
            store.updateSettings { action.set(on, in: &$0.ai) }
          })).accessibilityLabel(action.rawValue)
        }
      }
    }.disabled(!ai.enabled).opacity(ai.enabled ? 1 : 0.5)
  }
}
