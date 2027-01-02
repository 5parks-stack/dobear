import SwiftUI
import DoBearCore
import DoBearPlanner
import DoBearAI

/// Reviews (round 8): receive first (read-only, visual), then reflect and plan at the end.
enum ReviewPhase { case receive, reflect }

struct DailyReviewView: View {
    var phase: ReviewPhase = .receive
    var body: some View { ReviewFlow(weekly: false, initialPhase: phase) }
}
/// The weekly review's "How was the workload?".
enum Workload: String, CaseIterable {
    case overextended = "Too much work"
    case depleted = "Low energy"
    case misaligned = "Wrong work"
    case fine = "Fine"
}

struct WeeklyReviewView: View {
    var phase: ReviewPhase = .receive
    var workload: Workload?
    var body: some View { ReviewFlow(weekly: true, initialPhase: phase, workload: workload) }
}

/// Read-only numbers for one review period. Pure values; every ratio is guarded.
@MainActor struct ReviewDigest {
    struct Day { let date: Date; let planned: Double; let done: Double }
    struct GoalLine { let goal: Goal; let progress: GoalProgress }
    struct HabitLine { let habit: Habit; let days: [HabitMark] }
    enum HabitMark { case met, missed, open, off }

    let days: [Day]
    let plannedHours, doneHours, focusHours: Double
    let completion: Double?
    /// "6 of 6 blocks so far".
    let completionDetail: String?
    let goals: [GoalLine]
    let milestones: [Milestone]
    let pins: [Milestone]
    let summary: WeeklyReview.Summary
    let wins: [TaskItem]
    let topThingIDs: Set<UUID>
    let slipped: [TaskItem]
    let energy: [(EnergyTag, Int)]
    let habits: [HabitLine]
    /// Open work still running or to come in the period, one block per task, in order. Habits have their own card.
    let later: [Block]
    /// Every block still to come, a task's second sitting included.
    let aheadCount: Int
    /// When each unfinished task is next booked after the period; missing when it isn't.
    let nextBooked: [UUID: Date]

    init(env: AppEnvironment, store: DataStore, period: DateInterval, weekly: Bool) {
        let cal = env.calendar, now = AppClock.now
        // A day's review is one day, even when its hours run past midnight.
        var dayList: [Date] = weekly ? [] : [cal.startOfDay(for: period.start)]
        var cursor = cal.startOfDay(for: period.start)
        while weekly, cursor < period.end, dayList.count < 7 {
            dayList.append(cursor)
            guard let next = cal.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        let blocks = store.blocks(in: period).filter { !$0.isDeleted && $0.end > $0.start }
        let dayRanges = !weekly ? [period] : dayList.map { DateInterval(start: $0, end: cal.date(byAdding: .day, value: 1, to: $0) ?? $0.addingTimeInterval(86400)) }
        // Round 2: "done" is the time credited that day (ticked = allocated, partial = focused), as in goal progress.
        let done = Analytics.creditedHours(goal: nil, blocks: store.blocks, sessions: store.sessions, tasks: store.tasks, ranges: dayRanges)
        days = zip(dayList, zip(dayRanges, done)).map { Day(date: $0, planned: Figures.plannedHours(blocks, in: $1.0), done: $1.1) }
        plannedHours = days.reduce(0) { $0 + $1.planned }
        doneHours = days.reduce(0) { $0 + $1.done }
        // Real focus only: time credited by ticking a block without focusing isn't focus (same rule as Insights).
        focusHours = TimeCredit.focusHours(store.sessions, in: period)
        let summary = WeeklyReview.summary(tasks: store.tasks, blocks: blocks, milestones: store.milestones, period: period, now: now, calendar: cal)
        self.summary = summary
        completion = summary.completion
        completionDetail = summary.completed.detail(soFar: now < period.end)

        let season = env.displayedSeason?.id
        // Every live goal of the season, open ones first (no silent cap).
        goals = store.goals.filter { !$0.isDeleted && !$0.archived && (season == nil || $0.seasonId == season) }
            .sorted { ($0.isCompleted ? 1 : 0, $0.title) < ($1.isCompleted ? 1 : 0, $1.title) }
            .map { GoalLine(goal: $0, progress: GoalProgress(goal: $0, env: env)) }
        pins = weekly ? WeeklyReview.pins(goals: store.goals, milestones: store.milestones, seasonID: season) : []
        milestones = weekly ? summary.milestones : []
        let tasks = store.tasks.filter { !$0.isDeleted }
        let inPeriod = { (d: Date?) in d.map { $0 >= period.start && $0 < period.end } ?? false }
        wins = summary.wins
        topThingIDs = Set(tasks.filter { inPeriod($0.topThingDay) }.map(\.id))
        let scheduled = Set(blocks.compactMap(\.taskId))
        slipped = summary.slipped
        let habitTasks = Set(tasks.filter { $0.habitId != nil }.map(\.id))
        let ahead = blocks.filter { !$0.kind.isReservation && $0.completedAt == nil && $0.end > now && period.includes($0.start) }.sorted { $0.start < $1.start }
        aheadCount = ahead.count
        // A week lists a missed task once, as missed, with the day it's booked again.
        var seen = weekly ? Set(summary.slipped.map(\.id)) : []
        later = ahead.filter { b in b.taskId.map { !habitTasks.contains($0) && seen.insert($0).inserted } ?? true }
        nextBooked = store.blocks.filter { !$0.isDeleted && !$0.kind.isReservation && $0.completedAt == nil && $0.start >= (weekly ? now : max(period.end, now)) }
            .reduce(into: [:]) { found, b in if let id = b.taskId { found[id] = min(found[id] ?? b.start, b.start) } }
        let touched = tasks.filter { scheduled.contains($0.id) || inPeriod($0.completedAt) }
        energy = EnergyTag.allCases.map { tag in (tag, touched.filter { $0.energy == tag }.count) }

        let today = cal.startOfDay(for: env.todayWorkDay)
        habits = store.habits.filter { !$0.archived }.map { h in
            let auto = env.habitAuto(h)
            return HabitLine(habit: h, days: dayList.map { d in
                if HabitStats.isMet(h, value: HabitStats.value(h, on: d, auto: auto)) { return .met }
                if h.skips.contains(d) || !HabitStats.isDue(h, on: d, calendar: cal) { return .off }
                return d >= today ? .open : .missed
            })
        }
    }
}

extension ReviewDigest {
    /// Makes `top` the day's only Top Thing.
    static func setTop(_ top: UUID?, on day: Date, in tasks: inout [TaskItem], calendar: Calendar) {
        for i in tasks.indices where !tasks[i].isDeleted {
            let was = tasks[i].topThingDay.map { calendar.isDate($0, inSameDayAs: day) } == true
            guard tasks[i].id == top || was else { continue }
            tasks[i].topThingDay = tasks[i].id == top ? day : nil
            tasks[i].updatedAt = AppClock.now
        }
    }
}

/// What was written in a review that was closed without saving. It's there again when the review opens, until DoBear quits.
@MainActor struct ReviewDraft: Equatable {
    static var kept: [String: ReviewDraft] = [:]
    var reflection = "", antiGoal = "", advice = "", summary = ""
    var notDoing: String?
    var ratings: [UUID: GoalRating] = [:]
    var energy: [UUID: EnergyTag] = [:]
    var recovery: Workload?
}

private struct ReviewFlow: View {
    let weekly: Bool
    @EnvironmentObject var env: AppEnvironment
    @EnvironmentObject var store: DataStore
    @StateObject private var request = CoachUIRequest()
    @State private var date = AppClock.now
    @State private var phase: ReviewPhase
    @State private var ratings: [UUID: GoalRating] = [:]
    @State private var energy: [UUID: EnergyTag] = [:]
    @State private var reflection = ""
    @State private var antiGoal = ""
    /// The "Not doing this season" box while it's open; nil shows the saved list.
    @State private var notDoing: String?
    @State private var recovery: Workload?

