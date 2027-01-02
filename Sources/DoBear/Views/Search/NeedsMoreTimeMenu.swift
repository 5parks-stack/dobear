import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

// Round 2 "Needs more time", shown as one "Add time" menu button on the details pages (task inspector, task detail,
// block details). Not in any right-click menu.

/// "Add time ▾": 15m / 30m / 1h / 2h / Custom…; books the extra block.
struct AddTimeMenu: View {
  let task: TaskItem
  var title = "Add time"
  /// On a floating card: draws the ▾ after the title and opens a `CardMenu`.
  var arrow = false
  /// At the end of a block: that block is recorded as partly done first, so it isn't replanned on top of the new time.
  var endedBlockID: UUID? = nil
  var onBooked: () -> Void = {}
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    if NeedsMoreTime.applies(to: task) {
      if arrow {
        CardMenu(choices: AddTimeItems(task: task, endedBlockID: endedBlockID, onBooked: onBooked).choices(env)) {
          Text(title) + Text("  ") + Text(Image(systemName: "chevron.down")).font(Theme.Font.chevron)
        }
        .fixedSize().accessibilityLabel(title)
      } else {
        Menu { AddTimeItems(task: task, endedBlockID: endedBlockID, onBooked: onBooked) } label: { Text(title) }
          .menuStyle(.button).buttonStyle(.ds(.secondary, size: .small)).fixedSize()
          .accessibilityLabel(title)
      }
    }
  }
}

/// The choices themselves, for `AddTimeMenu` and the "Book more time later" part of `KeepGoingButton`.
struct AddTimeItems: View {
  let task: TaskItem
  var endedBlockID: UUID? = nil
  var onBooked: () -> Void = {}
  var onFailed: (String) -> Void = { _ in }
  @EnvironmentObject var env: AppEnvironment
  var body: some View {
    ForEach(NeedsMoreTime.presets, id: \.self) { m in
      Button(TimeFormat.duration(minutes: m)) { book(m, env) }
    }
    Divider()
    Button("Custom…") { custom(env) }
  }

  @MainActor func choices(_ env: AppEnvironment) -> [CardChoice] {
    NeedsMoreTime.presets.map { m in .pick(TimeFormat.duration(minutes: m)) { book(m, env) } }
      + [.pick("Custom…") { custom(env) }]
  }
  @MainActor private func book(_ minutes: Int, _ env: AppEnvironment) {
    if EndOfBlockFlow.needMoreTime(task, minutes: minutes, endedBlockID: endedBlockID, env: env) {
      onBooked()
    } else {
      onFailed("No free time in the next 2 weeks.")
    }
  }
  @MainActor private func custom(_ env: AppEnvironment) {
    NeedsMoreTimeFlow.askCustom(task, env: env, endedBlockID: endedBlockID, onBooked: onBooked)
  }
}

/// "Don’t split" label + switch, for the block inspector.
struct KeepWholeRow: View {
  let task: TaskItem
  @EnvironmentObject var store: DataStore
  var body: some View {
    HStack(spacing: 8) {
      Text("Don’t split").font(Theme.Font.bodyMedium).foregroundStyle(Theme.muted)
      DSSwitch(isOn: Binding(
        get: { store.task(task.id)?.keepWhole == true },
        set: { TaskFlow.setKeepWhole($0, taskId: task.id, store: store) }
      ))
      .accessibilityLabel("Don’t split")
    }
  }
}

