import DoBearPlanner
import Foundation
import DoBearAI
import DoBearCore

/// First time: everything starts empty and nothing is connected until the user connects it.
/// New season: the user's data, sync and permissions stay; they choose which goals carry over.
enum SetupMode: String, Codable { case firstTime, newSeason }

/// The setup chapters, in order. Raw values are persisted in the draft (`season-setup.json`).
enum OnboardingStep: Int, Codable, CaseIterable {
  case start, dream, questions, week, goals, promise, launch
  var chapter: String {
    switch self {
    case .start: "Start"
    case .dream: "Big picture"
    case .questions: "Questions"
    case .week: "Your week"
    case .goals: "Goals"
    case .promise: "Promise"
    case .launch: "Week one"
    }
  }
  /// Rough minutes each chapter takes, for the "about N min left" line.
  var minutes: Int {
    switch self {
    case .start, .week, .promise, .launch: 1
    case .dream, .questions: 2
    case .goals: 3
    }
  }
}

struct DraftGoal: Codable, Identifiable, Equatable {
  var id = UUID()
  var title = ""
  var why = ""
  var priority = GoalPriority.must
  var target: Double?
  var unit = ""
  var colour = 0
  var isSupportArea = false
  var doneDefinition: String?
  var measure: GoalMeasure?
  /// Q15: the user's Measure choice; nil = `measureChoice` (preselected by goal type).
  var chosenMeasure: MeasureChoice?
  var measureChoice: MeasureChoice {
    if let chosenMeasure { return chosenMeasure }
    if measure == .count { return weekCount > 0 && (target ?? 0) <= 0 ? .sessions : .count }
    if let measure, measure != .milestones { return measure == .hours ? .hours : .count }
    return MeasureChoice.suggested(kind: goalKind, target: target, weeklySessions: weekCount)
  }
  var weeklyHours: Double?
  var started: String?
  var routine: String?
  var obstacles: [GoalObstacle]?
  var kind: GoalKind?
  // A zero count explicitly opts out of the suggested routine.
  var preferredTime: FirstWeekPlanner.Timing?
  var timing: FirstWeekPlanner.Timing {
    preferredTime ?? (FirstWeekPlanner.isWorkout(title) ? .late : priority == .must ? .focus : .middle)
  }
  var weekSessions: Int?
  var sessionLength: Int?
  var sessionDays: Set<Int>?
  var weekCount: Int {
    weekSessions ?? Self.sessions(in: title) ?? (FirstWeekPlanner.isWorkout(title) ? 3 : 0)
  }
  /// The number in "Go to the gym 4x a week" or "Read 3 times per week".
  static func sessions(in title: String) -> Int? {
    guard let m = title.lowercased().firstMatch(of: #/\b([1-7])\s*(?:x|×|times|days|sessions)\s*(?:a|per|\/|each|every)?\s*week/#) else { return nil }
    return Int(m.1)
  }
  var weekLength: Int { sessionLength ?? (FirstWeekPlanner.isWorkout(title) ? 45 : 60) }
  /// What the goal keeps for later weeks: its sessions, days and time of day. nil when nothing was chosen.
  var rhythm: WeekRhythm? {
    guard weekCount > 0 || preferredTime != nil else { return nil }
    return WeekRhythm(sessions: weekCount, minutes: weekLength, days: sessionDays, time: preferredTime?.rawValue)
  }
  /// Sessions set the hours when there are any, so every screen shows the same week.
  var savedWeeklyHours: Double? { weekCount > 0 ? Double(weekMinutes) / 60 : weeklyHours }
  var weekMinutes: Int { weekCount > 0 ? weekCount * weekLength : Int(((weeklyHours ?? 0) * 60).rounded()) }
  /// "3 × 1h · 3h", or "6h" for a goal without sessions.
  var weekText: String {
    guard weekMinutes > 0 else { return "– h" }
    let total = TimeFormat.duration(minutes: weekMinutes)
    return weekCount > 0 ? "\(weekCount) × " + TimeFormat.duration(minutes: weekLength) + " · " + total : total
  }
  /// One press of − or +: a session for goals with sessions, else half an hour (an hour from 10 hours).
  mutating func stepWeek(_ by: Int) {
    if weekCount > 0 {
      weekSessions = min(7, max(1, weekCount + by))
    } else {
      let h = weeklyHours ?? 0, step: Double = h >= 10 ? 1 : 0.5
      weeklyHours = min(80, max(0.5, h + Double(by) * step))
    }
  }
  /// Where the coach's hours come from.
  var hoursBasis: String?
  /// Outcome goals: the exam or result date.
  var resultDue: Date?
  /// The coach's view of the goal as drafted, and what it judged.
  var outlook: GoalOutlook?
  var judged: Judged?
  struct Judged: Codable, Equatable { var minutes: Int, target: Double?, due: Date?, weeks: Int }
  var materialProgress: String?
  /// An existing goal continued from last season: its own milestones and tasks stay as they are.
  var carried: Bool?
  /// The title it got when setup read the user's words; nil for goals added by hand.
  var heard: String?
  /// Still exactly as setup read it, so a new reading may replace it.
  var isUntouched: Bool { !isCarried && heard == title }

  var isCarried: Bool { carried == true }
  var goalKind: GoalKind { kind ?? .standard }

  /// The user's own answers about this goal, for drafting milestones (AI and deterministic).
  var context: String {
    func clean(_ s: String?) -> String? {
      let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      return t.isEmpty ? nil : t
    }
    var lines: [String] = []
    if let w = clean(why) { lines.append("Why: " + w) }
    if let s = clean(started) { lines.append("Already started or done: " + s) }
    if let r = clean(routine) { lines.append("Current plan, routine or fixed days: " + r) }
    if let h = savedWeeklyHours, h > 0 { lines.append("Time per week: \(h.formatted()) hours") }
    if let d = clean(doneDefinition) { lines.append("Done looks like: " + d) }
    return lines.joined(separator: "\n")
  }
}

struct DraftTask: Codable, Identifiable, Equatable {
  var id = UUID()
  var title = ""
  var minutes = 30
  var note: String?
  var beforeOthers: Bool?
}

struct DraftMilestone: Codable, Identifiable, Equatable {
  var id = UUID()
  var goalID: UUID
  var title = ""
  var tasks: [DraftTask] = []
  /// Share of the goal in percent.
  var weight: Double?
  /// Season week it is due in, from 1; nil spreads milestones evenly.
  var dueWeek: Int?
  var starter: Bool?
  /// The title its drafted tasks were written for; nil when unknown.
  var tasksFor: String?
  /// Renamed since its tasks were drafted. The tasks stay until the user asks for new ones.
  var tasksOutdated: Bool {
    let now = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let tasksFor, !now.isEmpty else { return false }
    return now.caseInsensitiveCompare(tasksFor.trimmingCharacters(in: .whitespacesAndNewlines)) != .orderedSame
  }
  /// The exact date it already had, used while `dueWeek` is still `savedWeek`.
  var savedDue: Date?
  var savedWeek: Int?
}

/// New season: what happens to a goal from the season before.
struct CarryChoice: Codable, Identifiable, Equatable {
  enum Action: String, Codable, CaseIterable { case keep, finish, leave }
  var id: UUID
  var title: String
  var colour: Int
  var openMilestones: Int
  var action = Action.keep
  /// The season it came from, and whether setup marked it done, so a changed choice can be undone.
  var season: UUID?
  var finished: Bool?
}

/// One stroke of a drawn signature, in points on a 0–1 square.
struct SignatureStroke: Codable, Equatable {
  var points: [Double] = []
}

/// School, a job or anything else at set times: a support area, with its hours kept clear.
struct Commitment: Codable, Identifiable, Equatable {
  /// Also the support area's id.
  var id = UUID()
  var rule = UUID()
  var title = ""
  var days: Set<Int> = [2, 3, 4, 5, 6]
  var startMinute = 9 * 60
  var endMinute = 15 * 60
  var named: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty }
}

