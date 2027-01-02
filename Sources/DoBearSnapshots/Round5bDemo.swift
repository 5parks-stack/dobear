import Foundation
import DoBearCore

/// Round 5b demo data: life areas on goals, area targets, past weeks of tracked time with energy tags,
/// a pomodoro session, and habits with 13 weeks of history.
@MainActor enum Round5bDemo {
  static func seed(_ env: AppEnvironment, goals: [Goal], week: Date, now: Date) {
    func at(_ day: Int, _ hour: Double) -> Date { week.addingTimeInterval(Double(day) * 86400 + hour * 3600) }
    let areas = LifeArea.defaults
    let work = areas[0].id, health = areas[1].id, personal = areas[2].id, learning = areas[3].id, relationships = areas[4].id
    let goalArea = [work, learning, health, personal]
    var cal = Calendar(identifier: .gregorian)
    cal.firstWeekday = 2
    env.store.mutate { data in
      // Areas: customers → Work, exam → Learning, strength → Health, sleep → Personal.
      var areaList = areas
      areaList[3].weeklyTargetHours = 10
      areaList[1].weeklyTargetHours = 5
      areaList[4].weeklyTargetHours = 1
      data.settings.lifeAreas = areaList
      for (i, g) in goals.enumerated() {
        if let k = data.goals.firstIndex(where: { $0.id == g.id }) { data.goals[k].areaId = goalArea[i] }
      }
      // Five past weeks of done blocks, tagged in each week's daily syncs.
      // (day, hour, hours, title, goal, energy)
      let routine: [(Int, Double, Double, String, Int?, EnergyTag)] = [
        (0, 8.5, 0.5, "Reply to support messages", 0, .draining), (0, 9, 2, "Practice questions", 1, .energizing),
        (1, 9, 1.5, "Write cold emails", 0, .energizing), (2, 6, 1, "Gym: legs", 2, .energizing),
        (3, 16, 1, "Invoices and receipts", nil, .draining), (4, 9, 1.5, "Customer demos", 0, .neutral),
        (4, 16, 1, "Invoices and receipts", nil, .draining), (5, 8, 1.5, "Gym: long session", 2, .energizing),
        (3, 20, 1, "Evening walk, no phone", 3, .energizing), (6, 17, 0.5, "Call home", nil, .energizing), (2, 14, 1, "Reply to support messages", 0, .draining),
      ]
      for w in 1...5 {
        var sync = Reflection(kind: .daily, date: at(-7 * w + 4, 21))
        for (i, r) in routine.enumerated() where (i + w) % 6 != 0 {
          let start = at(-7 * w + r.0, r.1), end = start.addingTimeInterval(r.2 * 3600)
          var task = TaskItem(title: r.3, goalId: r.4.map { goals[$0].id }, estimateMinutes: Int(r.2 * 60), completedAt: end, now: start)
          if r.3 == "Invoices and receipts" { task.areaId = work }
          if r.3 == "Call home" { task.areaId = relationships }
          data.tasks.append(task)
          let block = Block(title: r.3, taskId: task.id, goalId: task.goalId, start: start, end: end, completedAt: end)
          data.blocks.append(block)
          // Focus sessions inside the desk work, so the season recap has earlier weeks too.
          if ["Practice questions", "Write cold emails", "Customer demos"].contains(r.3) {
            var focus = FocusSession(title: r.3, blockId: block.id, taskId: task.id, goalId: task.goalId, start: start, plannedMinutes: Int(r.2 * 60))
            focus.end = end.addingTimeInterval(-Double(w % 3 + 1) * 300)
            data.sessions.insert(focus, at: 0)
          }
          sync.energy[task.id] = r.5
        }
        data.reflections.append(sync)
      }
      // This week: tags on done work, a draining block on Friday afternoon, open drainers to batch.
      for i in data.tasks.indices where data.tasks[i].completedAt != nil && data.tasks[i].completedAt! > week {
        let t = data.tasks[i].title
        data.tasks[i].energy = t.contains("Mock") ? .draining : .energizing
      }
      for i in data.tasks.indices where ["Rebuild the pricing page", "Evening walk, no phone"].contains(data.tasks[i].title) { data.tasks[i].energy = .energizing }
      for i in data.tasks.indices where ["Reply to the payment provider", "File the company return", "Renew the web domain"].contains(data.tasks[i].title) {
        data.tasks[i].energy = .draining
      }
      let inbox = TaskItem(title: "Reply to support messages", goalId: goals[0].id, estimateMinutes: 30, energy: .draining, now: week)
      data.tasks.append(inbox)
      data.blocks.append(Block(title: "Reply to support messages", taskId: inbox.id, goalId: goals[0].id, start: at(4, 13), end: at(4, 13.5)))
      // A pomodoro session yesterday: 4 × 25/5.
      var pomo = FocusSession(title: "Mock exam 2", goalId: goals[1].id, start: at(1, 13.5), plannedMinutes: 115)
      var config = PomodoroConfig.classic
      config.roundsCompleted = 4
      pomo.pomodoro = config
      pomo.end = pomo.start.addingTimeInterval(115 * 60)
      pomo.score = FocusScore(score: 88, onPlanSeconds: 5600, offPlanSeconds: 300, idleSeconds: 100, unknownSeconds: 0, onPlanApps: ["Preview"], offPlanApps: [])
      data.sessions.insert(pomo, at: 0)
      // Habits with 13 weeks of history.
      let start = cal.startOfDay(for: at(-90, 0))
      let today = cal.startOfDay(for: now)
      var habits = [
        Habit(title: "Gym", goalId: goals[2].id, schedule: .timesPerWeek, timesPerWeek: 4, link: "gym", colorIndex: 2, order: 0, now: start),
        Habit(title: "Read before bed", areaId: areas[3].id, target: .minutes, targetValue: 20, colorIndex: 4, reminderMinute: 21 * 60 + 30, order: 1, now: start),
        Habit(title: "No phone for the first hour", areaId: personal, colorIndex: 5, order: 2, now: start),
        Habit(title: "Up at 5:30", schedule: .weekdays, weekdays: [2, 3, 4, 5, 6], colorIndex: 0, order: 3, now: start),
      ]
      var day = start, n = 0
      while day < today {
        n += 1
        let dense = n > 40
        if (n * 7 + 3) % 10 < (dense ? 9 : 6) { habits[1].completions[day] = (n % 4 == 0) ? 12 : 25 }
        if (n * 3) % 10 < (dense ? 8 : 5) { habits[2].completions[day] = 1 }
        if (n * 5 + 1) % 9 < (dense ? 8 : 6) { habits[3].completions[day] = 1 }
        if n % 17 == 0 { habits[2].skips.insert(day) }
        day = cal.date(byAdding: .day, value: 1, to: day)!
      }
      // "Read before bed" stays open: the demo clock is 10:30 in the morning.
      habits[3].completions[today] = 1
      // Gym auto-checks from blocks titled "…gym…"; add a few manual sessions before the routine history.
      for k in stride(from: 1, to: 50, by: 3) { habits[0].completions[cal.date(byAdding: .day, value: k, to: start)!] = 1 }
      data.habits = habits
    }
  }
}
