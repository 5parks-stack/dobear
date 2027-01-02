import DoBearCore
import SwiftUI
import DoBearFocus

struct FocusSettings: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State var draft: BlockPreset?
  var body: some View {
    let focus = store.settings.focus
    PaneTitle("Focus & blocking")
    SettingsGroup(title: "Block lists") {
      if focus.presets.isEmpty {
        EmptyState(symbol: "hand.raised", title: "No block lists yet", message: "Choose apps and sites to block.")
      }
      ForEach(Array(focus.presets.enumerated()), id: \.element.id) { index, p in
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 1) {
            Text(p.name).font(Theme.Font.uiMedium)
            HStack(spacing: 6) {
              Text("\(p.apps.count) app\(p.apps.count == 1 ? "" : "s"), \(p.domains.count) site\(p.domains.count == 1 ? "" : "s")").font(Theme.Font.caption).foregroundStyle(Theme.muted)
              BlockIconStrip(apps: p.apps, sites: p.domains.count)
            }
          }
          Spacer()
          Button("Edit") { draft = p }.buttonStyle(.ds(.ghost, size: .small))
          IconButton("trash", label: "Remove \(p.name)", size: 24) {
            store.updateSettings { $0.focus.presets.removeAll { $0.id == p.id } }
          }
        }
        .frame(minHeight: 48)
        .overlay(alignment: .bottom) { if index < focus.presets.count - 1 { Hairline() } }
      }
    }
    Button {
      draft = BlockPreset(name: "")
    } label: {
      Label("New block list", systemImage: "plus")
    }
    .buttonStyle(.ds(.secondary))
    BrowserSettings(pairing: env.engine.bridge.pairing)
    SettingsGroup(title: "Defaults") {
      FormRow("Blocking") {
        SegmentedPills(values: BlockingMode.allCases, selection: store.binding(\.focus.defaultBlocking)) {
          $0.rawValue.capitalized
        }
      }
      FormRow("Sound") {
        SegmentedPills(values: FocusSound.allCases, selection: store.binding(\.focus.defaultSound)) { $0.label }
      }
      FormRow("When a task starts", caption: "Focus is optional. Tasks count when you tick them off, with or without it.") {
        SegmentedPills(values: FocusPreferences.TaskStart.allCases, selection: Binding(
          get: { focus.atTaskStart }, set: { choice in store.updateSettings { $0.focus.taskStart = choice } })) {
          switch $0 { case .card: "Small card"; case .focus: "Open focus"; case .nothing: "Nothing" }
        }
      }
      FormRow("Floating timer") { DSSwitch(isOn: store.binding(\.focus.showFloatingWidget)) }
      FormRow("Desktop bear") {
        DSSwitch(isOn: Binding(get: { focus.showsBear }, set: { on in store.updateSettings { $0.focus.desktopBear = on } }))
      }
      if focus.showsBear {
        FormRow("Bear size") {
          SegmentedPills(values: FocusPreferences.BearSize.allCases, selection: Binding(
            get: { focus.bearSize ?? .medium }, set: { size in store.updateSettings { $0.focus.bearSize = size } })) { $0.rawValue.capitalized }
        }
        FormRow("Fold timer into bear") {
          DSSwitch(isOn: Binding(get: { focus.bearTakesTimer }, set: { on in store.updateSettings { $0.focus.bearHoldsTimer = on } }))
        }
      }
      NotificationsOffBanner().padding(.vertical, 6)
      FormRow("Remind me before a block", divider: false) {
        ValueStepper(
          text: focus.blockReminderLeadSeconds == 0 ? "Off" : "\(focus.blockReminderLeadSeconds / 60) min",
          atMin: focus.blockReminderLeadSeconds <= 0, atMax: focus.blockReminderLeadSeconds >= 1800,
          decrement: { store.updateSettings { $0.focus.blockReminderLeadSeconds = max(0, $0.focus.blockReminderLeadSeconds - 60) } },
          increment: { store.updateSettings { $0.focus.blockReminderLeadSeconds = min(1800, $0.focus.blockReminderLeadSeconds + 60) } })
      }
    }
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(title: "On-plan apps").padding(.leading, 4)
      ChipField(placeholder: "Add an app", values: store.binding(\.focus.onPlanApps), label: AppIcons.name)
    }
    VStack(alignment: .leading, spacing: 8) {
      SectionHeader(title: "Private apps").padding(.leading, 4)
      ChipField(placeholder: "Add an app", values: store.binding(\.focus.privateApps), label: AppIcons.name)
    }
    .sheet(item: $draft) { PresetEditor(preset: $0) }
  }
}

