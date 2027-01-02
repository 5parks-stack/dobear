import DoBearCore
import SwiftUI

// Partly done: a task with `progress` (0–1) that is still open. Distinct from done (filled tick) and waiting
// (hourglass chip): an open ring filled to the share, with the percent beside it.

/// Check ring that shows partial progress as a filled arc. Clicking it completes the task, like `BlockCheck`.
struct PartialCheck: View {
  let progress: Double
  var color: Color = Theme.muted
  var size: CGFloat = 15
  let action: () -> Void
  @State private var hovering = false
  var body: some View {
    Button(action: action) {
      ZStack {
        Circle().strokeBorder(color.opacity(0.45), lineWidth: 1.5)
        Circle().trim(from: 0, to: progress).rotation(.degrees(-90))
          .stroke(color, style: StrokeStyle(lineWidth: 2, lineCap: .butt))
          .padding(1)
        Circle().trim(from: 0, to: progress).rotation(.degrees(-90))
          .fill(color.opacity(0.22)).padding(3)
        if hovering { Image(systemName: "checkmark").font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(color) }
      }
      .frame(width: size, height: size)
      .progressMotion(progress, duration: 0.12)
      .frame(width: size + 8, height: size + 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help("Partly done · \(PartlyDone.percent(progress))")
    .accessibilityLabel("Partly done, \(PartlyDone.percent(progress)). Complete")
  }
}

/// "50%" label next to a partly done task's title.
struct PartialBadge: View {
  let progress: Double
  var body: some View {
    HStack(spacing: 3) {
      Image(systemName: "circle.lefthalf.filled").font(.system(size: 9, weight: .semibold))
      Text(PartlyDone.percent(progress)).font(Theme.Font.number(11, .semibold))
    }
    .foregroundStyle(Theme.ink2)
  }
}

enum PartlyDone {
  static let quick: [Double] = [0.25, 0.5, 0.75]
  static func percent(_ p: Double) -> String { Percent.text(p) }
}

/// "Partly done…" submenu: 25 / 50 / 75 %, a custom value, and clear.
struct PartlyDoneMenu: View {
  let task: TaskItem
  @Binding var custom: Bool
  @EnvironmentObject var store: DataStore
  var body: some View {
    if TaskParts.allocatedMinutes(task) == nil {
      progressMenu
    }
  }

  private var progressMenu: some View {
    Menu("Partly done…") {
      ForEach(PartlyDone.quick, id: \.self) { p in
        Button(PartlyDone.percent(p)) { TaskFlow.setProgress(p, task: task, store: store) }
      }
      Button("Custom…") { custom = true }
      if TaskRules.isPartlyDone(task) {
        Divider()
        Button("Clear progress") { TaskFlow.setProgress(nil, task: task, store: store) }
      }
    }
  }
}

/// Slider plus percent field, in the custom-value popover.
struct ProgressEditor: View {
  let task: TaskItem
  @EnvironmentObject var store: DataStore
  @State private var value: Double = 50
  /// The saved percentage the field started from.
  @State private var shown: Double = 50
  var body: some View {
    let current = TaskRules.isPartlyDone(task) ? (TaskRules.clampProgress(task.progress) ?? 0) : 0
    HStack(spacing: 10) {
      Text("Progress").font(Theme.Font.captionStrong).foregroundStyle(Theme.muted).frame(width: 56, alignment: .leading)
      Slider(value: $value, in: 0...99, step: 1) { editing in if !editing { commit() } }
        .controlSize(.small).frame(minWidth: 120)
      TextField("", value: $value, format: .number.precision(.fractionLength(0)))
        .frame(width: 36).multilineTextAlignment(.trailing).fieldWell()
        .onSubmit(commit)
      Text("%").font(Theme.Font.body).foregroundStyle(Theme.muted)
      Text(TimeFormat.duration(minutes: TaskRules.remainingMinutes(task)) + " left")
        .font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.faint).fixedSize()
    }
    .onAppear { value = current * 100; shown = value }
    // Typed, then the popover closed without Return. Left alone, it must not undo a tick or a change made elsewhere.
    .onDisappear { if value.rounded() != shown.rounded(), store.linkedTask(task.id) != nil { commit() } }
    .onChange(of: current) { value = current * 100; shown = value }
  }
  private func commit() {
    let v = min(99, max(0, value.rounded()))
    value = v
    shown = v
    TaskFlow.setProgress(v > 0 ? v / 100 : nil, task: task, store: store)
  }
}

/// Popover body for "Custom…".
struct ProgressPopover: View {
  let task: TaskItem
  var body: some View {
    ProgressEditor(task: task).padding(12).frame(width: 340).doBearAppearance()
  }
}