    @State private var summary = ""
    @State private var advice = ""
    @State private var planStatus = ""
    @State private var proposalID: UUID?
    @State private var top: UUID?
    @State private var recurring = false
    /// The win filled in for them, which isn't something they wrote.
    @State private var prefilled = ""
    @State private var saved = false
    /// The step that asked for the plan or Coach's words, which is where they show.
    @State private var askedOn: ReviewPhase = .reflect

    init(weekly: Bool, initialPhase: ReviewPhase, workload: Workload? = nil) {
        self.weekly = weekly
        _recovery = State(initialValue: workload)
        _phase = State(initialValue: initialPhase)
    }

    /// The week under review, or the work day under review (After midnight setting honoured).
    private var period: DateInterval {
        weekly ? env.calendar.dateInterval(of: .weekOfYear, for: date)! : store.settings.planner.today(at: date, calendar: env.calendar)
    }
    /// What "plan next" plans: next week, or the next working day that isn't a rest day (not simply tomorrow,
    /// which may be a day off).
    private var next: DateInterval {
        if weekly { return env.calendar.dateInterval(of: .weekOfYear, for: period.end)! }
        return env.planner.interval(.nextWorkDay(after: date))
    }
    private var periodName: String { !weekly ? "Today" : period.contains(AppClock.now) ? "This week" : "Last week" }
    /// The next week, "Tomorrow", or the day's name when the next working day is further away.
    private var nextName: String {
        if weekly { return next.contains(AppClock.now) ? "This week" : "Next week" }
        let anchor = store.settings.planner.anchorDay(containing: date, calendar: env.calendar)
        let tomorrow = env.calendar.date(byAdding: .day, value: 1, to: anchor)!
        let nextDay = env.calendar.startOfDay(for: next.start.addingTimeInterval(1))
        return env.calendar.isDate(nextDay, inSameDayAs: tomorrow) ? "Tomorrow" : TimeFormat.weekday(nextDay, wide: true)
    }
    private var tasks: [TaskItem] {
        let ids = Set(store.blocks(in: period).compactMap(\.taskId))
        return store.tasks.filter { ids.contains($0.id) || ($0.completedAt.map { $0 >= period.start && $0 < period.end } ?? false) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Hairline()
            ScrollView {
                Group {
                    if phase == .receive {
                        VStack(alignment: .leading, spacing: 18) {
                            ReceiveSection(digest: ReviewDigest(env: env, store: store, period: period, weekly: weekly), weekly: weekly)
                            reflectionSection
                        }
                    } else if weekly { nextWeekSection } else { nextDaySection }
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 28).padding(.vertical, 22)
            }
            .id(phase)
            Hairline()
            footer
        }
        .frame(minWidth: 500, idealWidth: 860, minHeight: 440, idealHeight: 720)
        .background(Theme.canvas)
        .modifier(CoachRequestPresentation(request: request))
        .onExitCommand { env.sheet = nil }
        .onAppear {
            if weekly {
                date = ReviewSchedule.reviewedWeekDate(now: AppClock.now, prefs: store.settings.planner,
                                                       reflections: store.reflections, calendar: env.calendar)
            } else {
                date = ReviewSchedule.reviewedDayDate(now: AppClock.now, prefs: store.settings.planner, calendar: env.calendar)
            }
            top = store.tasks.first { $0.topThingDay.map { env.calendar.isDate($0, inSameDayAs: next.start) } == true }?.id
            if !weekly, reflection.isEmpty,
               let win = ReviewPrefill.win(tasks: store.tasks, day: period.start, calendar: env.calendar) { reflection = win; prefilled = win }
            if let old = ReviewDraft.kept[draftKey] { restore(old) }
        }
        .onDisappear { ReviewDraft.kept[draftKey] = saved || draft == ReviewDraft() ? nil : draft }
    }

