import DoBearCore
import SwiftUI

/// "Remind me when": which event brings an if–then plan back (a missed block, an overrun, or only when you look).
/// Shared by season setup and the goal editor so plans made in either place behave the same.
struct IfThenTriggerPicker: View {
  @Binding var trigger: ObstacleTrigger?
  var body: some View {
    HStack(spacing: 8) {
      Text("Remind me when").foregroundStyle(Theme.muted).accessibilityHidden(true)
      Picker("Remind me when", selection: Binding(get: { trigger ?? .manual }, set: { trigger = $0 })) {
        ForEach(ObstacleTrigger.allCases, id: \.self) { Text($0.rawValue).tag($0) }
      }
      .accessibilityLabel("Remind me when")
      .dsMenu()
    }
  }
}

/// One if–then plan in the goal editor: "If … then …", when to remind, and remove.
struct IfThenRow: View {
  @Binding var obstacle: GoalObstacle
  var remove: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 6) {
        Text("If").foregroundStyle(Theme.muted)
        TextField("I skip a morning", text: $obstacle.obstacle, axis: .vertical).lineLimit(1...3).fieldWell()
        Text("then").foregroundStyle(Theme.muted)
        TextField("I do 30 min after lunch", text: $obstacle.plan, axis: .vertical).lineLimit(1...3).fieldWell()
        IconButton("xmark", label: "Remove", size: 22, action: remove)
      }
      IfThenTriggerPicker(trigger: $obstacle.trigger)
    }
    .font(Theme.Font.ui)
  }
}

extension GoalObstacle {
  /// New plans default to the missed-block reminder, the trigger most plans are written for.
  static func newPlan() -> GoalObstacle {
    var o = GoalObstacle()
    o.trigger = .missedBlock
    return o
  }
}
