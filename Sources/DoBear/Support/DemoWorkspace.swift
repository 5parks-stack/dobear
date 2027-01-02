import Foundation
import DoBearCore

/// The separate demo bundle never opens the regular DoBear store.
/// Everyone and everything in it is invented: Luke Bennett, 22, is building a booking app for barbershops with his
/// co-founder Theo. He sells it himself, trains before work and is studying for a cloud exam. The snapshot tool uses the
/// same person and letter.
@MainActor enum DemoWorkspace {
  static let firstName = "Luke"
  static let letterTitle = "All in, eyes open"
  static let letterLead = "I’m building something people pay for, and I’m getting better at it every week."
  static let letter = """
    I’m twenty-two and I run a company. It’s two people and a kitchen table, and there are shops that run their whole day on what we make there. I like saying that out loud. Every week it sounds less like a joke.

    I’m up before the street is. Those first hours are mine, with the phone in another room and one hard thing on the desk. By the time everyone else opens their inbox, I’ve already built something.

    I pick up the phone now. I used to write the message five times and leave it in drafts. These days I ring, say who I am and ask for the sale. Some people hang up. Plenty say “go on, then”, and that has become my favourite sound.

    I’m getting stronger, and it shows in rooms that have nothing to do with the gym. I name my price and let the silence sit. I hear a no and ask a better question. I read more than I scroll, and I go to bed like someone with somewhere to be.

    I want to be good company while I do this. I want Theo to be glad he picked me. I want to ring home with real news, buy the dinner now and then, and laugh about the week we nearly broke everything.

    When this season ends I’ll have made something people would miss. I’ll be sharper, stronger and harder to talk out of things. Then I’ll pick a bigger number.
    """

  static let preview = Bundle.main.bundleIdentifier == Log.appIdentifier + ".preview"
  static let enabled = preview || Bundle.main.bundleIdentifier == Log.appIdentifier + ".demo"
  static func open() -> DataStore {
    let directory = ProductMigration.folder(in: .applicationSupportDirectory, suffix: preview ? " Preview" : " Demo")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("store.json")
    let fresh = !FileManager.default.fileExists(atPath: url.path)
    let store = DataStore(fileURL: url)
    if fresh { seed(store, now: Date()) }
    return store
  }

  static func seed(_ store: DataStore, now: Date) {
    let cal = AppCalendar.current
    let day = cal.startOfDay(for: now)
    func date(_ n: Int) -> Date { cal.date(byAdding: .day, value: n, to: day)! }
    let season = Season(title: "Demo season", start: date(preview ? -49 : -7), end: date(preview ? 35 : 77),
      manifesto: Manifesto(title: letterTitle, body: letter, signedName: firstName, signedAt: date(preview ? -49 : -7)).with(lead: letterLead))
    let examples: [(String, Double, [(String, String, String)])] = [
      ("Get the first 50 paying customers", 8, [
        ("First 10 paying customers", "Write the cold call script", "Call ten barbershops"),
        ("25 paying customers", "Record a two-minute demo", "Ask two owners for referrals"),
        ("50 paying customers", "Set up yearly billing", "Visit five shops in person")]),
      ("Pass the cloud architect exam", 5, [
        ("Networking", "Draw a network from memory", "Make networking flashcards"),
        ("Security", "Answer twenty security questions", "Write out the access rules"),
        ("Exam day", "Sit a timed mock exam", "Book the exam slot")]),
      ("Finish a 12-week strength programme", 4, [
        ("Four full weeks", "Pack the gym bag tonight", "Test the opening squat"),
        ("Bench press 80 kg", "Log every working set", "Add a pulling day"),
        ("Squat 140 kg", "Do one lighter week", "Ask Theo to spot the heavy set")])
    ]
    var goals: [Goal] = [], marks: [Milestone] = [], tasks: [TaskItem] = []
    for (i, example) in examples.enumerated() {
      var goal = Goal(seasonId: season.id, title: example.0, colorIndex: i, now: date(preview ? -49 : -7))
      goal.weeklyHours = example.1
      if i == 1 { goal.kind = .outcome; goal.targetText = "75%" }
      if i == 0 { goal.kind = .project }
      goals.append(goal)
      for (j, group) in example.2.enumerated() {
        var mark = Milestone(goalId: goal.id, title: group.0, dueDate: date((preview ? [7,21,34] : [7,35,70])[j]), order: j, now: date(preview ? -49 : -7))
        mark.weight = [25,45,30][j]
        if i == 1 {  // two topics, then the exam itself
          if j < 2 { mark.confidence = [4,2][j]; mark.lastReviewedAt = date([-1,-6][j]) } else { mark.isPinned = true }
        }
        marks.append(mark)
        for title in [group.1,group.2] {
          tasks.append(TaskItem(title: title, goalId: goal.id, milestoneId: mark.id, estimateMinutes: [25,20,30][i], now: date(preview ? -49 : -7)))
        }
      }
    }
    tasks[0].topThingDay = day
    let first = min(Date(timeIntervalSinceReferenceDate: ceil(now.timeIntervalSinceReferenceDate / 900) * 900), date(1).addingTimeInterval(-8100))
    var blocks: [Block] = []
    for (i, index) in [0,1,6,12].enumerated() {
      let t = tasks[index]
      let start = first.addingTimeInterval(Double([0,35,70,100][i] * 60))
      blocks.append(Block(title: t.title, taskId: t.id, goalId: t.goalId, start: start,
                          end: start.addingTimeInterval(Double(t.estimateMinutes * 60)), now: now))
    }
    store.mutate(undoable: false) { d in
      d.settings.onboardingCompleted = true
      d.settings.ai.enabled = false
      d.settings.syncReminders = false
      d.settings.showInMenuBar = false
      d.settings.focus.defaultBlocking = .off
      d.settings.planner.workDays = [2,3,4,5,6]
      d.settings.planner.hours = WorkHours(startMinute: 540, endMinute: 1200)
      d.settings.planner.bufferMinutes = 10
      d.settings.planner.freezeHorizonMinutes = 0
      d.seasons = [season]
      d.goals = goals
      d.milestones = marks
      d.tasks = tasks
      d.blocks = blocks
      d.habits = [Habit(title: "Up at 5:30", schedule: .timesPerWeek, timesPerWeek: 5)]
    }
    if preview { history(store, now: now) }
    store.saveNow()
  }

  static func history(_ store: DataStore, now: Date) {
    let cal = AppCalendar.current
    let start = cal.dateInterval(of: .weekOfYear, for: now)!.start
    let goals = store.goals.filter { !$0.isSupportArea }
    store.mutate(undoable: false) { d in
      for (i, goal) in goals.prefix(4).enumerated() {
        for week in 1...7 {
          let count = [3,4,2,3,2,4,2][(week + i) % 7]
          for day in 0..<count {
            let date = cal.date(byAdding: .day, value: day - 7 * week, to: start)!
            let from = date.addingTimeInterval(Double(9 + i * 2) * 3600)
            let minutes = [45,90,60,75][(week + i + day) % 4]
            var b = Block(title: goal.title, goalId: goal.id, start: from,
                          end: from.addingTimeInterval(Double(minutes * 60)), now: from)
            if (week + day * 2 + i) % 5 != 0 { b.completedAt = b.end }
            d.blocks.append(b)
          }
        }
      }
    }
  }
}
