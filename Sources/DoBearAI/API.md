# DoBearAI

Create one service on the main actor. The data closure reads the current store on every preview and send, so changing the provider or privacy settings invalidates an existing approval.

~~~swift
let coach = CoachService(data: { store.data })
let statuses = await coach.providerStatuses()
var input = CoachInput(data: store.data)
input.words = composerText
input.history = currentConversation // [CoachTurn], held by the view
input.events = externalEvents      // exclude DoBear calendar mirrors
input.selectedJournalIDs = selectedIDs
let preview = coach.preview(skill: .coachChat, input: input)
~~~

Display preview.destination.displayName, preview.sharedSummary, preview.hiddenItems and preview.characterCount. The raw view displays preview.rawPrompt. The request contains exact UTF-8 input and its SHA-256 digest. CLI runtime metadata and HTTP transport envelopes belong to the provider. Show the confirmation when settings.ai.askBeforeSending is enabled. Use a fresh preview after cancellation, error, expiry or editing.

~~~swift
do {
    let result = try await coach.send(preview)
    store.mutate(undoable: false) { $0.aiLog.append(result.log) }
    currentConversation.append(CoachTurn(.user, composerText))
    currentConversation.append(CoachTurn(.coach, result.message))
    if let proposal = result.changeSet { store.propose(proposal) }
} catch let error as CoachSendFailure {
    store.mutate(undoable: false) { $0.aiLog.append(error.log) }
    errorMessage = error.localizedDescription
}
~~~

Observe coach.thinking for progress. Clear currentConversation when the conversation closes. Pass only turns the user wishes to share with the selected provider. The module builds no persistent conversation history, learned preferences or profile.

| Skill | Inputs in addition to the store snapshot | Result |
|---|---|---|
| planWeek, replanDay | Planning interval, planner-approved candidate windows, current external events | message, optional changeSet |
| coachChat | Current message, history, optional planner candidates | message, optional changeSet |
| dailyReviewSummary, weeklyReviewSummary | Day or week interval and selected journal IDs | message, recommendations |
| brainDump | Explicitly entered text | drafts, each a TaskItem awaiting confirmation |
| draftManifesto | User's words and seasonID | manifesto |
| explainPlan | Interval, events and candidate slots | message |

Use goalStatuses for locally calculated goal trajectories. Supply CandidateSlot(taskID:blockID:window:) for each independently valid placement. Supply a blockID only for an existing movable app-owned block. With the planner's FindTime.candidates, each single-chunk alternative supplies one exact window. A multi-chunk alternative requires coordinated placement and should stay in the deterministic planner. The validator rejects unknown slot references, additional fields, overlaps and times outside the offered window. Refresh candidate windows when calendars change and compare the current before-state and occupancy again before applying a reviewed proposal.

When coach.isEnabled is false, route capture to QuickCaptureParser, scheduling to Planner and review to the local form. The service never changes providers automatically. For local setup, LMStudioProvider(settings:).models() lists loaded models. Show the start action only when LMStudioProvider.canStartServer and run try await LMStudioProvider.startServer() after the user picks it. LM Studio accepts loopback addresses only.


## Local models (LM Studio)
- Requests send `reasoning_effort: "none"`, retrying without it if the server explicitly rejects that option. `<think>` blocks are stripped and the timeout is 600 s.
- With provider `.lmStudio`, the gateway sends a compact context: the 25 most relevant open tasks (Top Thing, due within 7 days, scheduled, partly done, waiting, linked to a goal), no task or goal notes, and only open milestones. The preview says so, and only sent tasks are editable.
- The plan-op validator accepts `ref` for `slot`, ignores echoed candidate fields (`action`, `task`, `minutes`, `windows`), snaps starts drifted by 30 minutes or less into the offered window (`SkillValidator.snap`), and drops invalid ops one by one with a note in the message. A plan with no valid op still fails, so the JSON-only retry runs.