/// Everything entered so far. Saved beside the store after each change so a quit resumes here.
struct SeasonJourney: Codable, Equatable {
  /// The last week a goal's steps can fall in: the exam's week for an outcome with a date, else the season's last.
  /// Days a goal has: the season, or up to its exam or result.
  func days(for goal: DraftGoal) -> Int {
    let last = goal.goalKind == .outcome ? min(end, goal.resultDue ?? end) : end
    return max(1, AppCalendar.current.dateComponents([.day], from: start, to: last).day ?? weeks * 7)
  }

  /// The target the weekly plan can't reach, if any. Carried goals already have progress setup can't see.
  func shortfall(_ goal: DraftGoal) -> GoalSums.Shortfall? {
    guard !goal.isSupportArea, !goal.isCarried, goal.measureChoice == .count else { return nil }
    return GoalSums.shortfall(target: goal.target, unit: goal.unit, sessions: goal.weekCount, weekMinutes: goal.weekMinutes, days: days(for: goal))
  }

  func judged(_ goal: DraftGoal) -> DraftGoal.Judged {
    .init(minutes: goal.weekMinutes, target: goal.target, due: goal.resultDue, weeks: weeks)
  }

  /// The coach's warning, until what it judged changes for the better.
  func warning(_ goal: DraftGoal) -> GoalOutlook? {
    guard let outlook = goal.outlook, outlook.level != .comfortable, let was = goal.judged else { return nil }
    let now = judged(goal)
    return now.target == was.target && now.due == was.due && now.weeks == was.weeks && now.minutes <= was.minutes ? outlook : nil
  }