    private var draftKey: String { "\(weekly)-\(period.start.timeIntervalSince1970)-\(ObjectIdentifier(store))" }
    private var draft: ReviewDraft {
        ReviewDraft(reflection: reflection == prefilled ? "" : reflection, antiGoal: antiGoal, advice: advice, summary: summary,
                    notDoing: notDoing, ratings: ratings, energy: energy, recovery: recovery)
    }
    private func restore(_ d: ReviewDraft) {
        if !d.reflection.isEmpty { reflection = d.reflection }
        antiGoal = d.antiGoal; advice = d.advice; summary = d.summary; notDoing = d.notDoing
        ratings = d.ratings; energy = d.energy; recovery = recovery ?? d.recovery
        askedOn = .receive
    }

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(weekly ? "Weekly review" : "Daily review").font(Theme.Font.title).foregroundStyle(Theme.ink)
                Text(weekly
                     ? TimeFormat.dateRange(period.start, period.end.addingTimeInterval(-1))
                     : TimeFormat.longDay(period.start))
                    .font(Theme.Font.caption).foregroundStyle(Theme.muted)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            SegmentedPills(values: [ReviewPhase.receive, .reflect], selection: $phase) { $0 == .receive ? periodName : nextName }.fixedSize()
            IconButton("xmark", label: "Close", size: 26) { env.sheet = nil }
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
    }

