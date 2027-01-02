import DoBearCore
import DoBearPlanner
import SwiftUI

/// Next block today, with a countdown and Start focus.
struct UpNextCard: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let now = AppClock.now
    if let upNext = env.upNext {
      let next = upNext.block, live = upNext.live
      let g = Theme.goal(store.goal(next.goalId)?.colorIndex ?? 7)
      let mins = max(0, Int(next.start.timeIntervalSince(now) / 60))
      Card(padding: 11) {
        VStack(alignment: .leading, spacing: 12) {
          HStack(spacing: 6) {
            SectionHeader(title: upNext.title)
            Spacer()
            Text(live ? upNext.when : "in " + TimeFormat.duration(minutes: mins))
              .font(Theme.Font.number(11.5, .semibold)).foregroundStyle(live ? Theme.okText : Theme.ink2)
          }
          HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2, style: .continuous).fill(g.solid).frame(width: 3, height: 32)
            VStack(alignment: .leading, spacing: 2) {
              Text(next.title).font(Theme.Font.heading).lineLimit(2)
              Text(CalendarTileTime.range(next.start, next.end)).font(Theme.Font.number(11.5, .regular)).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 4)
            Button {
              startFocus(next)
            } label: {
              Label("Focus", systemImage: "play.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.ds(.secondary, size: .small))
          }
        }
      }
      .contentShape(Rectangle()).onTapGesture { NoteLinks.open(.block(next.id), env: env) }
      .focusOrigin(FocusOriginKey.upNext(next.id))
      .contextMenu { Button("Start focus") { startFocus(next) } }
    }
  }

  private func startFocus(_ block: Block) {
    FocusLaunchSource.record(key: FocusOriginKey.upNext(block.id), blockId: block.id, taskId: block.taskId)
    env.startFocus(block: block)
  }
}

/// One chip per goal: on track / behind.
struct TrajectoryChips: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @Environment(\.inspectorEmbedded) private var embedded
  var body: some View {
    let goals = store.goals.filter { $0.seasonId == env.displayedSeason?.id && !$0.isSupportArea }
    if !goals.isEmpty {
      Card(padding: 11) {
        VStack(alignment: .leading, spacing: 5) {
          if !embedded { SectionHeader(title: "Goal progress") }
          ForEach(goals) { goal in
            let p = GoalProgress(goal: goal, env: env)
            HStack(spacing: 8) {
              GoalDot(goal: goal)
              Text(goal.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink2).lineLimit(1)
              Spacer(minLength: 4)
              StatusPill(text: p.label, tone: p.tone)
            }.contentShape(Rectangle()).onTapGesture { Workspace.shared.detail = .goal(goal.id) }
          }
        }
      }
    }
  }
}

/// AI on: a coach recommendation with evidence and Apply / Chat. AI off: a rule-based insight.
struct RecommendationCard: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    let goals = store.goals.filter { $0.seasonId == env.displayedSeason?.id && !$0.isSupportArea }
    if let (goal, pace) = Trajectory.needingReview(goals.map { ($0, env.trajectory($0)) }) {
      Card(padding: 12) {
        VStack(alignment: .leading, spacing: 6) {
          Text(goal.title + " " + pace.sentence)
            .font(Theme.Font.uiStrong).fixedSize(horizontal: false, vertical: true)
          // Q19: the full shortfall and four reviewable ways to close it.
          GoalRecoveryOptions(goal: goal)
          Button("Plan week") { env.planWeek() }.buttonStyle(.ds(.secondary, size: .small))
        }
      }
    }
  }
}

/// Today's one-line goal strip: how the goals are doing, a dot per goal and the pinned-milestone count.
/// Clicking it opens the full list and pinned milestones in a popover.
struct TodayGoalsStrip: View {
  @EnvironmentObject var store: DataStore
  @EnvironmentObject var env: AppEnvironment
  @State private var open = false
  static let height: CGFloat = 44
  var body: some View {
    let goals = store.goals.filter { $0.seasonId == env.displayedSeason?.id && !$0.isSupportArea }
    let pinned = PinnedMilestonesCard.items(store).count
    if !goals.isEmpty || pinned > 0 {
      let tones = goals.map { GoalProgress(goal: $0, env: env).tone }
      let off = GoalMetrics.behind(goals, env: env)
      Button { open = true } label: {
        Card(padding: 0) {
          // Drop the goal dots, then the pill, before anything spills out of the side column.
          ViewThatFits(in: .horizontal) {
            row(goals, tones, off: off, pinned: pinned, icons: true, pill: true)
            row(goals, tones, off: off, pinned: pinned, icons: false, pill: true)
            row(goals, tones, off: off, pinned: pinned, icons: false, pill: false)
          }
          .padding(.leading, 18).padding(.trailing, 14).frame(height: Self.height)
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).pointerStyle(.link)
      .accessibilityLabel("Goal progress: \(GoalMetrics.summary(goals, env: env))\(pinned > 0 ? ", \(pinned) pinned milestones" : "")")
      .popover(isPresented: $open, arrowEdge: .leading) {
        VStack(alignment: .leading, spacing: 10) {
          TrajectoryChips()
          PinnedMilestonesCard()
        }
        .frame(width: 320).padding(8)
      }
    }
  }

  private func row(_ goals: [Goal], _ tones: [Tone], off: Int, pinned: Int, icons: Bool, pill: Bool) -> some View {
    HStack(spacing: 8) {
      Text("Goal progress").font(Theme.Font.uiStrong).foregroundStyle(Theme.ink).lineLimit(1).fixedSize()
      if pill, !goals.isEmpty {
        StatusPill(text: GoalMetrics.summary(goals, env: env), tone: off == 0 ? (tones.contains(.ok) ? .ok : .neutral) : tones.contains(.bad) ? .bad : .warn)
      }
      Spacer(minLength: 4)
      if icons {
        HStack(spacing: 3) {
          ForEach(goals) { goal in
            GoalDot(goal: goal).help(goal.title)
          }
        }
      } else if !pill, !goals.isEmpty {
        Circle().fill(off == 0 ? Theme.ok : tones.contains(.bad) ? Theme.bad : Theme.warn).frame(width: 7, height: 7)
      }
      if pinned > 0 {
        Label("\(pinned)", systemImage: "pin.fill").font(Theme.Font.number(12, .medium)).foregroundStyle(Theme.muted)
          .labelStyle(.titleAndIcon).fixedSize()
      }
      Image(systemName: "chevron.down").font(Theme.Font.chevron).foregroundStyle(Theme.faint)
    }
  }
}