  func lastWeek(for goal: DraftGoal) -> Int {
    guard goal.goalKind == .outcome, let date = goal.resultDue else { return weeks }
    let days = AppCalendar.current.dateComponents([.day], from: start, to: date).day ?? 0
    return min(weeks, max(1, days / 7 + 1))
  }

  var mode = SetupMode.firstTime
  var step = OnboardingStep.start
  var seasonID = UUID()
  var seasonTitle = "Season 1"
  var start = AppCalendar.today(now: AppClock.now)
  var weeks = 12
  var customWeeks = false
  var coachChosen = false
  var ramble = ""
  var questions: [InterviewQuestion] = []
  var questionsFromCoach = false
  var scanned = false
  /// The words the goals were last read from, and the AI that was asked (nil when the local rules read them).
  var readText: String?
  var readWith: AIProviderKind?
  /// Heard goals the user removed, so a new reading doesn't bring them back.
  var removedGoals: [String]?
  /// Goals the plan was drafted for; goals added later still need one.
  var plannedGoals: Set<UUID>?
  var choices: [String: String] = [:]
  var notes: [String: String] = [:]
  /// In the user's priority order: first matters most.
  var goals: [DraftGoal] = []
  var planned = false
  var planByCoach = false
  var milestones: [DraftMilestone] = []
  var identity = ""
  var futureNote = ""
  var whenHard = ""
  /// The full season letter under the opening line (`identity`), paragraphs separated by blank lines.
  var letterBody: String?
  /// The letter voice the user picked on the questions step; nil lets the coach choose.
  var letterTone: LetterTone?
  /// Edited promise lines by goal; a missing entry uses the generated line.
  var promises: [UUID: String] = [:]
  var letterByCoach = false
  var drawSignature = true
  var signature = ""
  var typedByUser: Bool?
  var strokes: [SignatureStroke] = []
  var signedAt: Date?
  var plan: ChangeSet?
  var planKept = false
  var calendarNote: String?
  /// "Ask before sending" was answered once for the whole setup.
  var sendApproved = false
  /// The provider that answer was for; nil in older drafts, which ask again.
  var approvedProvider: AIProviderKind?
  var carry: [CarryChoice] = []
  var keepHabits = true
  var keepSetup = true
  var setupReset: Bool?
  /// What switching "Habits" or "Hours and blocking" off put away, for switching it back on.
  var archivedHabits: [UUID]?
  var setupBefore: SetupBefore?
  struct SetupBefore: Codable, Equatable {
    var workDays: Set<Int>, hours: WorkHours, focusStart: Int, focusEnd: Int, presets: [BlockPreset]
    init(_ s: AppSettings) {
      workDays = s.planner.workDays; hours = s.planner.hours
      focusStart = s.planner.deepWorkStartMinute; focusEnd = s.planner.deepWorkEndMinute
      presets = s.focus.presets
    }
  }
  var acceptedOver: Double?
  var plannedWeeks: Int?
  var plannedAnswers: [String: String]?
  var letterAsWritten: String?
  var letterWeeks: Int?
  /// First time: connections the user made in this setup (macOS may already have granted access).
  var calendarLinked = false
  var calendarChoiceMade: Bool?
  var remindersChoiceMade: Bool?
  var remindersLinked = false
  /// Free hours in the first week after work hours, events and blocks; nil until measured.
  var freeHours: Double?
  /// How full the first week is (Q1); nil = Ease in.
  var firstWeekFill: FirstWeekPlanner.Fill?
  /// The user accepted goals that need more than their free time.
  var overAccepted = false
  /// "Not doing this season" as typed, one per line; nil = untouched.
  var notDoing: String?
  /// Set times that aren't free; nil = none added.
  var commitments: [Commitment]?
  /// Windows of commitments the user took out again.
  var removedWindows: [UUID]?
  /// Past the welcome page.
  var welcomed: Bool?
  /// Records setup itself has saved: the only ones it may delete again.
  var committed: Set<UUID>?
  var span: Span?

