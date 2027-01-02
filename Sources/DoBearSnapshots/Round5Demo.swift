import AppKit
import DoBearCore
import DoBearPlanner
import SwiftUI

/// Round 5 demo data (notes, feedback, journal history, moves, session notes, milestones) and screens.
@MainActor enum Round5Demo {
  static func seed(_ env: AppEnvironment, goals: [Goal], blocks: [Block], week: Date, now: Date) {
    func at(_ day: Int, _ hour: Double) -> Date { week.addingTimeInterval(Double(day) * 86400 + hour * 3600) }
    let cal = Calendar.current
    env.store.mutate(undoable: false) { d in
      // Moves (Insights hotspots), session notes, milestone completions.
      for (i, count) in [(3, 2), (5, 3), (8, 1)] where i < d.blocks.count {
        if let j = d.blocks.firstIndex(where: { $0.id == blocks[i].id }) { d.blocks[j].moveCount = count }
      }
      let sessionNotes = ["Four rounds, and I checked every answer.", "Forty emails, six replies. The short ones win.",
                          "Paused when Theo rang, then got going again.", "Stopped early, a customer needed help."]
      for (i, n) in sessionNotes.enumerated() where i < d.sessions.count { d.sessions[i].note = n }
      // The business goal is the dated project: one milestone done, the next one close.
      let ms: [(Int, String, Int, Bool)] = [(0, "First 10 paying customers", -20, true), (0, "25 paying customers", 4, false), (0, "40 paying customers", 18, false),
                                            (0, "50 paying customers", 31, false), (2, "Bench press 80 kg", -12, true), (2, "Squat 140 kg", 30, false)]
      for (i, m) in ms.enumerated() {
        var mark = Milestone(goalId: goals[m.0].id, title: m.1, dueDate: now.addingTimeInterval(Double(m.2) * 86400), isDone: m.3, order: i)
        if m.3 { mark.completedAt = mark.dueDate }
        d.milestones.append(mark)
      }
      // Exam topics with a confidence rating, the exam date and three practice scores.
      let topics: [(String, Int, Int)] = [("Networking", 4, 2), ("Storage", 4, 9), ("Security", 2, 12),
                                          ("Databases", 2, 20), ("Cost control", 3, 6)]
      for (i, t) in topics.enumerated() {
        var topic = Milestone(goalId: goals[1].id, title: t.0, order: i)
        topic.confidence = t.1
        topic.lastReviewedAt = now.addingTimeInterval(Double(-t.2) * 86400)
        d.milestones.append(topic)
      }
      d.milestones.append(Milestone(goalId: goals[1].id, title: "Exam day", dueDate: at(29, 10), isPinned: true, order: topics.count))
      d.goalLogList += [("55%", -30), ("64%", -15), ("71%", -1)].compactMap { GoalLogEntry.score($0.0, goalId: goals[1].id, date: at(1 + $0.1, 15)) }
      // Notes.
      func task(_ title: String) -> UUID? { d.tasks.first { $0.title == title }?.id }
      var payments = Note(text: "# Card payments\n- [ ] Test a *refund*\n- [ ] Add the yearly plan\nGuide: [webhook errors](https://example.com)",
                        pinned: true, subjectTitle: "Set up card payments", now: at(1, 9))
      payments.links = [.goal(goals[0].id)] + ["Set up card payments", "Rebuild the pricing page"].compactMap { task($0).map(NoteItemRef.task) }
      var paper = Note(text: "Points I dropped in mock 2. Learn the **access rules** before anything else.", subjectTitle: "Mock exam 3", now: at(1, 15))
      paper.links = [.goal(goals[1].id), .event("m4")] + ["Mock exam 3", "Mock exam 2"].compactMap { task($0).map(NoteItemRef.task) }
      d.notes = [
        Note(text: "# Co-founder sync\n- [x] Agree the new price\n- [ ] Decide who calls the **trial shops**\n- [ ] Pick one feature to cut", pinned: true,
             eventId: "m2", subjectTitle: "Co-founder sync", now: at(1, 17)),
        payments, paper,
        Note(text: "They need the company number and a recent **bank statement**.", taskId: task("Reply to the payment provider"),
             subjectTitle: "Reply to the payment provider", now: at(1, 13)),
        Note(text: "## Wind-down\n- Laptop shut at 21:00\n- Phone in the kitchen\n- Write down the first job for tomorrow", goalId: goals[3].id, now: at(0, 16)),
        Note(text: "Squat cue: brace first, then sit down. #training", goalId: goals[2].id, now: at(-3, 8)),
        Note(text: "Co-founder sync (last time): three shops asked for text reminders, so that comes next.", eventId: "old-m2", subjectTitle: "Co-founder sync", now: at(-5, 13)),
      ]
      // Feedback history.
      func fb(_ title: String, _ g: Int, _ r: FeedbackRating, _ note: String, _ tags: [String], _ day: Int) -> TaskFeedback {
        TaskFeedback(goalId: goals[g].id, title: title, titleKey: TitleKey.make(title), rating: r, note: note, tags: tags, date: week.addingTimeInterval(Double(day) * 86400 + 12 * 3600))
      }
      d.feedback = [
        fb("Mock exam 2", 1, .workedWell, "Library desk, phone in my bag", ["Afternoon", "Phone away"], 1),
        fb("Mock exam 1", 1, .didntWork, "Straight after a day of calls, too tired to think", ["Evening"], -6),
        fb("Gym: upper body", 2, .workedWell, "Kit packed the night before", ["Prepared"], 0),
        fb("Plan tomorrow, phone away", 3, .okay, "Started late", ["Evening", "Home"], 1),
        fb("Cold call 20 barbershops", 0, .workedWell, "One list, one script, email closed", ["Broke it down", "Morning"], 1),
      ]
      // Journal: entries across the past season, with moods, including a week, a month and a season ago.
      var entries: [Reflection] = []
      func entry(_ date: Date, _ t: JournalTemplate, _ mood: Int?, _ energy: Int?, _ text: String, _ answers: [String: String] = [:],
                 emotions: [String] = [], tags: [String] = [], goal: Int? = nil) {
        var r = Reflection(kind: JournalTemplateKind.kind(t), date: date, text: text)
        r.template = t.rawValue; r.mood = mood; r.energyLevel = energy
        r.answers = answers.isEmpty ? nil : answers
        r.emotions = emotions.isEmpty ? nil : emotions
        r.tags = tags.isEmpty ? nil : tags
        r.goalId = goal.map { goals[$0].id }
        entries.append(r)
      }
      let today = cal.startOfDay(for: now)
      entry(today.addingTimeInterval(7.5 * 3600), .morning, 4, 4, "", ["topThing": "Send Nadia the monthly numbers", "gratitude": "Strong coffee and a quiet flat",
                                                                      "feelGoodIf": "the numbers are sent before lunch"], emotions: ["Focused"], goal: 0)
      entry(at(1, 21.5), .evening, 4, 3, "Twenty calls, nine real conversations, two trials. My voice settled around call six.", ["win": "Two trials from cold calls", "blocker": "The investor call ran over",
                                                                                 "lesson": "Write the call list the night before"], emotions: ["Proud", "Tired"], tags: ["sales"], goal: 0)
      entry(at(0, 21), .evening, 3, 2, "", ["win": "Every networking question right", "blocker": "Support messages all morning", "lesson": "Study before I open my inbox"], emotions: ["Stretched"])
      entry(cal.date(byAdding: .day, value: -7, to: today)!.addingTimeInterval(20 * 3600), .free, 5, 4,
            "120 kg for five, and the last one still moved fast. **Heaviest set** so far.", emotions: ["Proud"], tags: ["training"], goal: 2)
      entry(cal.date(byAdding: .month, value: -1, to: today)!.addingTimeInterval(21 * 3600), .evening, 2, 2, "",
            ["win": "Thirty cold emails before breakfast", "blocker": "Three bad nights in a row", "lesson": "Short sessions still add up"], emotions: ["Tired", "Anxious"])
      entry(cal.date(byAdding: .month, value: -3, to: today)!.addingTimeInterval(9 * 3600), .free, 4, 3,
            "A shop paid us today. Twenty-nine pounds, and I looked at it for ten minutes.", tags: ["season"])
      var weekly = Reflection(kind: .weekly, date: week.addingTimeInterval(-86400 + 18 * 3600))
      weekly.template = JournalTemplate.weekly.rawValue; weekly.mood = 4
      weekly.answers = ["moved": "Four new customers", "stuck": "The security topic", "next": "Pricing page, one more mock"]
      entries.append(weekly)
      for i in 2..<26 where i % 3 != 0 {
        let day = cal.date(byAdding: .day, value: -i, to: today)!
        entry(day.addingTimeInterval(21 * 3600), .free, [3, 4, 5, 2, 4][i % 5], [3, 4, 2][i % 3],
              JournalPrompts.prompt(for: day) + " " + ["Yes, on the whole.", "Not really today.", "More than I expected.", "Ask me after some sleep."][i % 4])
      }
      d.reflections += entries
    }
  }