@MainActor enum NeedsMoreTimeFlow {
  /// Books `minutes` more for the task as a new block in the next free slot, and extends its allocation. A done task
  /// reopens; its ticked blocks stay ticked (history) and the time already done stays credited. One undo step.
  @discardableResult static func book(_ task: TaskItem, minutes: Int, env: AppEnvironment, ended: Block? = nil) -> Bool {
    let store = env.store
    guard var current = store.task(task.id) else { return false }
    let now = AppClock.now
    // Prepare on a copy. A failed booking must leave the original block untouched.
    var draft = store.data
    if let ended, ended.taskId == current.id {
      if let part = ended.subtaskId, let i = current.subtasks.firstIndex(where: { $0.id == part }) {
        TaskParts.setDone(&current.subtasks[i], true, now: now)
        TaskParts.updateParent(&current, now: now)
      } else {
        let allocation = TimeCredit.allocatedMinutes(current, blocks: store.blocks.filter { $0.taskId == current.id })
        let credited = TimeCredit.creditedMinutes(current, blocks: store.blocks, sessions: store.sessions.filter { $0.blockId != ended.id })
        if TaskParts.allocatedMinutes(current) == nil && credited + Double(ended.minutes) >= Double(allocation) - 0.5 {
          // Credit the full allocation without inventing a one-minute remainder.
          current.completedAt = now
        } else {
          TimeCredit.markingPartlyDone(block: ended.id, in: &draft, now: now)
          if let edited = draft.tasks.first(where: { $0.id == current.id }) { current = edited }
        }
      }
    }
    let input = env.liveInput(DateInterval(start: now, end: now.addingTimeInterval(Double(Planner.replanSpillDays + 1) * 86_400)))
    guard let plan = NeedsMoreTime.plan(task: current, minutes: minutes, input: input) else { return false }
    guard let cs = plan.changeSet, let block = cs.ops.first?.after else {
      env.notice = "No free time in the next 2 weeks"
      return false
    }
    let ticked = Dictionary(
      store.data.blocks.filter { $0.taskId == current.id && !$0.isDeleted && $0.completedAt != nil }.map { ($0.id, $0.completedAt!) },
      uniquingKeysWith: { a, _ in a })
    var cascade: [MilestoneRules.Change] = []
    withAnimation(DS.animation(Theme.Motion.list)) {
      // The change set is the undo step; the task edit and the block fix-up below ride along (not undoable on their own).
      let touched = store.apply(cs) { d in
        if let ended, ended.taskId == current.id {
          TimeCredit.markingPartlyDone(block: ended.id, in: &d, now: now)
        }
        if let i = d.tasks.firstIndex(where: { $0.id == plan.task.id }) { var t = plan.task; t.updatedAt = now; d.tasks[i] = t }
        cascade = MilestoneAutoCompleter.cascade(&d, now: now)
      }
      env.mirror(touched)
      // Reopening the task reopens its blocks (`DataStore.propagateTaskChanges`); the ticked ones are done history.
      if current.isDone, !ticked.isEmpty {
        store.mutate(undoable: false) { d in
          for i in d.blocks.indices {
            if let at = ticked[d.blocks[i].id], d.blocks[i].completedAt == nil { d.blocks[i].completedAt = at; d.blocks[i].updatedAt = now }  // lint:ok restores history
          }
        }
      }
    }
    env.mirror([])
    MilestoneAutoCompleter.shared.announce(cascade, store: store)
    env.briefly("Booked " + TimeFormat.duration(minutes: minutes) + " · "
      + TimeFormat.dayTime(block.start))
    return true
  }

  /// "Custom…": asks for an amount ("45", "45m", "1.5h").
  static func askCustom(_ task: TaskItem, env: AppEnvironment, endedBlockID: UUID? = nil,
                        onBooked: @escaping () -> Void = {}) {
    DispatchQueue.main.async {
      // Asked from a floating card, DoBear may be behind another app; the question has to be in sight.
      NSApp.activate(ignoringOtherApps: true)
      let alert = NSAlert()
      alert.messageText = "Add time"
      let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
      field.placeholderString = "45m"
      field.stringValue = "45m"
      alert.accessoryView = field
      alert.addButton(withTitle: "Book")
      alert.addButton(withTitle: "Cancel")
      alert.window.initialFirstResponder = field
      var minutes: Int?
      while minutes == nil {
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        minutes = parse(field.stringValue)
        alert.informativeText = "Between 5 min and 12 h, like 45m or 1.5h."
      }
      guard let minutes else { return }
      if EndOfBlockFlow.needMoreTime(task, minutes: minutes, endedBlockID: endedBlockID, env: env) { onBooked() }
    }
  }