  mutating func approveSending(to provider: AIProviderKind) {
    sendApproved = true
    approvedProvider = provider
  }
  func sendingApproved(to provider: AIProviderKind) -> Bool { sendApproved && approvedProvider == provider }

  var end: Date {
    if let span, span.start == start, span.weeks == weeks { return span.end }
    return AppCalendar.current.date(byAdding: .day, value: weeks * 7, to: start)!
  }
  var lastDay: Date { Season.lastDay(start: start, end: end) }
  var answeredCount: Int { questions.filter { answer(for: $0) != nil }.count }
  var minutesLeft: Int { OnboardingStep.allCases.filter { $0.rawValue >= step.rawValue }.reduce(0) { $0 + $1.minutes } }

  func answer(for q: InterviewQuestion) -> String? {
    let parts = [choices[q.prompt], notes[q.prompt]].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: ". ")
  }

  var keptGoals: [DraftGoal] { goals.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty } }
  var focusGoals: [DraftGoal] { keptGoals.filter { !$0.isSupportArea } }
  var neededHours: Double { Double(focusGoals.reduce(0) { $0 + $1.weekMinutes }) / 60 }
  func milestones(for goal: UUID) -> [DraftMilestone] { milestones.filter { $0.goalID == goal } }

  private var dates: String {
    "Season: \(weeks) weeks, \(TimeFormat.longDate(start, year: true)) to \(TimeFormat.longDate(lastDay, year: true)). "
      + "Today is \(TimeFormat.longDate(Date.now, year: true))."
  }

  /// What the coach reads to find the goals and its questions: only what the user wrote in this setup.
  var scanText: String {
    var lines = [dates]
    let carried = goals.filter(\.isCarried).map(\.title)
    if !carried.isEmpty { lines.append("Continuing from last season: " + carried.joined(separator: "; ") + ".") }
    lines.append("What I’d like to have achieved: " + ramble.trimmingCharacters(in: .whitespacesAndNewlines))
    return lines.joined(separator: "\n")
  }

  var words: String { ramble.trimmingCharacters(in: .whitespacesAndNewlines) }

  /// Another reading: the words, plus what the user already settled. `fresh` lets the coach title untouched goals again.
  func readingText(fresh: Bool) -> String {
    var lines = [scanText]
    let settled = keptGoals.filter { !$0.isCarried && (!$0.isUntouched || !milestones(for: $0.id).isEmpty || (!fresh && questionsFromCoach)) }.map(\.title)
    if !settled.isEmpty { lines.append("Goals already on my list. If one still fits, use exactly this title: " + settled.joined(separator: "; ") + ".") }
    if let gone = removedGoals, !gone.isEmpty { lines.append("Goals I removed, leave them out: " + gone.joined(separator: "; ") + ".") }
    for q in questions { if let a = answer(for: q) { lines.append("Already answered. Q: " + q.prompt + "\nA: " + a) } }
    return lines.joined(separator: "\n")
  }

  /// What the coach reads to draft the full plan: the scan text, answers, the user's order and free hours.
  var planText: String {
    var lines = [scanText]
    for q in questions { if let a = answer(for: q) { lines.append("Q: " + q.prompt + "\nA: " + a) } }
    let order = keptGoals.enumerated().map { "\($0.offset + 1). \($0.element.title)" + ($0.element.isSupportArea ? " (support area)" : "") }
    lines.append("My goals in order of importance:\n" + order.joined(separator: "\n"))
    if let free = freeHours { lines.append("Free for goals: about \(Int(free.rounded())) hours a week (my working days and hours, minus calendar events). Comfortable total for all goals: up to about \(Int((free * Defaults.comfortableShare).rounded())) hours a week.") }
    for g in focusGoals where g.weekCount > 0 {
      lines.append("\(g.title) in week one: \(g.weekCount) separate sessions of \(g.weekLength) minutes each.")
    }
    if let tone = letterTone { lines.append("Letter tone I chose: \(tone.rawValue) (\(tone.choice))") }
    return lines.joined(separator: "\n")
  }
}