    private var footer: some View {
        HStack {
            if phase == .reflect { Button("Back") { phase = .receive }.buttonStyle(.ds(.secondary)) }
            Spacer()
            if phase == .receive {
                Button("Next") { withAnimation(DS.animation(Theme.Motion.snappy)) { phase = .reflect } }
                    .buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction)
            } else {
                Button("Save review") { save() }.buttonStyle(.ds(.primary)).keyboardShortcut(.defaultAction).disabled(request.busy)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
    }

    // MARK: Reflect

    private var prompts: some View {
        HStack(spacing: 6) {
            ForEach(["Win", "Blocker", "Lesson"], id: \.self) { prompt in
                Button(prompt) { insert(prompt) }.buttonStyle(.ds(.secondary))
            }
        }
    }

    private var reflectionBox: some View {
        TextField("A win, a blocker, a lesson…", text: $reflection, axis: .vertical)
            .textFieldStyle(.plain).font(Theme.Font.bodyLarge).lineLimit(2...10).padding(12)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous).strokeBorder(Theme.line))
    }

    /// The end of the first step: how it went, in words and per goal.
    private var reflectionSection: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: weekly ? "How did the week go?" : "How did today go?")
                    Spacer()
                    prompts
                }
                reflectionBox
                if store.settings.ai.enabled {
                    HStack(spacing: 8) {
                        summariseButton
                        if weekly {
                            Button("Get advice from Coach") {
                                askedOn = .receive
                                request.prepare(.reviewAdvice, env: env, interval: period, review: answers) { advice = Self.text($0) }
                            }.buttonStyle(.ds(.secondary)).disabled(request.busy)
                        }
                    }
                }
                if askedOn == .receive { outcome }
            }
            if weekly { GoalKindReviewCard(period: period) } else { checkIn }
        }
    }

    /// The daily review's second step: the next working day. Its Top Thing first, then what it already holds, then the plan.
    private var nextDaySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Card(padding: 12) {
                HStack {
                    Image(systemName: "star.fill").font(Theme.Font.topThingStar).foregroundStyle(Theme.topThingText)
                    Text("Top Thing").font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
                    Spacer()
                    topThingMenu.frame(maxWidth: 300, alignment: .trailing)
                }
            }
            TomorrowCommitmentCard(input: snapshot(next), top: top) { askedOn = .reflect; propose($0) }
                .disabled(request.busy || store.pendingChangeSet != nil)
            NextDayList(day: next)
            planButtons
            if askedOn == .reflect { outcome }
            UnlinkedTasksRow()
            if !store.tasks.contains(where: { $0.tags.contains("daily-sync-routine") }) {
                Toggle("Book 5 minutes for this review every day", isOn: $recurring).font(Theme.Font.ui).toggleStyle(.switch).controlSize(.small)
            }
        }
    }

    /// What Coach said and the changes waiting to be kept, on the step that asked.
    @ViewBuilder private var outcome: some View {
        if request.busy { CoachThinking(coach: env.coach) }
        ForEach([advice, summary].filter { !$0.isEmpty }, id: \.self) { coachText($0) }
        if !planStatus.isEmpty { Text(planStatus).font(Theme.Font.body).foregroundStyle(Theme.muted) }
        if let plan = store.pendingChangeSet, plan.id == proposalID { ProposalReview(proposal: plan) }
    }

    private var summariseButton: some View {
        Button {
            askedOn = .receive
            request.prepare(weekly ? .weeklyReviewSummary : .dailyReviewSummary, env: env, interval: period, review: answers) {
                summary = Self.text($0)
                if let fixes = CoachPlanHygiene.effective($0.changeSet) { propose(fixes) }
            }
        } label: { HStack(spacing: 6) { CoachMark(size: 13); Text("Summarise with Coach") } }
            .buttonStyle(.ds(.secondary)).disabled(request.busy)
    }

    /// The weekly review's second step: how heavy next week should be, what it already holds, then the plan.
    private var nextWeekSection: some View {
        let digest = ReviewDigest(env: env, store: store, period: period, weekly: true)
        return VStack(alignment: .leading, spacing: 14) {
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: "How was the workload?")
                    // Picking the same answer again clears it.
                    SegmentedPills(values: Workload.allCases.map(Optional.some), selection: Binding(
                        get: { recovery }, set: { recovery = $0 == recovery ? nil : $0 })) { $0?.rawValue ?? "" }
                        .fixedSize().accessibilityLabel("How was the workload?")
                    checkInAction
                }
            }
            if !digest.pins.isEmpty { PinnedMilestones(pins: digest.pins) }
            NextWeekLoad(week: next, name: nextName)
            planButtons.disabled(reviewing)
            if digest.slipped.count + digest.summary.missedSessions.count >= 2 { WeeklyAdjustment() }
            if askedOn == .reflect { outcome }
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 10) {
                    let limits = env.displayedSeason?.limits ?? []
                    HStack {
                        SectionHeader(title: "Not doing this season")
                        Spacer()
                        if notDoing == nil, !limits.isEmpty {
                            Button("Edit") { notDoing = limits.joined(separator: "\n") }.buttonStyle(.ds(.ghost))
                        }
                    }
                    if notDoing != nil || limits.isEmpty {
                        NotDoingField(text: Binding(get: { notDoing ?? "" }, set: { notDoing = $0 }), titled: false)
                    } else {
                        ForEach(limits.indices, id: \.self) { i in
                            Text("• " + limits[i]).font(Theme.Font.body).foregroundStyle(Theme.ink2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !limits.isEmpty {
                        Text("Did you stick to it?").font(Theme.Font.bodyMedium)
                        TextField("Optional", text: $antiGoal, axis: .vertical)
                            .textFieldStyle(.plain).lineLimit(2...6).padding(10)
                            .background(Theme.surface2, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    /// Tomorrow's Top Thing: up to five suggestions first (goals behind, next milestones, overdue), then every open
    /// task under Other.
    private var topThingMenu: some View {
        var seen = Set<UUID>()
        var suggested: [TaskItem] = []
        while suggested.count < 5, let s = TopThingLogic.suggest(env, exclude: seen, on: next.start), let t = store.task(s.taskId) {
            seen.insert(t.id)
            suggested.append(t)
        }
        let open = store.tasks.filter { !$0.isDone && $0.habitId == nil }.sorted { $0.title.lowercased() < $1.title.lowercased() }
        let current = top.flatMap { store.task($0) }
        let shown = current?.title.menuTitle(40)
        return Menu {
            ForEach(suggested) { t in Button(t.title) { top = t.id } }
            if !suggested.isEmpty { Divider() }
            Menu("Other") { ForEach(open) { t in Button(t.title) { top = t.id } } }
            Button("None") { top = nil }
        } label: {
            menuLabel(shown ?? "Pick one")
        }
        .menuStyle(.button).buttonStyle(.ds(.secondary, size: .small))
        .fixedSize()
        .accessibilityLabel("Top Thing")
    }

    /// A drop-down's face: the app's button style draws no arrow of its own.
    private func menuLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Image(systemName: "chevron.down").font(Theme.Font.chevron)
        }
    }

    /// Goals this day touched: a block, a finished task or a focus session in the period.
    private var touchedGoals: Set<UUID> {
        let ids = Set(tasks.compactMap(\.goalId))
        let blocks = Set(store.blocks(in: period).compactMap(\.goalId))
        let focused = Set(store.sessions.filter { $0.start >= period.start && $0.start < period.end }.compactMap(\.goalId))
        return ids.union(blocks).union(focused)
    }

    /// Daily check-in: rate only the active standard goals today touched; keep-up goals take their value here; a
    /// "Stuck" rating shows the goal's if–then plan or "I'm stuck" on its next task. Energy per task is folded away.
    @ViewBuilder private var checkIn: some View {
        let season = store.goals.filter { (env.displayedSeason == nil || $0.seasonId == env.displayedSeason?.id)
            && !$0.isCompleted && !$0.isPaused }
        let touched = touchedGoals
        let goals = season.filter { $0.goalKind == .standard && touched.contains($0.id) }
        let keepUps = season.filter { $0.goalKind == .keepUp }
        if !goals.isEmpty || !keepUps.isEmpty || !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Check-in")
                ForEach(goals) { g in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            GoalDot(goal: g)
                            Text(g.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer()
                            // Picking the same answer again clears it.
                            SegmentedPills(values: GoalRating.allCases.map(Optional.some), selection: Binding(
                                get: { ratings[g.id] }, set: { ratings[g.id] = $0 == ratings[g.id] ? nil : $0 }), size: .small) {
                                $0?.rawValue.capitalized ?? ""
                            }.fixedSize().layoutPriority(1).accessibilityLabel(g.title)
                        }.frame(height: 30)
                        if ratings[g.id] == .stuck { StuckHint(goal: g) }
                    }
                }
                ForEach(keepUps) { g in GoalKindReviewRow(goal: g, period: period) }
                if !tasks.isEmpty {
                    DisclosureGroup("How each task felt") {
                        ForEach(tasks) { t in
                            HStack {
                                Text(t.title).font(Theme.Font.ui).foregroundStyle(Theme.ink2).lineLimit(1)
                                Spacer()
                                SegmentedPills(values: EnergyTag.allCases.map(Optional.some), selection: Binding(
                                    get: { energy[t.id] ?? t.energy }, set: { energy[t.id] = $0 }), size: .small) {
                                    $0?.displayName ?? ""
                                }.fixedSize().layoutPriority(1).accessibilityLabel(t.title)
                            }.frame(height: 30)
                        }
                    }
                    .font(Theme.Font.uiMedium)
                }
            }
        }
    }

    /// What each workload answer can change about next week. Every one is reviewed before it happens.
    @ViewBuilder private var checkInAction: some View {
        Group {
            switch recovery {
            case .overextended:
                Button("Lighten next week") {
                    checkIn(env.planner.lighten(next, after: weekMinutes), none: "Next week is already lighter.")
                }.buttonStyle(.ds(.secondary))
            case .depleted:
                let booked = EveningOff.isBooked(store.blocks, in: next)
                Button(booked ? "Evening off booked" : "Book an evening off") {
                    checkIn(env.planner.eveningOff(next), none: "No free evening next week.")
                }.buttonStyle(.ds(.secondary)).disabled(booked)
            case .misaligned:
                let goals = store.goals.filter { $0.seasonId == env.displayedSeason?.id && !$0.isDeleted && !$0.archived && !$0.isCompleted && !$0.isPaused }
                if !goals.isEmpty {
                    Menu {
                        ForEach(goals) { goal in Button(goal.title) { pause(goal) } }
                    } label: {
                        menuLabel("Pause a goal")
                    }.menuStyle(.button).buttonStyle(.ds(.secondary, size: .small)).fixedSize()
                }
            case .fine, nil:
                EmptyView()
            }
        }
        .disabled(request.busy || reviewing)
    }

    /// A suggestion made here is still open, so the next one would replace it unseen.
    private var reviewing: Bool { proposalID != nil && store.pendingChangeSet?.id == proposalID }

    /// DoBear work booked in the week under review: what "Too much work" was too much of.
    private var weekMinutes: Int { WeekLoad.minutes(store.blocks, in: period) }

    private func checkIn(_ changes: ChangeSet?, none: String) {
        askedOn = .reflect
        guard let changes, !changes.isEmpty else { planStatus = none; return }
        propose(changes)
    }

    private func pause(_ goal: Goal) {
        askedOn = .reflect
        let freed = env.planner.clear(goal: goal, from: next)
        GoalKindFlow.pause(goal, true, store: store)
        if freed.isEmpty { planStatus = "Paused " + goal.title + "." } else { propose(freed) }
    }

    /// "next week", "this week", "tomorrow" or a day's own name.
    private var planName: String { weekly || nextName == "Tomorrow" ? nextName.lowercased() : nextName }

    private var planButtons: some View {
        FlowLayout(spacing: 8) {
            Button("Plan " + planName) { askedOn = .reflect; propose(localPlan()) }
                .buttonStyle(.ds(.secondary)).disabled(!weekly && reviewing)
            if weekly, store.settings.ai.enabled {
                Button { askedOn = .reflect; request.prepare(.planWeek, env: env, interval: next, review: answers) {
                    planStatus = $0.message
                    propose(nextWeek(base: CoachPlanHygiene.effective($0.changeSet) ?? ChangeSet(source: .ai, title: "Plan for next week", ops: [])))
                } } label: { HStack(spacing: 6) { CoachMark(size: 13); Text("Plan " + planName + " with Coach") } }
                    .buttonStyle(.ds(.secondary)).disabled(request.busy)
            }
        }
    }

    /// What the user has written so far, saved or not, for the Coach.
    private var answers: [ReviewAnswer] {
        guard weekly else { return [ReviewAnswer("How did today go?", reflection)].filter { !$0.answer.isEmpty } }
        return [ReviewAnswer("How did the week go?", reflection), ReviewAnswer("Did you stick to your Not doing list?", antiGoal),
                ReviewAnswer("How did the workload feel?", recovery?.rawValue ?? "")].filter { !$0.answer.isEmpty }
    }

    /// The Coach's words, then each suggestion on its own line.
    private static func text(_ result: SkillResult) -> String {
        ([result.message] + result.recommendations.map { "• " + $0 }).joined(separator: "\n\n")
    }

    private func coachText(_ text: String) -> some View {
        Text(text).font(Theme.Font.ui).foregroundStyle(Theme.ink).textSelection(.enabled).padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.accentSurface, in: RoundedRectangle(cornerRadius: Theme.Radius.card, style: .continuous))
    }

    private func insert(_ prompt: String) {
        let line = prompt + ": "
        if reflection.isEmpty { reflection = line } else { reflection += (reflection.hasSuffix("\n") ? "" : "\n") + line }
    }

    private func snapshot(_ range: DateInterval) -> PlanningInput {
        var input = env.plannerInput
        input.interval = range
        // The Top Thing picked here is only stored on Save, so the plan is told about it.
        if !weekly { ReviewDigest.setTop(top, on: next.start, in: &input.tasks, calendar: env.calendar) }
        return input
    }

    private func localPlan() -> ChangeSet {
        let service = PlannerService(preferences: store.settings.planner, calendar: env.calendar, now: AppClock.now) { snapshot($0) }
        if weekly { return nextWeek(base: nil) }
        var plan = service.plan(.range(next), .dayAhead).changeSet
        plan.title = nextName + "’s plan"
        return plan
    }

    /// The Coach's plan or DoBear's own, topped up to each goal's weekly hours and kept lighter after "Too much work".
    private func nextWeek(base: ChangeSet?) -> ChangeSet {
        env.planner.week(next, seasons: store.data.seasons, base: base, lighterThan: recovery == .overextended ? weekMinutes : nil)
    }

    private func propose(_ changes: ChangeSet) {
        planStatus = changes.isEmpty ? "No schedule changes suggested." : changes.summary
        if !changes.isEmpty { proposalID = changes.id; env.proposeChangeSet(changes, whole: true) }
    }

    private func save() {
        let tomorrow = next.start
        var tags = energy
        for t in tasks where tags[t.id] == nil { tags[t.id] = t.energy }
        var weeklyText = WeeklyReview.reflection(reflection, antiGoal: antiGoal)
        if let recovery {
            weeklyText = [weeklyText, ["Workload", recovery.rawValue].joined(separator: " · ")]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
        }
        let entry = Reflection(kind: weekly ? .weekly : .daily, date: date,
                               text: weekly ? weeklyText : reflection,
                               goalRatings: ratings, energy: tags)
        let before = weekly ? Achievements.earned(store.data, through: AppClock.now, calendar: env.calendar) : []
        store.mutate { data in
            data.reflections.append(entry)
            for text in [advice, summary] where !text.isEmpty {
                data.reflections.append(Reflection(kind: .note, date: date, text: text, writtenByCoach: true))
            }
            if weekly, let notDoing, let id = env.displayedSeason?.id, let i = data.seasons.firstIndex(where: { $0.id == id }) {
                let limits = Season.limits(from: notDoing)
                if limits != data.seasons[i].limits { data.seasons[i].notDoing = limits; data.seasons[i].updatedAt = AppClock.now }
            }
            guard !weekly else { return }
            for i in data.tasks.indices where !data.tasks[i].isDeleted {
                let id = data.tasks[i].id
                if let value = energy[id] { data.tasks[i].energy = value; data.tasks[i].updatedAt = AppClock.now }
            }
            ReviewDigest.setTop(top, on: tomorrow, in: &data.tasks, calendar: env.calendar)
            if recurring && !data.tasks.contains(where: { !$0.isDeleted && $0.tags.contains("daily-sync-routine") }) {
                data.tasks.append(TaskItem(title: "Daily review", estimateMinutes: 5, tags: ["daily-sync-routine"],
                                           routine: FlexibleRoutine(timesPerWeek: 7, minutes: 5)))
            }
        }
        saved = true
        env.sheet = nil
        let fourth = weekly && !before.contains { $0.id == .reviews }
            && Achievements.earned(store.data, through: AppClock.now, calendar: env.calendar).contains { $0.id == .reviews }
        let title = weekly ? "Weekly review saved" : "Daily review saved"
        CompletionMoment.show(fourth ? title + " · Four review weeks" : title,
                              key: "review-\(weekly)-\(period.start)")
    }
}