  /// Minutes from "45", "45m", "1h", "1.5 hours"; nil when empty or out of 5 min … 12 h.
  static func parse(_ text: String) -> Int? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let value = Int(trimmed) ?? BlockLength.explicitMinutes(in: trimmed).max()
    guard let value, value >= 5, value <= 720 else { return nil }
    return value
  }
}

/// The calendar popover's "Partly done": ticks the block and records its time as done on the task (time already
/// focused in the block is not counted twice), so the goal keeps that time and Replan moves only the rest. A task that
/// may split gets Done so far + Remaining (`TimeCredit.markingPartlyDone`); a Keep whole task keeps the Round 2 share.
/// One undo step.
@MainActor enum PartlyDoneBlockFlow {
  static func apply(_ block: Block, env: AppEnvironment) {
    if block.subtaskId != nil {
      Actions.setDone(true, block: block, env: env)
      return
    }
    env.store.mutate { d in _ = TimeCredit.markingPartlyDone(block: block.id, in: &d, now: AppClock.now) }
    env.mirror([])
  }
}

struct BlockEndPrompt: View {
  /// One width for both steps: the card hangs from the right edge of the screen, so a wider second step would run off it.
  static let width: CGFloat = 416
  let taskID: UUID
  /// The block that ended; booking more time later records it as partly done before booking more.
  var blockID: UUID? = nil
  let close: () -> Void
  @EnvironmentObject private var store: DataStore
  @EnvironmentObject private var env: AppEnvironment
  @State private var problem: String?
  /// Set by "Didn’t start": everything missed so far, each with its own suggested time.
  @State private var missed: [MissedWork.Item]?

  var body: some View {
    if let missed, let item = missed.first(where: { $0.id == blockID }) {
      NotStartedCard(item: item, others: missed.filter { $0.id != item.id }.map(\.block), refresh: { self.missed = env.missedItems(with: item.block) }, close: close)
    } else if let task = store.task(taskID) {
      PromptCard(title: "Did you finish?", width: Self.width, close: close) {
        Text(task.title).font(Theme.Font.uiMedium)
        let done = Int(TimeCredit.creditedMinutes(task, blocks: store.blocks, sessions: store.sessions))
        let total = TimeCredit.allocatedMinutes(task, blocks: store.blocks.filter { $0.taskId == task.id })
        let block = store.blocks.first { $0.id == blockID }
        // Without focus there is nothing measured, and "0 min done" would be wrong.
        let planned = block.map { "Planned " + CalendarTileTime.range($0.start, $0.end) } ?? "\(total) min planned"
        Text(problem ?? (done > 0 ? "\(done) of \(total) min done · \(max(0, total - done)) left" : planned)).font(Theme.Font.body)
          .foregroundStyle(problem == nil ? Theme.muted : Theme.badText).lineLimit(1)
      } footer: {
        if let block = store.blocks.first(where: { $0.id == blockID }) {
          Button("Didn’t start") { missed = env.missedItems(with: block) }.buttonStyle(.ds(.ghost, size: .small)).fixedSize()
            .help("Pick a new time. Nothing is counted as done.")
          KeepGoingButton(task: task, block: block, close: close, problem: $problem)
        } else {
          AddTimeMenu(task: task, title: "More time", arrow: true, endedBlockID: blockID, onBooked: close)
        }
        // "Start next" runs the timer, so it is only for people who start tasks with focus. Others get the next card.
        if store.settings.focus.atTaskStart == .focus { StartNextButton(after: blockID, close: close) }
        Button("Done") {
          if !task.isDone { Actions.toggle(task, store: store) }
          close()
        }.buttonStyle(.ds(.primary, size: .small)).fixedSize().keyboardShortcut(.defaultAction)
      }
    }
  }
}

/// After "Didn’t start": the same choices as a row of Missed work, for the whole block. Nothing is credited.
struct NotStartedCard: View {
  let item: MissedWork.Item
  /// Other work missed as well, named on a click; one button replans it all.
  let others: [Block]
  let refresh: () -> Void
  let close: () -> Void
  @State var listed = false
  @EnvironmentObject private var env: AppEnvironment

