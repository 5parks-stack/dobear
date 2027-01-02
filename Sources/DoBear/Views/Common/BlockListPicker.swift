import DoBearCore
import SwiftUI

/// One block-list picker for every place that uses a block list (task blocking, protected windows, focus start).
/// Its last item, "New block list…", opens Settings → Focus & blocking, so no screen dead-ends with
/// "add a block list in Settings". With no lists yet it is just that button.
struct BlockListPicker: View {
  let label: String
  @Binding var selection: UUID?
  var presets: [BlockPreset]
  var offLabel = "Off"
  var labelsHidden = true
  /// A set width, for where it stacks with another field.
  var width: CGFloat? = nil
  /// On a floating card, where a menu can open out of sight (`CardMenu`).
  var onCard = false
  @Environment(\.openSettings) private var openSettings

  /// The settings pane that owns block lists.
  static let pane = "Focus & blocking"
  /// Tag of the "New block list…" item; never stored.
  private static let newTag = UUID(uuidString: "00000000-0000-0000-0000-00000000B10C")!

  var body: some View {
    if presets.isEmpty {
      Button("New block list…", action: openBlockLists)
        .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
        .accessibilityLabel("\(label): new block list")
    } else if onCard {
      CardMenu(choices: [.pick(offLabel, on: chosen == nil) { selection = nil }]
        + presets.map { preset in .pick(preset.name.menuTitle(26), on: chosen?.id == preset.id) { selection = preset.id } }
        + [.divider, .pick("New block list…", act: openBlockLists)]) {
        Text(chosen?.name.menuTitle(26) ?? offLabel) + Text("  ") + Text(Image(systemName: "chevron.down")).font(Theme.Font.chevron)
      }
      .accessibilityLabel(label).accessibilityValue(chosen?.name ?? offLabel)
    } else {
      let picker = Picker(label, selection: Binding(
        get: { presets.contains { $0.id == selection } ? selection : nil },
        set: { id in
          if id == Self.newTag { openBlockLists() } else { selection = id }
        }
      )) {
        Text(offLabel).tag(UUID?.none)
        ForEach(presets) { preset in Text(preset.name.menuTitle(26)).help(preset.name).tag(Optional(preset.id)) }
        Divider()
        Text("New block list…").tag(Optional(Self.newTag))
      }
      .accessibilityLabel(label)
      HStack(spacing: 8) {
        if !labelsHidden { Text(label).accessibilityHidden(true) }
        picker.dsMenu(width: width)
      }
    }
  }

  private var chosen: BlockPreset? { presets.first { $0.id == selection } }

  private func openBlockLists() {
    SettingsRouter.pending = Self.pane
    openSettings()
    // A Settings window that is already open picks the pane up from the notification.
    SettingsRouter.open(Self.pane)
  }
}
