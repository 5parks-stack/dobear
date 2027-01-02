# DoBearPlanner

Import Foundation, DoBearCore and DoBearPlanner. All calls are synchronous and local. Supply the display calendar and clock to reproduce a preview. Intervals use inclusive starts and exclusive ends. A due date at midnight means the end of that calendar day.

```swift
let week = calendar.dateInterval(of: .weekOfYear, for: now)!
let input = PlanningInput(interval: week, now: now, calendar: calendar,
                          preferences: preferences, tasks: tasks, goals: goals,
                          blocks: blocks, events: externalEvents, sessions: sessions)
let free = FreeTime.intervals(input: input) // chronological DateIntervals
let alternatives = FindTime.candidates(for: task, input: input, limit: 3)
for candidate in alternatives { print(candidate.chunks, candidate.reason) }

let weekly = Planner.planWeek(input: input)
let daily = Planner.replanDay(input: input)
let next = Planner.rollover(input: input)
print(weekly.changeSet.ops, daily.infeasible, next.infeasible)
```

The weekly pass schedules tasks and flexible routines. Supply a single week (or its remaining portion). For rollover, include future workdays in the input interval. Manual replan recovers unfinished blocks from today and earlier days. When a past task block cannot fit in the search window, the proposal returns it to Unsorted. Provide sessions linked by block ID: only a session running now (no end) holds a block; finished sessions never stop a past, unticked block from moving, and sessions are never altered. In-progress calendar intervals, pinned and completed blocks remain fixed. External events should exclude DoBear mirrors. The preview is deterministic. Once applied, repeat with updated blocks. Infeasible IDs identify tasks, or the original block for an unlinked move. Late placements carry an explicit reason. The planner makes no optional moves for cosmetic improvements.

```swift
let capacity = Analytics.capacity(day: now, input: input)
print(capacity.freeMinutes, capacity.plannedMinutes, capacity.doneMinutes, capacity.overbookedMinutes)
let progress = Analytics.trajectory(goal: goal, season: season, milestones: milestones,
                                    blocks: blocks, week: week, today: now, calendar: calendar)
print(progress.progressFraction, progress.expectedFraction, progress.status, progress.explanation,
      progress.plannedHours, progress.doneHours)
let peak = Analytics.peakHours(preferences: preferences)
let energy = Analytics.energyCounts(tasks: tasks)
let insights = Analytics.insights(input: input, moveCounts: weeklyMovesByBlockID)
for insight in insights { print(insight.kind, insight.text, insight.values) }
let recap = Analytics.recap(season: season, sessions: sessions, calendar: calendar)
print(recap.focusedHours, recap.averageScore, recap.minutesByHour, recap.beforeNoonPercent,
      recap.bestStreak, recap.heatmap, recap.minutesByGoal, recap.topInsight)
let score = Analytics.focusScore(spans: activity)
print(score.score, score.coverage, score.onPlanApps, score.offPlanApps)
```

Capacity covers the whole local day. Done hours use completed blocks. Peak hours come directly from the configured deep-work window. Energy summaries are descriptive only. Mark light tasks with the `light` tag. Move counts describe the caller's reporting week. Insight values hold moves, minutes overbooked, or morning and afternoon completion percentages respectively. Recap distributes paused time proportionally across elapsed hours because sessions store a total pause duration. Heatmap column zero is the season's first weekday. Unscored sessions contribute focus time.

```swift
let text = "Pitch deck review thursday 2pm 1h #open-the-workshop !high due fri"
let capture = QuickCaptureParser.parse(text, goals: goals, now: now, calendar: calendar)
print(capture.title, capture.date, capture.durationMinutes, capture.goalID, capture.dueDate, capture.priority)
for chip in capture.tokens { print(chip.kind, (text as NSString).substring(with: chip.range)) }
```

Capture returns UTF-16 ranges in the original input. Priority is the lowercased capture token. The caller decides how to store it. A weekday by itself chooses today or the next occurrence. Tonight defaults to 20:00.

## Partly done and the completion cascade
- `TaskItem.progress` (0–1, optional) = partly done; independent of `completedAt`, so the task stays open, schedulable and in the inbox, and never completes milestones. `TaskRules.clampProgress` keeps 1–99 % (0/nil = not started). `TaskRules.remainingMinutes` = `estimateMinutes × (1 − progress)` (rounded up) and is used by FindTime/replan, the Top Thing fit, energy batches, coach block sizes, calendar drops and the AI gateway (`minutes`, plus `progress` %). `waiting` stays "blocked" and may carry progress; old "Done for now" waiting tasks decode unchanged.
- Time rule (`TimeCredit` in Core): allocated = max(estimate, longest live block). Done (ticked) credits the allocation; open credits the time done so far (focus, or the recorded share); nothing before any work. `Analytics.goalHours(…, tasks:)` / `creditedHours` use it (task-less blocks and goal-only focus keep the old rule); `Trajectory.doneHours`, `InsightStats.plannedVsActual` and the weekly review follow. A finished session below the allocation records `progress` = done ÷ allocated (`TimeCredit.recordingFocus`); reaching it leaves the task open until it is ticked. Replan moves a partly focused block with only its remaining time (`resizeAllowed`); habits, pinned and "Keep whole" move whole. `NeedsMoreTime.plan` books extra time in the next free slot and extends the allocation (a done task reopens, credit kept).
- Goal progress: task-measured goals (no milestones) give partial credit for partly done tasks. The `count` measure gets none (it counts finished units in `progressValue`); `hours` comes from time spent.
- `MilestoneRules.cascade(&data)` runs task → milestone → goal inside the caller's `mutate` (one undo step). A milestone is decided by its linked tasks; with none linked, by the goal's tasks that belong to no milestone. A goal with ≥ 1 milestone, all done, gets `completedAt` + `autoCompleted = true`; it reopens only if auto-completed. `autoCompleted == false` = the user declined; the rule leaves it alone. Done goals: `Trajectory.isDone`, label "Done", status `.onPace`.

## Share cards
- `BearClock(sessions:through:)`: live focus by hour as 24 petals (0–1), and a type from the four-hour stretch holding the most focus. Three focus days give a clock, ten (`Achievements.focusDaysNeeded`) give the type. Ties: more in the middle two hours, then the later start.
- `SeasonClimb(season:goals:milestones:now:)`: a flag for each finished milestone, with its place in the season and the height after it. Goals count equally, milestones by weight. Private, support, archived and deleted goals are left out. nil when nothing has a milestone.
