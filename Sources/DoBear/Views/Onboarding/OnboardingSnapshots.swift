import DoBearAI
import DoBearCore
import DoBearFocus
import DoBearPlanner
import SwiftUI

/// Fixture journeys for rendering each setup screen (`snapshots/onboarding-<n>.png`).
/// Fixture flows never touch disk, services or the coach.
@MainActor
enum OnboardingSnapshots {
  static func journeys() -> [(String, SeasonJourney, CoachSkill?)] {
    var j = SeasonJourney()
    let cal = AppCalendar.current
    j.start = cal.startOfDay(for: .now)
    j.coachChosen = true
    j.ramble = "Get 50 paying customers. Finish a 12-week strength programme. Pitch on stage at a founders’ night."
    j.freeHours = 18
    let customers = DraftGoal(title: "Get 50 paying customers", priority: .must, colour: 0, weeklyHours: 8, kind: .project)
    let strength = DraftGoal(title: "Finish a 12-week strength programme", priority: .must, colour: 1, weeklyHours: 3, kind: .project,
                         weekSessions: 3, sessionLength: 60, sessionDays: [2,4,6])
    let pitch = DraftGoal(title: "Pitch at a founders’ night", priority: .worth, colour: 2, weeklyHours: 5, kind: .stretch)
    j.goals = [customers, strength, pitch]
    j.scanned = true
    j.planned = true
    j.planByCoach = true
    j.questionsFromCoach = true
    j.questions = [
      InterviewQuestion(prompt: "How many customers pay today?", options: ["None yet", "1 to 10", "More than 10"], goal: customers.title),
      InterviewQuestion(prompt: "Is there a gym nearby?", options: ["Yes", "No"], goal: strength.title),
      InterviewQuestion(prompt: "When is the founders’ night?", options: [], goal: pitch.title)
    ]
    j.choices[j.questions[0].prompt] = "1 to 10"
    j.milestones = [
      DraftMilestone(goalID: customers.id, title: "First 10 paying customers", tasks: [DraftTask(title: "Call ten barbershops", minutes: 90)], weight: 40, dueWeek: 3),
      DraftMilestone(goalID: customers.id, title: "25 paying customers", tasks: [DraftTask(title: "Record a two-minute demo", minutes: 60)], weight: 60, dueWeek: 8),
      DraftMilestone(goalID: strength.id, title: "Four full weeks", tasks: [DraftTask(title: "Test the opening squat", minutes: 60)], weight: 100, dueWeek: 4),
      DraftMilestone(goalID: pitch.id, title: "Give the pitch", tasks: [DraftTask(title: "Ask how long the slot is", minutes: 30)], weight: 100, dueWeek: 9)
    ]
    j.letterTone = .prove
    let letter = JourneyFallbacks.letter(goals: j.keptGoals, weeks: j.weeks, end: j.lastDay, tone: j.letterTone)
    j.identity = letter.identity
    j.letterBody = letter.body
    j.strokes = [SignatureStroke(points: [0.05, 0.6, 0.1, 0.3, 0.15, 0.7, 0.2, 0.35, 0.27, 0.62, 0.33, 0.4, 0.4, 0.58, 0.5, 0.45, 0.62, 0.55, 0.75, 0.42])]

    var prefs = PlannerPreferences()
    prefs.hours = WorkHours(startMinute: 9 * 60, endMinute: 22 * 60)
    prefs.workDays = [1, 2, 3, 4, 5, 6, 7]
    let tasks = j.milestones.flatMap { m in m.tasks.map { TaskItem(id: $0.id, title: $0.title, goalId: m.goalID, estimateMinutes: $0.minutes) } }
    let input = PlanningInput(interval: DateInterval(start: j.start, duration: 7 * 86400), now: j.start, calendar: cal, preferences: prefs)
    j.plan = FirstWeekPlanner.planHours(input: input, budgets: j.goals.map { g in
      FirstWeekPlanner.GoalBudget(goalId: g.id, title: g.title, minutes: Int((g.weeklyHours ?? 0) * 60),
                                  tasks: tasks.filter { t in j.milestones.first { $0.goalID == g.id && $0.tasks.contains { $0.id == t.id } } != nil }, sessions: g.weekCount, days: g.sessionDays, timing: g.timing)
    })

    var out: [(String, SeasonJourney, CoachSkill?)] = []
    func at(_ step: OnboardingStep, _ tweak: (inout SeasonJourney) -> Void = { _ in }) -> SeasonJourney {
      var c = j; c.step = step; tweak(&c); return c
    }
    out.append(("01-start", at(.start) { $0.goals = []; $0.plan = nil }, nil))
    out.append(("01b-new-season", at(.start) { j in
      j.mode = .newSeason; j.seasonTitle = "Season 2"; j.goals = []; j.plan = nil
      j.carry = [CarryChoice(id: UUID(), title: "Get 50 paying customers", colour: 0, openMilestones: 2),
                 CarryChoice(id: UUID(), title: "Finish a 12-week strength programme", colour: 2, openMilestones: 1, action: .finish),
                 CarryChoice(id: UUID(), title: "Learn five good dinners", colour: 4, openMilestones: 0, action: .leave)]
    }, nil))
    out.append(("02-dream", at(.dream) { $0.goals = []; $0.plan = nil }, nil))
    out.append(("02a-thinking", at(.dream) { $0.goals = []; $0.plan = nil }, .seasonInterview))
    out.append(("03-questions", at(.questions) { $0.plan = nil; for i in $0.goals.indices { $0.goals[i].weeklyHours = nil } }, nil))
    out.append(("04-week", at(.week) { $0.plan = nil; for i in $0.goals.indices { $0.goals[i].weeklyHours = nil } }, nil))
    out.append(("05a-building", at(.goals) { $0.plan = nil }, .draftSeasonGoals))
    out.append(("05-goals", at(.goals) { $0.plan = nil; $0.overAccepted = true }, nil))
    out.append(("05c-redraft-one", at(.goals) { $0.plan = nil; $0.overAccepted = true }, .draftMilestones))
    out.append(("05b-time-check", at(.goals) { $0.plan = nil; $0.freeHours = 10 }, nil))
    out.append(("06-promise", at(.promise) { $0.plan = nil }, nil))
    out.append(("06b-promise-small", at(.promise) { draft in
      draft.plan = nil
      let extra = JourneyFallbacks.letter(goals: draft.keptGoals, weeks: draft.weeks, end: draft.lastDay, tone: .want)
      draft.letterBody = extra.body.components(separatedBy: "\n\n")[0] + "\n\n" + letter.body
      draft.drawSignature = false
      draft.signature = ""
    }, nil))
    out.append(("07-launch", at(.launch), nil))
    return out
  }

