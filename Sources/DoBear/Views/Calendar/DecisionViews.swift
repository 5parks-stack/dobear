import DoBearCore
import DoBearPlanner
import SwiftUI

// MARK: - Q5 Not placed

/// "2 h not placed" with per-item actions: Outside work hours ▾ · Make room ▾ · Next week. Tasks the plan asked about
/// get the split question first (Q9).
struct NotPlacedList: View {
  let items: [NotPlaced.Item]
  var splitQuestions: Set<UUID> = []
  /// Precomputed options (snapshots and tests); nil = computed on demand from the live schedule.
  var preview: [UUID: (slots: [DateInterval], room: [NotPlaced.RoomOption])]? = nil
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var showAll = false
  private static let short = 5

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(items.count == 1 ? "1 task didn’t fit" : "\(items.count) tasks didn’t fit")
        .font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
      if showAll && items.count > Self.short {
        ScrollView { rows(items) }.frame(height: 340)
      } else {
        rows(Array(items.prefix(Self.short)))
      }
      if items.count > Self.short {
        Button(showAll ? "Show fewer" : "Show all \(items.count)") { showAll.toggle() }.buttonStyle(.ds(.ghost, size: .small))
      }
    }
  }

  private func rows(_ items: [NotPlaced.Item]) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(items) { item in
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 8) {
            Text(item.task.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(1)
            Spacer(minLength: 6)
            Text(TimeFormat.duration(minutes: item.minutes)).font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.muted)
          }
          if splitQuestions.contains(item.id) && store.task(item.id)?.splitChoice == nil {
            SplitQuestionRow(taskId: item.id)
          } else {
            actions(item)
          }
        }
        .padding(10)
        .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
      }
    }
  }

  @ViewBuilder private func actions(_ item: NotPlaced.Item) -> some View {
    HStack(spacing: 6) {
      Menu("Outside work hours") {
        let slots = preview?[item.id]?.slots ?? env.outsideHoursSlots(item.task)
        if slots.isEmpty { Text("No free evening or weekend") }
        ForEach(slots, id: \.start) { slot in
          Button(TimeFormat.day(slot.start) + " "
                 + CalendarTileTime.range(slot.start, slot.end)) { env.placeOutsideHours(item.task, at: slot) }
        }
      }
      .menuStyle(.button).buttonStyle(.ds(.secondary)).fixedSize()
      Menu("Make room") {
        let options = preview?[item.id]?.room ?? env.makeRoomOptions(item.task)
        if options.isEmpty { Text("Nothing can move") }
        ForEach(options) { option in Button(option.label) { store.propose(option.changeSet) } }
      }
      .menuStyle(.button).buttonStyle(.ds(.secondary)).fixedSize()
      Button("Next week") { env.proposeNextWeek(item.task) }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
    }
  }
}

/// Q9: "Split into 2 parts?" · Split · Don’t split · Not placed. The answer is remembered on the task.
struct SplitQuestionRow: View {
  let taskId: UUID
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    HStack(spacing: 6) {
      Text("Split into 2 parts?").font(Theme.Font.uiMedium).foregroundStyle(Theme.ink2)
      Spacer(minLength: 6)
      Button("Split") { env.answerSplit(.split, taskId: taskId) }.buttonStyle(.ds(.primary, size: .small)).fixedSize()
      Button("Don’t split") { env.answerSplit(.whole, taskId: taskId) }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      Button("Not placed") { env.answerSplit(.notPlaced, taskId: taskId) }.buttonStyle(.ds(.ghost, size: .small)).fixedSize()
    }
  }
}

/// The week view's chip: "2 h not placed", opening the list.
struct NotPlacedChip: View {
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var open = false
  var body: some View {
    let items = env.notPlacedItems
    if !items.isEmpty {
      Button { open = true } label: {
        Text(NotPlaced.totalText(items))
          .font(Theme.Font.uiMedium).foregroundStyle(Theme.warnText)
          .controlFace()
      }
      .buttonStyle(.plain).pointerStyle(.link).fixedSize()
      .popover(isPresented: $open, arrowEdge: .bottom) {
        NotPlacedList(items: items).padding(12).frame(width: 420).doBearAppearance()
      }
    }
  }
}

// MARK: - Q14 Either/or swap

/// "Or: Read chapter 3 · Swap" under a planned either/or choice.
struct ChoiceSwapRow: View {
  let proposal: ChangeSet
  let alternative: ChoiceAlternative
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    if let otherId = alternative.others.first, let other = store.task(otherId) {
      HStack(spacing: 6) {
        Text("Or: " + other.title).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1)
        Spacer(minLength: 6)
        Button("Swap") {
          let week = env.calendar.dateInterval(of: .weekOfYear, for: proposal.ops.compactMap(\.after?.start).min() ?? AppClock.now)!
          if let swapped = ChoiceSwap.swap(proposal, chosen: alternative.chosen, to: other, input: env.liveInput(week)) {
            store.propose(swapped, replacing: true)
          } else {
            env.notice = other.title + " doesn’t fit this week"
          }
        }
        .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      }
    }
  }
}

// MARK: - Q7 Daily missed-work review

struct MissedReviewSheet: View {
  /// Precomputed rows for snapshots; nil = live.
  var preview: [MissedWork.Item]? = nil
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @Environment(\.dismiss) private var dismiss
  @State private var handled: Set<UUID> = []