  static func render(_ env: AppEnvironment, _ render: (String, AnyView) throws -> Void) throws {
    let ws = Workspace.shared
    let store = env.store
    env.screen = .today
    ws.searchSeed = "mock"
    ws.searchOpen = true
    try render("search", AnyView(RootView()))
    ws.searchSeed = "is:open due:this-week"
    ws.searchOpen = false
    ws.searchOpen = true
    try render("search-filters", AnyView(RootView()))
    ws.searchOpen = false
    ws.taskQuery = "is:overdue"
    env.screen = .tasks
    try render("tasks-smart-list", AnyView(RootView()))
    ws.taskQuery = "is:open"
    if let b = store.blocks.first(where: { $0.title == "Mock exam 3" }) {
      try render("block-detail-notes", AnyView(BlockInspector(block: b) {}.floating(radius: 12).fixedSize()))
      env.focusBlock = b
      try render("focus-start-notes", AnyView(FocusStartSheet().frame(width: 474).background(Theme.surface, in: RoundedRectangle(cornerRadius: 14))))
    }
    if let e = env.events.first(where: { $0.id == "m2" }) {
      try render("event-detail-notes", AnyView(EventInspector(event: e, hidden: false) {}.floating(radius: 12).fixedSize()))
    }
    if let n = store.notes.first {
      try render("note-editor", AnyView(NoteEditorSheet(note: n)))
    }
    if let r = store.reflections.first(where: { $0.template == JournalTemplate.evening.rawValue }) {
      try render("journal-entry", AnyView(JournalEditor(entry: r)))
    }
    try render("feedback-card", AnyView(FeedbackCard(target: FeedbackTarget(title: "Mock exam 2"), rating: .workedWell,
                                                     note: "Library desk, phone in my bag", tags: ["Afternoon", "Phone away", "Timeboxed"])))
    try render("feedback-history", AnyView(FeedbackHistorySheet(target: HistoryTarget(title: "Mock exam 3", goalId: store.goals[1].id))))
  }
}

enum JournalTemplateKind {
  static func kind(_ t: JournalTemplate) -> ReflectionKind { t == .weekly ? .weekly : t == .evening ? .daily : .note }
}
