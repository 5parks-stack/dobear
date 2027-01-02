import DoBearAI
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Rest day: a reviewable, undoable ChangeSet that clears a day into the following days and marks it as rest.
extension AppEnvironment {
  /// Shared coach request for "Plan with coach" (its preview sheet is attached by `RestDayCoachPresentation`).
  static let restDayRequest = CoachUIRequest()

  func isRestDay(_ day: Date) -> Bool { store.settings.planner.isRestDay(day, calendar: calendar) }

  func restInput(_ day: Date) -> PlanningInput {
    let start = calendar.startOfDay(for: day)
    return input(DateInterval(start: start, end: calendar.date(byAdding: .day, value: 8, to: start)!))
  }

  /// Deterministic path: proposes the rest-day ChangeSet in the standard proposal bar.
  func proposeRestDay(_ day: Date) {
    let plan = planner.rest(day: day)
    store.propose(plan.changeSet)
  }

  /// Ends a rest day (no blocks are moved back).
  func clearRestDay(_ day: Date) {
    let d = calendar.startOfDay(for: day)
    store.mutate { $0.settings.planner.restDays?.remove(d) }
  }

  /// AI path: offers each movable task block its free windows over the next days; the coach picks.
  /// The reply goes through the same validator as replan and comes back as a reviewable ChangeSet.
  func proposeRestDayWithCoach(_ day: Date) {
    let start = calendar.startOfDay(for: day)
    let snapshot = restInput(day)
    let movable = RestDay.propose(day: day, input: snapshot).changeSet.ops.compactMap(\.before)
    var free = snapshot
    free.preferences.restDays = (free.preferences.restDays ?? []).union([start])
    free.interval = DateInterval(start: calendar.date(byAdding: .day, value: 1, to: start)!, end: snapshot.interval.end)
    let ids = Set(movable.map(\.id))
    free.blocks.removeAll { ids.contains($0.id) }
    let windows = FreeTime.intervals(input: free)
    var candidates: [CandidateSlot] = []
    for b in movable {
      guard let task = b.taskId else { continue }
      for w in windows.filter({ $0.duration >= b.duration }).prefix(6) {
        candidates.append(CandidateSlot(taskID: task, blockID: b.id, window: w))
      }
    }
    let request = Self.restDayRequest
    request.prepare(.restDay, env: self, interval: free.interval, candidates: candidates) { [weak self] result in
      guard let self else { return }
      var set = CoachPlanHygiene.effective(result.changeSet)
        ?? ChangeSet(source: .ai, title: "Rest day", summary: result.message, ops: [])
      set.restDay = start
      self.store.propose(set)
    }
  }
}

/// Attaches the coach preview sheet for the rest-day request.
struct RestDayCoachPresentation: ViewModifier {
  func body(content: Content) -> some View {
    content.modifier(CoachRequestPresentation(request: AppEnvironment.restDayRequest))
  }
}

/// "Rest day" / "Plan with coach" / "Not a rest day" menu items for a day.
struct RestDayMenuItems: View {
  let day: Date
  @EnvironmentObject var env: AppEnvironment
  @EnvironmentObject var store: DataStore
  var body: some View {
    if env.isRestDay(day) {
      Button("Not a rest day") { env.clearRestDay(day) }
    } else {
      Button("Rest day") { env.restReview = day }
      if store.settings.ai.enabled {
        Button("Plan rest day with Coach") { env.proposeRestDayWithCoach(day) }
      }
    }
  }
}

struct RestChoices: View {
  let day: Date
  @EnvironmentObject var env: AppEnvironment
  @State private var move = Set<UUID>()
  @State private var skip = false
  var body: some View {
    let input = env.restInput(day)
    let habits = Set(input.tasks.filter { $0.habitId != nil }.map(\.id))
    let fixed = input.blocks.filter { b in
      env.calendar.isDate(b.start, inSameDayAs: day) && b.completedAt == nil && !b.kind.isReservation
        && b.taskId.map(habits.contains) != true && RestDay.isFixed(b, input: input)
    }
    VStack(alignment: .leading, spacing: 16) {
      Text("Rest day · " + TimeFormat.weekdayDate(day)).font(Theme.Font.heading)
      FormRow("Skip habits without losing streaks") { DSSwitch(isOn: $skip) }
      if !fixed.isEmpty {
        Text("Pinned or started").font(Theme.Font.uiStrong)
        ForEach(fixed) { b in
          HStack {
            Text(b.title).lineLimit(1)
            Spacer()
            Picker("", selection: Binding(get: { move.contains(b.id) }, set: { on in
              if on { move.insert(b.id) } else { move.remove(b.id) }
            })) {
              Text("Keep").tag(false)
              Text("Move").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width: 150)
          }
        }
      }
      HStack {
        Button("Cancel") { env.restReview = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("Review changes") {
          let plan = env.planner.rest(day: day, moveFixed: move, skipHabits: skip)
          env.restReview = nil
          env.store.propose(plan.changeSet)
        }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 490).background(Theme.surface)
  }
}