  var body: some View {
    let items = (preview ?? env.missedItems).filter { !handled.contains($0.id) }
    PromptCard(title: "Missed work", width: 600, inset: 28, close: close) {
      ScrollView {
        VStack(spacing: 0) {
          if items.isEmpty {
            Text("All sorted").font(Theme.Font.body).foregroundStyle(Theme.muted).padding(.vertical, 20)
          }
          ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            row(item).padding(.vertical, 10)
              .overlay(alignment: .bottom) { if index < items.count - 1 { Hairline() } }
          }
        }
      }
      .frame(height: 320)
      // An always-shown scroll bar would push the rows out of line with Done; the cut-off row shows there is more.
      .scrollIndicators(.never)
    } footer: {
      if items.count > 1 {
        // The day isn't marked as reviewed: whatever Replan leaves, or a discarded plan, comes back to this list.
        Button("Replan all \(items.count)") {
          dismiss()
          env.replan()
        }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          .help("Finds new times for everything, most urgent first. You check the plan before it’s kept.")
      }
      Button("Done") { close() }.buttonStyle(.ds(.primary, size: .small)).keyboardShortcut(.defaultAction)
    }
  }

  private func row(_ item: MissedWork.Item) -> some View {
    let b = item.block
    return VStack(alignment: .leading, spacing: 6) {
      HStack {
        VStack(alignment: .leading, spacing: 2) {
          Text(b.title).font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
          Text(TimeFormat.day(b.start) + " "
               + CalendarTileTime.range(b.start, b.end) + " · " + TimeFormat.duration(minutes: b.minutes))
            .font(Theme.Font.number(11, .regular)).foregroundStyle(Theme.muted)
        }
        Spacer()
      }
      HStack(spacing: 6) {
        Spacer(minLength: 0)
        // Not next to a suggestion that is tomorrow already.
        if let slot = item.tomorrow, item.suggested.map({ !env.calendar.isDate($0.start, inSameDayAs: slot.start) }) ?? true {
          Button("Tomorrow") { env.moveMissed(b, to: slot, reason: "Missed work · tomorrow"); handled.insert(b.id) }
            .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
        }
        Button("Take off calendar") { env.parkMissed(b); handled.insert(b.id) }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          .help(b.taskId == nil ? "Removes this time. The goal stays as it is." : "The task stays in your list to book later.")
        Button("Done already") { Actions.setDone(true, block: b, env: env); handled.insert(b.id) }
          .buttonStyle(.ds(.ghost, size: .small)).fixedSize()
        if let slot = item.suggested {
          Button("Move to " + TimeFormat.dayTime(slot.start)) {
            env.moveMissed(b, to: slot, reason: "Missed work moved"); handled.insert(b.id)
          }.buttonStyle(.ds(.primary, size: .small)).fixedSize()
        }
      }
    }
  }

  private func close() {
    if preview == nil { env.finishMissedReview() }
    dismiss()
  }
}

// MARK: - Q2 Goal block without a task

/// "What will you work on?" for a goal block with no task: one of the goal's next tasks, a new one, or Skip.
struct GoalBlockTaskPrompt: View {
  let blockID: UUID
  var panel = true
  var close: () -> Void = {}
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  @State private var title = ""

  var body: some View {
    if let block = store.block(blockID), GoalBlockPrompt.needsTask(block) {
      let goal = store.goal(block.goalId)
      let choices = GoalBlockPrompt.choices(for: block, tasks: store.tasks, milestones: store.milestones, blocks: store.blocks, now: AppClock.now)
      PromptCard(title: "Time for " + (goal?.title ?? block.title), width: 420, close: close, inline: !panel) {
        Text("What will you work on?").font(Theme.Font.uiStrong).foregroundStyle(Theme.ink)
        // Rows, not a menu: a menu doesn't open from a card that floats above another app.
        if !choices.isEmpty {
          VStack(spacing: 2) {
            ForEach(choices.prefix(4)) { t in
              Button { env.linkGoalBlock(block, to: t); close() } label: {
                HStack(spacing: 10) {
                  Text(t.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
                  Spacer(minLength: 8)
                  Text(TimeFormat.duration(minutes: t.estimateMinutes)).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted)
                }
                .padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
              }
              .buttonStyle(RowButtonStyle(radius: 6)).help(t.title)
            }
          }
        }
        TextField(choices.isEmpty ? "New task" : "Something else", text: $title).textFieldStyle(.plain).font(Theme.Font.ui)
          .padding(.horizontal, 8).frame(height: 28)
          .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
          .onSubmit(add)
      } footer: {
        Button("Skip") { env.skipGoalBlockPrompt(block); close() }.buttonStyle(.ds(.ghost, size: .small))
        Button("Add", action: add).buttonStyle(.ds(.primary, size: .small))
          .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }
  }

  private func add() {
    guard let block = store.block(blockID), !title.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    env.createTaskForGoalBlock(block, title: title)
    title = ""
    close()
  }
}

// MARK: - Q19 Goal at risk

/// "3 h short before Friday" with Add hours · Trim · Move a flexible date · Borrow from another goal, each opening a
/// reviewable plan.
struct GoalRecoveryOptions: View {
  let goal: Goal
  /// Precomputed for snapshots; nil = live.
  var preview: (shortfall: GoalRecovery.Shortfall, options: [GoalRecovery.Proposal])? = nil
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore

  var body: some View {
    if let (short, options) = preview ?? env.recovery(goal) {
      VStack(alignment: .leading, spacing: 8) {
        Text(short.text).font(Theme.Font.uiStrong).foregroundStyle(Theme.warnText)
        ForEach(options, id: \.option) { p in
          HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
              Text(p.option.label).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
              Text(p.summary).font(Theme.Font.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            Button("Review") { store.propose(p.changeSet) }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          }
        }
      }
    }
  }
}
