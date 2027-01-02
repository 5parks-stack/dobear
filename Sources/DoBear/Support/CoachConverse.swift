import DoBearAI
import DoBearCore
import DoBearPlanner
import Foundation

/// Sending a chat message, kept out of the view so the Coach evaluation runs the same path as the app.
extension CoachConversation {
  func replanOffline(_ env: AppEnvironment) {
    let plan = env.replanDayPlan().changeSet
    if plan.isEmpty, (plan.notPlaced ?? []).isEmpty, env.missedLooseTime {
      items.append(.coach(UUID(), "Missed time has no task or goal. Book it again to make it up."))
      return
    }
    appendPlan(plan, message: "", whole: true, env: env)
  }
  func appendPlan(_ plan: ChangeSet?, message: String, whole: Bool = false, env: AppEnvironment) {
    let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
    if let plan = CoachPlanHygiene.effective(plan) {
      if !text.isEmpty { items.append(.coach(UUID(), text)) }
      place(plan, whole: whole, env: env)
    } else if let ids = plan?.notPlaced, !ids.isEmpty {
      env.park(ids)
      let note = "Nothing fits · \(ids.count) not placed"
      items.append(.coach(UUID(), text.isEmpty ? note : text + "\n" + note))
    } else {
      items.append(.coach(UUID(), text.isEmpty ? CoachPlanHygiene.nothingToChange : text + "\n" + CoachPlanHygiene.nothingToChange))
    }
  }

  /// Shows the user's message first, then the reply. A failure keeps the message and offers a retry.
  func converse(_ shown: String, question: String, facts: [CoachFact] = [], retryOf: UUID? = nil, coachDraft: Bool = false, env: AppEnvironment) {
    let chat = self
    guard !runner.busy else { return }
    chat.tab = .chat
    let id = retryOf ?? UUID()
    // A retried message moves to the end so its reply follows it (in the thread and in the history sent next).
    if retryOf != nil { chat.remove(id) }
    let prior = history(in: env.store)
    chat.items.append(.user(id, shown))
    if env.store.settings.ai.isLabelsOnly {
      // The message itself is never sent in this mode, so a reply could only be a guess.
      chat.appendLocal([.coach(UUID(), "Labels only is on, so your message stays on this Mac and I can’t answer it. Turn off Labels only in AI settings to chat, or type / for commands.")])
      return
    }
    let dayPlan = ChatIntent.isDayPlanRequest(question)
    // Without Coach these plans are instant, but a rule in the owner's own words needs it.
    let coachDraft = coachDraft || CoachRules.needCoach(env.store.settings)
    if dayPlan && !coachDraft {
      chat.forget(id)
      chat.retries.removeValue(forKey: id)
      let result = env.planDay()
      let today = env.currentWorkDay
      let placed = result.changeSet.ops.compactMap(\.after).filter { $0.start >= AppClock.now && $0.start < today.end }.count
      let waiting = result.changeSet.notPlaced ?? []
      env.park(waiting)
      let unscheduled = Set(result.infeasible).count
      var summary = placed == 0 ? "I couldn’t fit any more work in today."
        : "I found room for \(placed) \(placed == 1 ? "block" : "blocks") today."
      if unscheduled > 0 {
        summary += " \(unscheduled) \(unscheduled == 1 ? "task still needs" : "tasks still need") time."
      }
      if placed == 0, let hint = env.laterReplanHint { summary += " " + hint + "." }
      chat.appendLocal([.coach(UUID(), summary)])
      if let plan = CoachPlanHygiene.effective(result.changeSet) { chat.place(plan, whole: true, env: env) }
      return
    }
    // A week with nothing left to book goes to Coach, which can look past it.
    if !coachDraft && ChatIntent.isWeekPlanRequest(question),
       case let result = env.planner.plan(.week(AppClock.now), .pick),
       case let placed = result.changeSet.ops.compactMap(\.after).filter({ $0.start >= AppClock.now }).count, placed > 0,
       let plan = CoachPlanHygiene.effective(result.changeSet) {
      chat.forget(id)
      chat.retries.removeValue(forKey: id)
      env.park(result.changeSet.notPlaced ?? [])
      chat.appendLocal([.coach(UUID(), "I found room for \(placed) \(placed == 1 ? "block" : "blocks") this week.")])
      chat.place(plan, whole: true, env: env)
      return
    }
    chat.retries[id] = CoachConversation.Retry(shown: shown, question: question, facts: facts)
    let range = dayPlan ? env.currentWorkDay : nil
    // The ticket ties the reply to this chat and message; "New chat" or Stop drops it, a failure offers a retry.
    let deliver = chat.start(message: id) { result in
      chat.retries.removeValue(forKey: id)
      chat.deliver(result.message, plan: result.changeSet, sources: result.sources, env: env)
    }
    runner.prepare(.coachChat, env: env, words: question, history: prior, facts: facts, interval: range, completion: deliver)
    // prepare() returns without sending only when it declined (disabled or busy).
    if !runner.busy && runner.preview == nil { chat.previewClosed() }
  }
}