// MARK: - Deterministic equivalents (AI off, or when the coach can't answer)

enum JourneyFallbacks {
  /// Turns the dump into goal rows without AI: one per sentence or line, at most eight. Long ones are shortened, never dropped.
  static func goals(from ramble: String) -> [DraftGoal] {
    let pieces = ramble.replacingOccurrences(of: "\n", with: ". ").components(separatedBy: ". ")
      .flatMap { $0.components(separatedBy: ";") }
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) }
      .filter { $0.count >= 2 }
      .map { text in
        guard text.count > 70 else { return text }
        let cut = text.prefix(70)
        return String(cut[..<(cut.lastIndex(of: " ") ?? cut.endIndex)]).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
      }
    var seen = Set<String>()
    return pieces.filter { seen.insert($0.lowercased()).inserted }.prefix(8).enumerated().map { i, text in
      let title = text.prefix(1).uppercased() + text.dropFirst()
      return DraftGoal(title: title, priority: i < 2 ? .must : .worth, colour: i % 8, kind: kind(for: title))
    }
  }

  /// A kind from the title's whole words (so "relationship" isn't "ship" and "upgrade" isn't "grade").
  /// Only a first guess: setup shows the kind and the user can change it.
  static func kind(for title: String) -> GoalKind {
    let words = Set(title.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "-" }.map(String.init))
    let lower = " " + title.lowercased() + " "
    func has(_ list: [String]) -> Bool { list.contains { $0.contains(" ") ? lower.contains($0) : words.contains($0) } }
    if has(["exam", "exams", "interview", "application", "apply", "test", "tests", "pass", "grade", "grades", "score", "certification", "certificate",
            "gcse", "gcses", "a-level", "a-levels", "sat", "ielts", "toefl", "gmat", "gre", "cfa", "bar exam", "finals"]) { return .outcome }
    if has(["ship", "launch", "build", "finish", "write", "release", "publish", "app", "website", "thesis", "show",
            "perform", "recital", "portfolio", "prototype"]) { return .project }
    if has(["marathon", "half-marathon", "rank", "win", "qualify", "compete", "personal best", "pb", "record"]) { return .stretch }
    if has(["keep", "maintain", "stay", "under", "inbox", "weight"]) { return .keepUp }
    return .standard
  }

  /// A first guess at hours a week when the coach isn't used.
  static func hours(for kind: GoalKind) -> Double {
    switch kind {
    case .outcome: 10
    case .project: 6
    case .stretch: 5
    case .keepUp: 2
    case .standard: 4
    }
  }

  /// Questions that make the plan realistic, without AI.
  static func questions(for goals: [DraftGoal]) -> [InterviewQuestion] {
    var out: [InterviewQuestion] = []
    for g in goals.filter({ !$0.isSupportArea }).prefix(3) {
      switch g.goalKind {
      case .outcome:
        out.append(InterviewQuestion(prompt: "“\(g.title)”: when is the exam or result?", options: [], goal: g.title))
        if !StarterPlans.hasNoSyllabus(g.title) { out.append(InterviewQuestion(prompt: "“\(g.title)”: how far through the material are you?", options: ["Not started", "About a quarter", "About half", "Mostly revising"], goal: g.title)) }
      case .project:
        out.append(InterviewQuestion(prompt: "“\(g.title)”: what does finished look like?", options: [], goal: g.title))
      default: break  // only questions whose answer changes the plan
      }
    }
    out.append(InterviewQuestion(prompt: "What usually stops you?", options: ["Low energy", "Phone and messages", "Unclear next step", "Too many commitments"]))
    return out
  }

  /// "When it gets hard" from the user's answer about obstacles.
  static func obstacle(from answer: String?) -> GoalObstacle? {
    let a = (answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !a.isEmpty else { return nil }
    let plan: String
    switch a.lowercased() {
    case let s where s.contains("energy"): plan = "Do 15 minutes, then stop."
    case let s where s.contains("phone") || s.contains("message"): plan = "Start a focus session with blocking on."
    case let s where s.contains("unclear"): plan = "Spend 5 minutes writing the next step as a task."
    default: plan = "Book the next free hour before accepting anything new."
    }
    return GoalObstacle(obstacle: a, plan: plan)
  }

  /// The AI-off letter, in the chosen voice (or one that suits the top goal). It is about the whole season; no goal is named.
  static func letter(goals: [DraftGoal], weeks: Int, end: Date, tone chosen: LetterTone?) -> SeasonLetter {
    let focus = goals.filter { !$0.isSupportArea }
    let tone = chosen ?? {
      switch focus.first?.goalKind {
      case .stretch?, .standard?, nil: return .want
      case .keepUp?: return .already
      default: return .prove
      }
    }()
    let month = end.formatted(.appDate.month(.wide))
    let when = "When it gets hard, I’ll do the smallest version instead of skipping."
    switch tone {
    case .prove:
      return SeasonLetter(identity: "This season I’m becoming someone who does the things other people only talk about.", body: """
        People will say I’m aiming high for \(weeks) weeks. Good. I didn’t choose this season because it was safe. I chose it because some part of me already knows who I can be, and this is where the rest of me catches up.

        I learn fast. I go all in. When I decide something, it moves. I’ve done hard things before, and I’ll do harder ones after this. This is just the next one.

        Every time I sit down to work, I’m proving something to myself. Every session, every rep, every small win: that’s the person I’m becoming, showing up early.

        By \(month) I’ll look back and wonder why I ever thought this was big.

        I’m ready. Let’s go.
        """, tone: .prove, whenHard: when)
    case .want:
      return SeasonLetter(identity: "I want all of it, and I’m done pretending I don’t.", body: """
        I want days I’m proud of when I turn the light off. I want the people I love to get the best of me. I want \(weeks) weeks that change what I think I’m capable of, for good.

        And I can have it. Not because it’ll be easy, but because I’m the kind of person who gets better every single week. A little sharper, a little faster, a little more sure. Compound that over a season and there’s no ceiling.

        This is the season I stop waiting to be ready and start acting like the person I’ve always known I could be. Confident. Locked in. Unstoppable when it counts.

        Whatever I aim at this season, I hit. Whatever I start, I finish.

        This is my season.
        """, tone: .want, whenHard: when)
    case .already:
      return SeasonLetter(identity: "I’m someone who makes big things happen. That’s already true.", body: """
        This season is just where everyone else gets to see it.

        I’m not hoping for a bigger life. I’m walking towards it, and every day I’m closer. I can feel it in how I start my mornings and in how I talk to myself when nobody’s listening.

        There’s something in me that doesn’t quit and doesn’t shrink. It’s what got me this far, and it’s what’s taking me further. \(weeks) weeks is plenty of time for someone like me.

        When \(month) comes, I won’t be surprised. I’ll be proud, and I’ll be hungry for whatever’s next.

        I can do anything I put my mind to. This season I’m putting my mind to everything.
        """, tone: .already, whenHard: when)
    }
  }

  /// One concrete promise per goal from its kind, hours and dates.
  static func promise(for g: DraftGoal, weeks: Int, start: Date) -> String {
    let hours = g.weeklyHours.map { "for " + TimeFormat.duration(hours: $0) + " a week" } ?? "every week"
    switch g.goalKind {
    case .outcome:
      let due = g.resultDue.map { " before \(TimeFormat.date($0))" } ?? ""
      return "Study \(g.title) \(hours)\(due)."
    case .project:
      return "Work on \(g.title) \(hours) until it’s finished."
    case .stretch:
      return "Work on \(g.title) \(hours)."
    case .keepUp:
      return "Keep \(g.title) steady, checking in every week."
    case .standard:
      if let t = g.target, !g.unit.isEmpty { return "Reach \(t.formatted()) \(g.unit) for \(g.title): work on it \(hours)." }
      return "Work on \(g.title) \(hours)."
    }
  }
}

extension InterviewQuestion {
  /// Says what the answer is for, or shows one.
  var placeholder: String {
    guard options.isEmpty else { return "Other" }
    if prompt.hasSuffix("what does finished look like?") { return "For example, website live or first 10 customers. This becomes the last milestone." }
    return prompt.hasSuffix("when is the exam or result?") ? "For example, 14 March" : "Answer"
  }
  /// The question without its goal, which the card already names above it.
  var shownPrompt: String {
    guard let goal, prompt.hasPrefix("“\(goal)”: ") else { return prompt }
    let rest = prompt.dropFirst(goal.count + 4)
    return rest.prefix(1).uppercased() + rest.dropFirst()
  }
}