## Chat: mode, scope, structured replies (2026-11-30)
- **Plan today.** By default, plain requests such as “plan my day then” use the local planner to fill the rest of the workday around the calendar and return a reviewable change set. Smart Model asks the selected provider to draft the day within validated workday slots. Smart chat admits up to 12 recent messages by default, offers more tasks and windows, and accepts longer explanations. Sharing settings, Labels Only, and review still apply. Requests with extra constraints use the Coach flow in either mode.
- **Mode before the call (`ChatIntent.wantsChanges`).** A chat message with no change cue is a question: no candidate slots, answer-only instructions, a schema with `ops` capped at 0, and the validator ignores any op. Empty messages (presets) count as change requests.
- **Scope (`CoachInput.scope`, `CoachScope`).** The owner picks what this question shares: Goals & milestones, Tasks, Schedule & free time, Focus & habits, Journal. They can also focus on chosen goals (others are hidden like private goals) and pick Today or This week. A scope only narrows the privacy settings. `CoachScope.suggested(for:goals:)` picks a starting point from the message. In chat, Sharing beside the composer sets scope for the next request. If Ask before sending is enabled, every chat turn also exposes the picker in Before you send. The runner uses the previous chat scope as a starting point.
- **Question last.** Chat requests end by repeating the owner's message (not in labels-only mode), so small models answer it instead of drifting into generic coaching.
- **Structured output.** Every skill has a strict reply schema (`ContextGateway.responseSchema`) carried on `SealedRequest.responseSchema`. LM Studio enforces it via `response_format: json_schema`. The compatibility retry removes only an explicitly rejected option. The validator accepts one complete outer object and rejects scheduling messages containing raw reply fields, so malformed replies trigger repair before anything is shown.
- **Long off-topic replies.** A chat reply over 400 characters that never mentions a change keeps its full text, and any op in it is dropped.
- **Incomplete local answers.** Non-Smart LM Studio prompts ask for a complete answer grounded in the shared context. A dangling reply with no validated proposal triggers one repair attempt. A second incomplete reply shows a fallback that points to Sharing. If a validated proposal exists, Coach can show the proposal with a short lead-in. Free-form advice can still contain wrong timing claims, as seen in a synthetic Qwen 3.5 9B priority probe.

## Computed facts for local models
Small models misread calendars and do time arithmetic badly, so the gateway computes the answers:
- `availabilityToday` (sent when calendar sharing is on, not in labels-only mode or reviews): `freeMinutesLeftToday`, `freeGapsToday` (≥15 min, up to 6), `busyNow`, `nextCommitmentStarts`, `outsideWorkHours`. Built by `ContextGateway.availability`.
- `dueIn` on each task row (`ContextGateway.dueWords`): "overdue by N days", "today", "tomorrow", "in N days".
- Compact (LM Studio) chat instructions tell the model to use these exactly and never compute times or dates.
- Live check: `DOBEAR_LIVE_LMSTUDIO=1 swift test --filter LiveLocalCoachTests` (synthetic data, needs LM Studio).

## Follow-ups and honest summaries (chat)
- `ChatIntent.singleTarget` ("schedule it", "move that"): only the op for the task named in `GatewayPreview.previousReply` is kept (else the first); the message is rebuilt from the op.
- `SkillValidator.timesMatch`: a reason quoting a clock time that isn't the block's start or end becomes "Fits a free window"; an LM Studio message that does so is replaced by `SkillValidator.summary(ops)`.
- With a scope, the instructions list the groups not shared, so the model says it can't see them.

## Local model tuning
- LM Studio: temperature 0.2, local-offset timestamps, readable due dates, slot enum in the schema.
- `SkillValidator` (LM Studio only): unparseable or non-fitting starts are placed at the earliest fitting quarter hour; `namedDay` and `partOfDay` from the owner's message are enforced; one offered slot absorbs an invented slot name.

## Chat edits and checks (2026-12-23)
- `OwnerWords` (`CoachIntent.swift`) reads the owner's message on this Mac: named clock times, agreement, a request to remove, "don't change anything". The model never decides these.
- Edit ops for the chat only: `create`, `complete`, `progress`, `unschedule`, `delete`, and `waiting` with `waitingOn: null` to clear a wait. `unschedule` needs `asksToRemove` (a request to lighten the load reaches only easeable or named blocks); `delete` needs `asksToDelete`.
- Ops and edits carry `item`, the title of what they change. `ItemName.agrees` compares it with the slot or ref; `ItemName.contradicts` catches a single change whose message is about something else. Candidates carry `title` next to `slot`.
- Each refused row is a `CoachRefusal`: `forCoach` goes back in the single repair try, `forOwner` is shown. The rest of the reply still stands.
- `CoachScope.suggested` shares goals, tasks and schedule for everything except small talk and how-to questions (`ChatIntent.isHowTo`, answered from `CoachSkill.appHelp`; keep that in step with the app).
- `data.calendar` rows carry `kind`: `event` or `work block`.
- Live check: `DOBEAR_COACH_EVAL=claude` (or `codex`) with `CoachLiveEval` and `CoachButtonsEval`. Uses the signed-in account's allowance.
