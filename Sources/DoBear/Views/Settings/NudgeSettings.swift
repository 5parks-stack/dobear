import DoBearAI
import DoBearCore
import SwiftUI

/// Settings → Nudges, bound to `CoachProactive.shared.settings`. Rule-based: shown with AI on or off; switched off,
/// no nudge shows anywhere (coach line, For today, Coach, notifications).
struct NudgeSettingsGroup: View {
  /// The Settings pane that holds this group.
  static let pane = "General"
  @ObservedObject var proactive = CoachProactive.shared
  var body: some View {
    GroupCard {
      Text("Nudges").settingAnchor("Nudges")
      Spacer()
      DSSwitch(isOn: $proactive.settings.enabled)
    } content: {
      VStack(spacing: 0) {
        NotificationsOffBanner().padding(.top, 10)
        FormRow("Notifications") { DSSwitch(isOn: $proactive.settings.notifications) }
        FormRow("Check every", caption: "For goals, overdue tasks and full or empty days. Late, missed and overrunning blocks are checked every minute.") {
          SegmentedPills(values: [15, 30, 60], selection: $proactive.settings.frequencyMinutes) { TimeFormat.duration(minutes: $0) }
        }
        OutsideWorkSwitch()
      }
      .padding(.horizontal, 16)
      .disabled(!proactive.settings.enabled)
      .opacity(proactive.settings.enabled ? 1 : 0.5)
    }
  }
  private func hour(_ minute: Binding<Int>) -> some View {
    Picker("", selection: minute) {
      ForEach(0..<24, id: \.self) { h in
        Text(TimeFormat.hourLabel(h)).tag(h * 60)
      }
    }
    .dsMenu()
  }
}