/// Under a goal rated "Stuck": the goal's first if–then plan, else "I'm stuck" on its next open task (in place, so the
/// review stays open). Nothing when the goal has neither.
private struct StuckHint: View {
    let goal: Goal
    @EnvironmentObject var store: DataStore
    @State private var open = false
    var body: some View {
        let plan = (goal.obstacles ?? []).first { !$0.plan.trimmingCharacters(in: .whitespaces).isEmpty }
        let next = store.tasks.filter { $0.goalId == goal.id && !$0.isDone && $0.habitId == nil }
            .min { ($0.dueDate ?? .distantFuture, $0.createdAt) < ($1.dueDate ?? .distantFuture, $1.createdAt) }
        if let plan {
            Text("Your plan: " + (plan.obstacle.isEmpty ? plan.plan : "if \(plan.obstacle), then \(plan.plan)"))
                .font(Theme.Font.body).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 28)
        } else if let next {
            Button("I’m stuck on \(next.title)") { open = true }
                .buttonStyle(.ds(.secondary, size: .small)).padding(.leading, 28)
                .popover(isPresented: $open, arrowEdge: .bottom) { TaskUnblockView(task: next) }
        }
    }
}

// MARK: - Receive (read-only)

private struct ReceiveSection: View {
    let digest: ReviewDigest
    let weekly: Bool

