import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI

struct MenuBarView: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @ObservedObject var engine = AppEnvironment.shared.engine
  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { _ in
      VStack(alignment: .leading, spacing: 12) {
        BrandHeader("DoBear")
        Text(engine.session != nil ? (engine.phaseLabel ?? "In focus") : env.upNext?.title ?? "Up next").font(Theme.Font.caption).foregroundStyle(
          engine.phase?.isBreak == true ? Theme.breakRing : Theme.muted)
        Text(engine.session.map { env.store.liveTitle(taskId: $0.taskId, fallback: $0.title) } ?? env.nextBlock?.title ?? "Nothing scheduled").font(
          Theme.Font.heading)
        if engine.session != nil {
          HStack {
            Text(engine.clockText).font(.title.monospacedDigit())
            Spacer()
            if engine.phase != nil {
              Button { engine.restartRound() } label: { Label("Restart round", systemImage: "arrow.counterclockwise") }
            }
            Button(engine.isPaused ? "Resume" : "Pause") {
              engine.isPaused ? engine.resume() : engine.pause()
            }
          }
        } else {
          if let next = env.upNext { Text(next.when.prefix(1).capitalized + next.when.dropFirst()).monospacedDigit() }
          HStack {
            Button("Start focus") { env.startFocus(block: env.nextBlock) }.buttonStyle(.ds(.primary))
            if let block = env.nextBlock, block.start <= AppClock.now {
              Button("Done") { Actions.setDone(true, block: block, env: env) }
            }
          }
        }
        Divider()
        LabeledContent(
          "Top Thing",
          value: store.tasks.first { $0.topThingDay.map(TopThingLogic.today(env).includes) == true }?.title
            ?? "Unassigned")
        let load = DayLoad(day: env.todayWorkDay, env: env)
        LabeledContent("Free time today", value: load.isDayOff ? "Day off" : TimeFormat.duration(minutes: load.free))
        Divider()
        HStack {
          Button("Quick capture") { env.panels.capture() }
          Spacer()
          Button("Open DoBear") { env.openMain() }
        }
      }.font(Theme.Font.ui).foregroundStyle(Theme.ink).buttonStyle(.ds(.secondary))
        .padding(16).frame(width: 360).background(Theme.surface)
    }
  }
}
struct MenuBarLabel: View {
  @ObservedObject var engine = AppEnvironment.shared.engine
  static let bear: NSImage = {
    let renderer = ImageRenderer(content: BearMark(mood: .focused, size: 18, tile: true))
    renderer.scale = 2
    let image = renderer.nsImage ?? NSImage(size: NSSize(width: 18, height: 18))
    image.accessibilityDescription = "Focusing"
    return image
  }()
  var body: some View {
    if engine.session != nil {
      // The menu bar shows only images and text, so the bear is a picture here.
      HStack(spacing: 5) {
        Image(nsImage: Self.bear)
        Text(
          (engine.phase?.isBreak == true ? "Break " : engine.phaseLabel.map { $0 + " · " } ?? "")
            + TimeFormat.duration(minutes: Int(ceil((engine.phase == nil ? engine.remaining : engine.phaseRemaining) / 60)))
        ).monospacedDigit()
      }
    } else {
      BearMark(mood: .alert, size: 18, tile: true).accessibilityLabel("DoBear")
    }
  }
}