  /// Builds a static setup view for one fixture.
  static func view(_ journey: SeasonJourney, busy: CoachSkill?) -> some View {
    let flow = OnboardingFlow(journey: journey, fixture: true)
    flow.busySkill = busy
    if busy == .draftMilestones, journey.goals.count > 1 { flow.askingFor = [journey.goals[1].id] }
    flow.calendarState = .granted
    flow.calendars = [CalendarInfo(id: "w", title: "Work", sourceTitle: "iCloud", colorHex: "#5856D6", isWritable: true)]
    flow.apps = ["Safari", "Messages", "Slack", "Discord", "Spotify", "Steam", "WhatsApp", "Photos"].map {
      InstalledApp(id: "app." + $0, name: $0, icon: AppIcons.generic,
                   group: AppGroups.group(bundleID: "app." + $0, name: $0, category: nil))
    }
    return OnboardingView(flow: flow).environment(\.onboardingStatic, true)
  }

  /// Renders every setup screen with the harness's `render` function.
  static func renderAll(_ env: AppEnvironment, render: (String, AnyView) throws -> Void) throws {
    let saved = env.store.settings
    env.store.updateSettings { s in
      s.userName = DemoWorkspace.firstName
      s.ai.enabled = true
      s.ai.provider = .claudeCode
      s.planner.hours = WorkHours(startMinute: 9 * 60, endMinute: 22 * 60)
      s.focus.presets = [BlockPreset(name: "Deep work", apps: ["app.Discord", "app.Steam"], domains: ["reddit.com", "x.com"])]
    }
    for (name, journey, busy) in journeys() {
      try render("onboarding-" + name, AnyView(view(journey, busy: busy)))
    }
    env.store.updateSettings { $0 = saved }
  }
}