    @EnvironmentObject private var store: DataStore
    @EnvironmentObject private var env: AppEnvironment
    @State private var compact = false
    @State private var showAll = false

    private var columns: AnyLayout {
        compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(weekly ? digest.summary.verdict : dayLine)
                .font(Theme.Font.title).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if weekly || digest.plannedHours > 0 || digest.doneHours > 0 { glance }
            dayLists
            if weekly && !digest.goals.isEmpty { goalsCard }
            if weekly && !digest.milestones.isEmpty { milestonesCard }
            if weekly {
                columns {
                    if digest.energy.reduce(0, { $0 + $1.1 }) >= 3 { energyCard }
                    if !digest.habits.isEmpty { habitsCard }
                }
            } else if !dueHabits.isEmpty { todayHabits }
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < 680 } action: { compact = $0 }
    }

    // Week at a glance: big numbers + planned vs done bars.
    private var glance: some View {
        Card(padding: 18) {
            if weekly {
                columns {
                    VStack(alignment: .leading, spacing: 16) {
                        BigStat(value: hours(digest.doneHours), unit: "of " + hours(digest.plannedHours), label: "Time done")
                        BigStat(value: hours(digest.focusHours), unit: "", label: "Focus")
                        // The whole week, blocks still to come included: a percentage of the days so far read as a finished week.
                        BigStat(value: "\(digest.summary.completed.done)", unit: "of \(digest.summary.completed.total + digest.aheadCount)", label: "Blocks done")
                    }
                    .frame(minWidth: 170, alignment: .leading)
                    PlannedDoneChart(days: digest.days)
                }
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 40) {
                        BigStat(value: hours(digest.doneHours), unit: digest.plannedHours > 0 ? "of " + hours(digest.plannedHours) + " planned" : "", label: "Time done")
                        if digest.focusHours > 0 { BigStat(value: hours(digest.focusHours), unit: "", label: "Focus") }
                    }
                    if digest.plannedHours > 0 {
                        StackedBar(segments: [(digest.doneHours, Theme.ok), (max(0, digest.plannedHours - digest.doneHours), Theme.planned)], height: 10)
                    }
                }
            }
        }
    }

    // MARK: One day

    private var doneCount: Int { digest.wins.count + digest.summary.doneSessions.count }
    private var missedCount: Int { digest.slipped.count + digest.summary.missedSessions.count }
    private var dayLine: String { WeeklyReview.dayLine(done: doneCount, ahead: digest.later.count, missed: missedCount) }

    /// Done beside not done. Ticking works from here, for anything finished but never ticked.
    @ViewBuilder private var dayLists: some View {
        if doneCount + missedCount + digest.later.count > 0 {
            columns {
                dayCard("Done", count: doneCount, empty: "Nothing ticked yet.") {
                    ForEach(digest.wins.prefix(shown)) { t in
                        DayRow(title: t.title, note: digest.topThingIDs.contains(t.id) ? "Top Thing" : "", done: true) { Actions.setDone(false, task: t, store: store) }
                    }
                    ForEach(digest.summary.doneSessions.prefix(shown - min(shown, digest.wins.count))) { b in
                        DayRow(title: b.title, note: "", done: true) { Actions.setDone(false, block: b, env: env) }
                    }
                }
                dayCard("Not done", count: missedCount + digest.later.count, empty: "Nothing left over.") {
                    ForEach(digest.slipped) { t in
                        DayRow(title: t.title, note: digest.nextBooked[t.id].map { TimeFormat.day($0) } ?? "Not booked", done: false) {
                            Actions.setDone(true, task: t, store: store)
                        }
                    }
                    ForEach(digest.summary.missedSessions) { b in
                        DayRow(title: b.title, note: "Missed", done: false) { Actions.setDone(true, block: b, env: env) }
                    }
                    ForEach(digest.later.prefix(shown)) { b in
                        DayRow(title: b.title, note: b.start <= AppClock.now ? "Now" : weekly ? TimeFormat.day(b.start) : TimeFormat.time(b.start), done: false) { tick(b) }
                    }
                }
            }
            if weekly && max(doneCount, digest.later.count) > Self.limit {
                Button(showAll ? "Show fewer" : "Show all") { withAnimation(DS.animation(Theme.Motion.list)) { showAll.toggle() } }
                    .buttonStyle(.ds(.secondary))
            }
        }
    }

    /// A week's lists stop at six rows each until opened. Missed work comes first and always shows.
    private static let limit = 6
    private var shown: Int { weekly && !showAll ? Self.limit : .max }

    private func tick(_ b: Block) {
        if b.subtaskId == nil, let t = b.taskId.flatMap({ store.task($0) }) { Actions.setDone(true, task: t, store: store) }
        else { Actions.setDone(true, block: b, env: env) }
    }

    private func dayCard<Rows: View>(_ title: String, count: Int, empty: String, @ViewBuilder rows: @escaping () -> Rows) -> some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    SectionHeader(title: title)
                    Spacer()
                    if count > 0 { Text("\(count)").font(Theme.Font.number(13, .semibold)).foregroundStyle(Theme.muted) }
                }
                if count == 0 { Text(empty).font(Theme.Font.body).foregroundStyle(Theme.muted) }
                rows()
            }
            .frame(maxHeight: compact ? nil : .infinity, alignment: .top)
        }
    }

    private var dueHabits: [ReviewDigest.HabitLine] { digest.habits.filter { $0.days.first != .off } }

    private var todayHabits: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 9) {
                SectionHeader(title: "Habits")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 28), count: compact ? 1 : 2), alignment: .leading, spacing: 9) {
                    // Another day's habits are shown and not ticked for the wrong day.
                    let today = digest.days.first.map { env.calendar.isDate($0.date, inSameDayAs: env.todayWorkDay) } == true
                    ForEach(dueHabits, id: \.habit.id) { line in
                        DayRow(title: line.habit.title, note: "", done: line.days.first == .met) { env.toggleHabitToday(line.habit) }
                            .disabled(!today)
                    }
                }
            }
        }
    }

    private var goalsCard: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 14) {
                SectionHeader(title: "Goals")
                ForEach(digest.goals, id: \.goal.id) { line in
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(spacing: 8) {
                            GoalDot(color: Theme.goal(line.goal.colorIndex).solid)
                            Text(line.goal.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink).lineLimit(1)
                            Spacer()
                            if line.progress.trajectory.pacedByHabits, let headline = line.progress.trajectory.headline {
                                Text(headline).font(Theme.Font.body).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                            Text(percent(line.progress.fraction)).font(Theme.Font.number(13, .semibold)).foregroundStyle(Theme.ink2)
                            GoalPaceChip(t: line.progress.trajectory)
                        }
                        ProgressTrack(value: finite(line.progress.fraction), expected: line.progress.trajectory.paceMarker.map(finite),
                                      color: Theme.goal(line.goal.colorIndex).solid, height: 6)
                    }
                }
            }
        }
    }

    private var milestonesCard: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Milestones hit")
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(digest.milestones) { m in
                        Label(m.title, systemImage: "flag").font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(8).background(Theme.okSurface, in: RoundedRectangle(cornerRadius: 8))
                    }
                }
            }
        }
    }

    private var energyCard: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Energy")
                let total = max(1, digest.energy.reduce(0) { $0 + $1.1 })
                StackedBar(segments: digest.energy.map { (Double($0.1), energyColor($0.0)) }, height: 10, gap: 2)
                FlowLayout(spacing: 10) {
                    ForEach(digest.energy, id: \.0) { tag, count in
                        legend(energyColor(tag), tag.displayName + " " + Percent.text(Double(count) / Double(total)))
                    }
                }
            }
        }
    }

    private var habitsCard: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 4) {
                    SectionHeader(title: "Habits")
                    Spacer()
                    ForEach(digest.days.indices, id: \.self) { i in
                        Text(digest.days[i].date.formatted(.appDate.weekday(.narrow))).font(Theme.Font.captionStrong).foregroundStyle(Theme.label).frame(width: 18)
                    }
                }
                ForEach(digest.habits, id: \.habit.id) { line in
                    HStack(spacing: 10) {
                        Text(line.habit.title).font(Theme.Font.ui).foregroundStyle(Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 4) {
                            ForEach(line.days.indices, id: \.self) { i in
                                HabitCell(mark: line.days[i], color: Theme.goal(line.habit.colorIndex).solid)
                            }
                        }
                    }
                }
            }
        }
    }

    private func legend(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
            Text(text).font(Theme.Font.caption).foregroundStyle(Theme.muted)
        }
    }

    private func energyColor(_ tag: EnergyTag) -> Color {
        switch tag { case .energizing: Theme.ok; case .neutral: Theme.planned; case .draining: Theme.bad }
    }
    private func finite(_ v: Double) -> Double { v.isFinite ? max(0, min(1, v)) : 0 }
    private func percent(_ v: Double) -> String { Percent.text(finite(v)) }
    private func hours(_ h: Double) -> String { TimeFormat.duration(hours: h) }
}