/// Chips with remove buttons and an inline add field.
struct ChipField: View {
  var placeholder = "Add"
  @Binding var values: [String]
  /// What a chip shows for its stored value.
  var label: (String) -> String = { $0 }
  /// Tidies a typed value. nil leaves it in the field to be corrected.
  var clean: (String) -> String? = { $0 }
  /// The text in the add field, for a sheet whose Save takes it too.
  var draft: Binding<String>? = nil
  @State private var entry = ""
  private var typing: Binding<String> { draft ?? $entry }
  /// `values` with what was typed, or nil when it needs correcting first.
  static func adding(_ typed: String, to values: [String], clean: (String) -> String?) -> [String]? {
    let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !typed.isEmpty else { return values }
    guard let value = clean(typed) else { return nil }
    return value.isEmpty || values.contains(value) ? values : values + [value]
  }
  var body: some View {
    FlowLayout(spacing: 6) {
      ForEach(values, id: \.self) { value in
        HStack(spacing: 4) {
          Text(label(value)).font(Theme.Font.bodyMedium).foregroundStyle(Theme.ink2)
          Button {
            withAnimation(DS.animation(Theme.Motion.list)) { values.removeAll { $0 == value } }
          } label: {
            Image(systemName: "xmark").font(Theme.Font.inlineClose).foregroundStyle(Theme.muted)
              .frame(width: 20, height: 20).contentShape(Rectangle())
          }
          .buttonStyle(IconButtonStyle(radius: 7)).accessibilityLabel("Remove \(label(value))")
        }
        .padding(.leading, 10).padding(.trailing, 2).frame(height: 24)
        .background(Theme.surface2, in: Capsule())
      }
      TextField(placeholder, text: typing)
        .textFieldStyle(.plain).font(Theme.Font.body)
        .frame(width: 120, height: 24)
        .padding(.horizontal, 8)
        .overlay(Capsule().strokeBorder(Theme.line2, style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .onSubmit {
          guard let all = Self.adding(typing.wrappedValue, to: values, clean: clean) else { return }
          if all != values { withAnimation(DS.animation(Theme.Motion.list)) { values = all } }
          typing.wrappedValue = ""
        }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .surface(radius: Theme.Radius.xl)
  }
}

struct PresetEditor: View {
  @State var preset: BlockPreset
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @Environment(\.dismiss) var dismiss
  @State var apps: [InstalledApp]?
  @State private var site = ""
  var body: some View {
    SheetChrome(title: preset.name.isEmpty ? "New block list" : preset.name, width: 520, close: { dismiss() }, draft: true) {
      VStack(alignment: .leading, spacing: 14) {
        TextField("Name", text: $preset.name).fieldWell(height: 32)
        VStack(alignment: .leading, spacing: 8) {
          SectionHeader(title: "Apps")
          AppPicker(preset: $preset, apps: apps, height: 220)
        }
        VStack(alignment: .leading, spacing: 8) {
          SectionHeader(title: "Websites")
          ChipField(placeholder: "example.com", values: $preset.domains, clean: siteName, draft: $site)
          ExtensionNote(pairing: env.engine.bridge.pairing)
        }
      }
    } footer: {
      Button("Cancel") { dismiss() }.buttonStyle(.ds(.secondary))
      Button("Save") {
        if let all = ChipField.adding(site, to: preset.domains, clean: siteName) { preset.domains = all }
        store.updateSettings { s in
          if let i = s.focus.presets.firstIndex(where: { $0.id == preset.id }) {
            s.focus.presets[i] = preset
          } else {
            s.focus.presets.append(preset)
          }
        }
        dismiss()
      }
      .buttonStyle(.ds(.primary))
      .keyboardShortcut(.defaultAction)
      .disabled(preset.name.trimmingCharacters(in: .whitespaces).isEmpty)
    }
    .task { apps = await AppCatalog.load() }
  }
}

private struct BrowserSettings: View {
  @ObservedObject var pairing: BrowserPairing

  var body: some View {
    BrowserPairingSection(paired: pairing.paired, code: pairing.code, failed: pairing.failed,
                          begin: pairing.begin, cancel: pairing.cancel, unpair: pairing.unpair)
  }
}

struct BrowserPairingSection: View {
  let paired: Bool
  let code: String?
  var failed = false
  var begin: () -> Void
  var cancel: () -> Void
  var unpair: () -> Void

  var body: some View {
    SettingsGroup(title: "Browser extension") {
      HStack(spacing: 10) {
        Image(systemName: "puzzlepiece.extension").foregroundStyle(Theme.ink2)
        Text("DoBear Blocker").font(Theme.Font.uiMedium)
        Spacer()
        if let code {
          Text(code).font(.system(size: 15, weight: .semibold, design: .monospaced))
            .textSelection(.enabled).privacySensitive()
          Button("Cancel", action: cancel).buttonStyle(.ds(.ghost, size: .small))
        } else {
          Text(paired ? "Paired" : "Not paired").font(Theme.Font.body).foregroundStyle(Theme.ink2)
          if paired {
            Button("Unpair", action: unpair).buttonStyle(.ds(.secondary, size: .small))
          } else {
            Button("Pair browser", action: begin).buttonStyle(.ds(.primary, size: .small))
          }
        }
      }.frame(minHeight: 48)
      if failed {
        Text("Couldn’t save the change. Try again.").padding(.bottom, 10)
      }
    }
  }
}