  private func move(_ slot: DateInterval) {
    // The card can wait on screen until the suggested time has gone.
    guard slot.start >= AppClock.now else { return refresh() }
    env.moveMissed(item.block, to: slot, reason: "Missed work moved")
    close()
  }

  var body: some View {
    PromptCard(title: "When will you do it?", width: BlockEndPrompt.width, close: close) {
      Text(item.block.title).font(Theme.Font.uiMedium)
      if !others.isEmpty {
        HStack {
          Button { listed.toggle() } label: {
            HStack(spacing: 5) {
              Text("\(others.count) more missed").font(Theme.Font.body)
              Image(systemName: "chevron.down").font(Theme.Font.chevron).rotationEffect(.degrees(listed ? 180 : 0))
            }
            .foregroundStyle(Theme.muted).padding(.horizontal, 6).frame(height: 26).contentShape(Rectangle())
          }
          .buttonStyle(IconButtonStyle()).padding(.leading, -6)
          .accessibilityHint(listed ? "Hides their names" : "Shows their names")
          Spacer()
          Button("Replan all \(others.count + 1)") {
            close()
            env.openMain()
            env.replan()
          }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
        }
        if listed { names }
      } else if item.suggested == nil {
        Text("No free time before it’s due").font(Theme.Font.body).foregroundStyle(Theme.muted)
      }
    } footer: {
      Button("Take off calendar") { env.parkMissed(item.block); close() }.buttonStyle(.ds(.ghost, size: .small)).fixedSize()
        .help("The task stays in your list to book later.")
      if let slot = item.tomorrow, item.suggested.map({ !env.calendar.isDate($0.start, inSameDayAs: slot.start) }) ?? true {
        Button("Tomorrow") { move(slot) }.buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      }
      if let slot = item.suggested {
        Button(TimeFormat.dayTime(slot.start)) { move(slot) }.buttonStyle(.ds(.primary, size: .small)).fixedSize()
      }
    }
  }
}

extension NotStartedCard {
  /// What else was missed, and when it was booked. A long list scrolls so the buttons stay on the screen.
  @ViewBuilder fileprivate var names: some View {
    let rows = VStack(spacing: 0) {
      ForEach(others) { block in
        HStack(spacing: 10) {
          Text(block.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1).help(block.title)
          Spacer(minLength: 8)
          Text(TimeFormat.dayTime(block.start)).font(Theme.Font.number(12, .regular)).foregroundStyle(Theme.muted).fixedSize()
        }
        .frame(height: 28)
      }
    }
    if others.count > 6 { ScrollView { rows }.frame(height: 28 * 6.5) } else { rows }
  }
}

/// "Keep going ▾" on the Block ended card. The words add 15 min now; the arrow opens the other choices.
private struct KeepGoingButton: View {
  let task: TaskItem
  let block: Block
  let close: () -> Void
  /// Said on the card itself: the main window, with its notices, may be out of sight.
  @Binding var problem: String?
  @EnvironmentObject private var env: AppEnvironment

  private func keepGoing(_ minutes: Int) {
    problem = EndOfBlockFlow.keepGoing(block, minutes: minutes, env: env)
    guard problem == nil else { return }
    env.openMain()
    close()
  }

  private var choices: [CardChoice] {
    let now: [CardChoice] = [.pick("+10 min now") { keepGoing(10) }, .pick("+15 min now") { keepGoing(15) }]
    guard NeedsMoreTime.applies(to: task) else { return now }
    return now + [.divider, .heading("Book more time later")]
      + AddTimeItems(task: task, endedBlockID: block.id, onBooked: close, onFailed: { problem = $0 }).choices(env)
  }

  var body: some View {
    HStack(spacing: 2) {
      Button("Keep going") { keepGoing(15) }.buttonStyle(.ds(.secondary, size: .small))
      CardMenu(choices: choices) { Image(systemName: "chevron.down").font(Theme.Font.chevron) }
        .accessibilityLabel("More ways to keep going")
    }
    .fixedSize()
    .help("Add 15 min now. The arrow has more choices.")
  }
}