private struct PinnedMilestones: View {
    let pins: [Milestone]
    @EnvironmentObject private var store: DataStore
    var body: some View {
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Pinned milestones")
                ForEach(pins) { pin in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "pin.fill").font(.system(size: 10)).foregroundStyle(Theme.muted)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pin.title).font(Theme.Font.uiMedium).foregroundStyle(Theme.ink)
                            Text(store.goal(pin.goalId)?.title ?? "").font(Theme.Font.caption).foregroundStyle(Theme.muted)
                        }.fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if let date = pin.dueDate {
                            Text(date, format: .appDate.month(.abbreviated).day().year())
                                .font(Theme.Font.caption).foregroundStyle(Theme.ink2).fixedSize()
                        }
                    }
                }
            }
        }
    }
}

/// What the week to come already holds, against each goal's weekly hours.
private struct NextWeekLoad: View {
    let week: DateInterval
    let name: String
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var store: DataStore
    var body: some View {
        let booked = WeekLoad.minutes(store.blocks, in: week)
        let goals = store.goals.filter { $0.seasonId == env.displayedSeason?.id && !$0.archived && !$0.isCompleted && !$0.isPaused && ($0.weeklyHours ?? 0) > 0 }
        Card(padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    SectionHeader(title: name)
                    Spacer()
                    Text(booked == 0 ? "Nothing booked yet" : TimeFormat.duration(minutes: booked) + " booked").font(Theme.Font.body).foregroundStyle(Theme.muted)
                }
                ForEach(goals) { g in
                    let minutes = WeekLoad.minutes(store.blocks.filter { $0.goalId == g.id }, in: week), target = (g.weeklyHours ?? 0) * 60
                    HStack(spacing: 8) {
                        GoalDot(goal: g)
                        Text(g.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
                        Spacer()
                        Text(TimeFormat.duration(minutes: minutes) + " of " + TimeFormat.duration(minutes: Int(target))).font(Theme.Font.body).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }
}

/// A line of the review with a tick that works.
private struct DayRow: View {
    let title, note: String
    let done: Bool
    let toggle: () -> Void
    var body: some View {
        HStack(spacing: 8) {
            Toggle(isOn: Binding(get: { done }, set: { _ in toggle() })) {
                Text(title).font(Theme.Font.ui).foregroundStyle(done ? Theme.muted : Theme.ink).lineLimit(1)
            }
            .toggleStyle(CheckToggleStyle()).help(title)
            Spacer(minLength: 0)
            if !note.isEmpty { Text(note).font(Theme.Font.caption).foregroundStyle(Theme.muted).fixedSize() }
        }
    }
}

/// What the next day already holds: booked work and visible calendar events, in order.
private struct NextDayList: View {
    let day: DateInterval
    @EnvironmentObject private var env: AppEnvironment
    @EnvironmentObject private var store: DataStore

    private struct Entry: Identifiable { let id: String; let title: String; let start: Date; let color: Color }

    private var entries: [Entry] {
        let work = store.blocks(in: day).filter { !$0.isDeleted && $0.completedAt == nil && $0.end > $0.start }.map { b in
            Entry(id: b.id.uuidString, title: b.title, start: b.start,
                  color: b.goalId.flatMap { store.goal($0) }.map { Theme.goal($0.colorIndex).solid } ?? Theme.planned)
        }
        let hidden = UserDefaults.standard.bool(forKey: "hideAllCalendars")
        let events = hidden ? [] : env.calendarEvents.filter {
            !$0.isAllDay && $0.declinedOrCancelled != true && $0.start < day.end && $0.end > day.start && store.settings.isCalendarVisible($0.calendarId)
        }.map { Entry(id: $0.id + "\($0.start)", title: $0.shownTitle(store), start: $0.start, color: Theme.line2) }
        return (work + events).sorted { $0.start < $1.start }
    }

    var body: some View {
        let entries = entries
        if !entries.isEmpty {
            Card(padding: 16) {
                VStack(alignment: .leading, spacing: 9) {
                    SectionHeader(title: "Already booked")
                    ForEach(entries.prefix(8)) { e in
                        HStack(spacing: 10) {
                            Text(TimeFormat.time(e.start)).font(Theme.Font.number(12, .medium)).foregroundStyle(Theme.muted)
                                .frame(width: 64, alignment: .leading)
                            RoundedRectangle(cornerRadius: 2).fill(e.color).frame(width: 3, height: 14)
                            Text(e.title).font(Theme.Font.ui).foregroundStyle(Theme.ink).lineLimit(1)
                        }
                    }
                    if entries.count > 8 { Text("+\(entries.count - 8) more").font(Theme.Font.caption).foregroundStyle(Theme.faint) }
                }
            }
        }
    }
}

private struct BigStat: View {
    let value: String
    let unit: String
    let label: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionHeader(title: label)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(Theme.Font.number(30, .bold)).foregroundStyle(Theme.ink)
                if !unit.isEmpty { Text(unit).font(Theme.Font.body).foregroundStyle(Theme.muted) }
            }
        }
    }
}

/// Seven paired columns: planned (track) behind done (filled). Heights come from a fixed scale, no GeometryReader.
private struct PlannedDoneChart: View {
    let days: [ReviewDigest.Day]
    private let height: CGFloat = 150
    var body: some View {
        let top = max(1, days.map { max($0.planned, $0.done) }.max() ?? 0)
        let today = AppCalendar.today(now: AppClock.now)
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(days.indices, id: \.self) { i in
                let d = days[i]
                VStack(spacing: 6) {
                    Text(d.planned > 0 ? TimeFormat.duration(hours: d.done) : " ").font(Theme.Font.number(10, .medium)).foregroundStyle(Theme.muted)
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.surface2).frame(height: height)
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.planned)
                            .frame(height: height * CGFloat(min(1, d.planned / top)))
                        RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Theme.ok)
                            .frame(height: height * CGFloat(min(1, d.done / top)))
                    }
                    Text(d.date.formatted(.appDate.weekday(.narrow))).font(Theme.Font.captionStrong)
                        .foregroundStyle(AppCalendar.current.isDate(d.date, inSameDayAs: today) ? Theme.ink : Theme.label)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(TimeFormat.weekday(d.date, wide: true)): \(TimeFormat.duration(hours: d.done)) done of \(TimeFormat.duration(hours: d.planned))")
            }
        }
        .frame(maxWidth: .infinity)
    }
}

private struct HabitCell: View {
    let mark: ReviewDigest.HabitMark
    let color: Color
    var body: some View {
        ZStack {
            switch mark {
            case .met:
                RoundedRectangle(cornerRadius: 4, style: .continuous).fill(color)
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
            case .missed: RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Theme.surface3)
            case .open: RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Theme.line2, lineWidth: 1)
            case .off: Circle().fill(Theme.line2).frame(width: 4, height: 4)
            }
        }.frame(width: 18, height: 18)
    }
}

struct WeeklyAdjustment: View {
    @EnvironmentObject var store: DataStore
    @State private var added = false
    var body: some View {
        let ai = store.settings.ai
        let rule = "Leave the next 30 minutes free when planning."
        HStack {
            if store.settings.planner.freezeHorizonMinutes == 0 {
                Button("Always leave the next 30 min free?") {
                    store.updateSettings { $0.planner.freezeHorizonMinutes = 30 }
                }.buttonStyle(.ds(.secondary))
            }
            if ai.enabled && ai.providerChosen == true && !added && !(ai.coachRules ?? "").contains(rule) {
                Button("Always do this") {
                    store.updateSettings { $0.ai.coachRules = [ai.coachRules, rule].compactMap { $0 }.joined(separator: "\n") }
                    added = true
                }.disabled((ai.coachRules ?? "").count + rule.count >= 500)
            }
        }
    }
}