/// "Start next" on the result card and the Block ended card: the one button, through `AppEnvironment.startNext`.
struct StartNextButton: View {
  let after: UUID?
  let close: () -> Void
  @EnvironmentObject private var env: AppEnvironment
  @EnvironmentObject private var store: DataStore
  var body: some View {
    if let next = EndOfBlockFlow.next(after: after, env: env) {
      Button("Start next") {
        close()
        env.startNext(next)
      }
      .buttonStyle(.ds(.secondary, size: .small)).fixedSize()
      .help(next.title)
    }
  }
}

/// One end-of-block moment (integration plan S1). The focus panels ask `endedBlock` which block still needs a prompt
/// (`EndOfBlock.needsPrompt`: not ticked, task open, no session result already shown), and the session result card
/// shows `SessionNextStepRow` instead of a second panel.
@MainActor enum EndOfBlockFlow {
  /// The most recent task block that ended in (since, now] and still needs the "Block ended" prompt.
  static func endedBlock(env: AppEnvironment, since: Date, now: Date) -> Block? {
    let store = env.store
    return store.blocks.filter { $0.end > since && $0.end <= now }
      .sorted { $0.end > $1.end }
      .first { EndOfBlock.needsPrompt(block: $0, task: $0.taskId.flatMap { store.task($0) }, sessions: store.sessions) }
  }

  /// "Keep going" now: proposes the extra minutes, and what moves back for them, for review. Otherwise says why not.
  static func keepGoing(_ block: Block, minutes: Int, env: AppEnvironment) -> String? {
    switch env.planner.keepGoing(block, minutes: minutes) {
    case .plan(let plan):
      env.store.propose(plan)
      return nil
    case .busy(let title, let start):
      let name = title.count > 24 ? title.prefix(23).trimmingCharacters(in: .whitespaces) + "…" : title
      return "No room now: \(name), \(TimeFormat.time(start))."
    case .notNow: return "This block can’t go on. Book more time instead."
    }
  }

  /// "More time": an ended, unticked block is recorded as partly done first (its time stays credited and it
  /// is not replanned again), then the extra time is booked as a new block.
  @discardableResult
  static func needMoreTime(_ task: TaskItem, minutes: Int, endedBlockID: UUID?, env: AppEnvironment) -> Bool {
    let ended = env.store.blocks.first { $0.id == endedBlockID && $0.completedAt == nil && $0.end <= AppClock.now }
    return NeedsMoreTimeFlow.book(task, minutes: minutes, env: env, ended: ended)
  }

  /// The block "Start next" offers after a session on `blockID`: the next unticked block today.
  static func next(after blockID: UUID?, env: AppEnvironment) -> Block? {
    EndOfBlock.nextBlock(after: blockID, blocks: env.store.blocks, now: AppClock.now, dayEnd: env.todaySpan.end)
  }
}

/// The session result card's next step. "Done" is always there and always ends it: it ticks an open task and closes.
/// "Not finished" closes and leaves the task open. The rating and note are saved either way.
struct SessionNextStepRow: View {
  let session: FocusSession
  let close: () -> Void
  @EnvironmentObject private var env: AppEnvironment
  @EnvironmentObject private var store: DataStore

  var body: some View {
    let open = session.taskId.flatMap { store.task($0) }.flatMap { $0.isDone ? nil : $0 }
    HStack(spacing: 8) {
      if let open {
        Button("Not finished", action: close).buttonStyle(.ds(.ghost, size: .small)).fixedSize()
          .help("Close and leave the task open")
        AddTimeMenu(task: open, title: "More time", arrow: true, endedBlockID: session.blockId, onBooked: close)
      }
      Spacer(minLength: 0)
      StartNextButton(after: session.blockId, close: close)
      Button("Done") {
        if let open { Actions.toggle(open, store: store) }
        close()
      }
      .buttonStyle(.ds(.primary, size: .small)).fixedSize()
      .help(open == nil ? "Save and close" : "Tick off the task and close")
    }
  }
}
