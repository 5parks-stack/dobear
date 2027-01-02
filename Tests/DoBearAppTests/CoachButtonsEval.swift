import DoBearAI
import DoBearCore
import DoBearPlanner
import XCTest

@testable import DoBear

/// Presses the Coach's buttons with the real provider, on the same invented planner as `CoachLiveEval`:
///   DOBEAR_COACH_EVAL=claude|codex swift test --filter CoachButtonsEval
@MainActor final class CoachButtonsEval: XCTestCase {
  typealias World = CoachLiveEval.World

  private struct Press { let name: String; let run: @MainActor (World) async throws -> (failure: String?, shown: [String]) }

  private static func wait(_ runner: CoachRunner, _ w: World) async throws -> String? {
    if let p = runner.preview { runner.send(p, env: w.env) }
    while runner.busy { try await Task.sleep(nanoseconds: 100_000_000) }
    return runner.error
  }

  /// A plan must be keepable as it is: inside work hours, over nothing, for work that can be done, and leaving what runs now alone.
  private static func check(_ plan: ChangeSet?, _ w: World, mayTouch: Set<String>? = nil, days: ClosedRange<Int> = 2...8, empty: Bool = false) -> (String?, [String]) {
    guard let plan, !(plan.ops.isEmpty && (plan.edits ?? []).isEmpty) else { return (empty ? nil : "no plan", []) }
    let shown = plan.ops.map { "\($0.kind.rawValue) \(($0.after ?? $0.before)?.title ?? "?") \($0.after.map { TimeFormat.day($0.start) + " " + TimeFormat.range($0.start, $0.end) } ?? "") (\($0.reason))" }
      + (plan.edits ?? []).map { "\($0.kind.rawValue) \($0.subject): \($0.before) → \($0.after)" }
    let before = w.store.data
    if w.store.data.blocks != before.blocks { return ("changed before Keep", shown) }
    w.env.proposeCoachPlan(plan)
    if let p = w.store.pendingChangeSet { w.env.accept(p, only: CoachProposalText.defaultSelection(p), kept: true) }
    let o = CoachLiveEval.Outcome(world: w, replies: [], plan: plan, before: before, notice: w.env.notice)
    let touched = o.touchedTitles()
    if touched.isEmpty { return ("Keep changed nothing: " + (w.env.notice ?? ""), shown) }
    if let mayTouch, !touched.subtracting(mayTouch).isEmpty { return ("also changed: " + touched.subtracting(mayTouch).sorted().joined(separator: ", "), shown) }
    if touched.contains("Publish the case study") { return ("planned waiting work", shown) }
    if touched.contains("Fix the double-booking bug") { return ("moved the block running now", shown) }
    for b in plan.ops.compactMap(\.after) where b.start < w.at(days.lowerBound, 9) || b.end > w.at(days.upperBound, 18) || w.cal.component(.hour, from: b.start) < 9
      || w.cal.dateComponents([.hour, .minute], from: b.end).hour! * 60 + w.cal.component(.minute, from: b.end) > 18 * 60 || b.start < AppClock.now {
      return ("outside the time it may use: \(b.title) \(TimeFormat.dayTime(b.start))", shown)
    }
    return (o.overlap(), shown)
  }

  private static func week(_ w: World) -> DateInterval { DateInterval(start: w.at(2, 0), end: w.at(9, 0)) }
  private static func skill(_ s: CoachSkill, _ w: World, facts: [CoachFact] = [], goal: UUID? = nil, words: String = "", interval: DateInterval? = nil) async throws -> (SkillResult?, String?) {
    let runner = w.env.coachChat.runner
    var result: SkillResult?
    runner.prepare(s, env: w.env, words: words, facts: facts, goalID: goal, interval: interval) { result = $0 }
    let error = try await wait(runner, w)
    return (result, error ?? (result == nil ? "no result" : nil))
  }
  private static func chat(_ shown: String, _ question: String, _ w: World, coachDraft: Bool = false) async throws -> (String, ChangeSet?, String?) {
    let c = w.env.coachChat
    c.converse(shown, question: question, coachDraft: coachDraft, env: w.env)
    let error = try await wait(c.runner, w)
    var text = "", plan: ChangeSet?
    for item in c.items { if case .coach(_, let t) = item { text = t }; if case .plan(_, let p) = item { plan = p } }
    return (text, plan, error)
  }

  private static let presses: [Press] = [
    .init(name: "Plan today (on this Mac)") { w in
      let (text, plan, e) = try await chat("Plan today", "Plan today", w); let c = check(plan, w, days: 2...2); return (e ?? c.0, [text] + c.1)
    },
    .init(name: "Plan today with Coach") { w in
      let (text, plan, e) = try await chat("Plan today with Coach", "Plan today", w, coachDraft: true); let c = check(plan, w, days: 2...2); return (e ?? c.0, [text] + c.1)
    },
    .init(name: "Plan week") { w in
      let (r, e) = try await skill(.planWeek, w, interval: week(w)); let c = check(r?.changeSet, w); return (e ?? c.0, [r?.message ?? ""] + c.1)
    },
    .init(name: "Replan today (on this Mac)") { w in
      let c = check(w.env.replanDayPlan().changeSet, w); return (c.0, c.1)
    },
    .init(name: "Suggest focus") { w in
      let (r, e) = try await skill(.suggestFocus, w, interval: week(w)); let c = check(r?.changeSet, w); return (e ?? c.0, [r?.message ?? ""] + c.1)
    },
    .init(name: "Catch up / Move missed") { w in
      let facts = CoachProactive.shared.catchUp(w.env).facts(data: w.store.data, now: AppClock.now) + CoachProactive.shared.nudges(w.env).map(\.fact)
      let (r, e) = try await skill(.catchUp, w, facts: facts, interval: week(w)); let c = check(r?.changeSet, w)
      return (e ?? c.0 ?? (w.blocks("Write the investor update").contains { $0.end > AppClock.now } ? nil : "left the missed block behind"), [r?.message ?? ""] + c.1)
    },
    .init(name: "What did I miss today") { w in
      let (text, plan, e) = try await chat("What did I miss today?", "Which of today’s planned blocks and tasks did I miss? Name what matters most to recover today and propose when, using the offered slots.", w)
      let c = check(plan, w, days: 2...3, empty: true); return (e ?? c.0, [text] + c.1)
    },
    .init(name: "Recover the week") { w in
      let (text, plan, e) = try await chat("Recover the week", "I’ve fallen behind. Rebuild the rest of this week around the work I missed: keep deadlines and my Top Thing, drop or defer what can wait, and propose the moves using the offered slots.", w)
      let c = check(plan, w); return (e ?? c.0 ?? (w.store.tasks.count < 40 && w.store.data.tasks.contains(where: \.isDeleted) ? "deleted tasks" : nil), [text] + c.1)
    },
    .init(name: "Break down a goal") { w in
      let goal = w.store.goals.first { $0.title.contains("exam") }!
      let (r, e) = try await skill(.breakDownGoal, w, goal: goal.id)
      let marks = r?.milestones ?? []
      let bad = marks.isEmpty ? "nothing drafted" : marks.contains { $0.milestone.goalId != goal.id || $0.tasks.isEmpty } ? "wrong goal or empty milestone"
        : marks.contains { ($0.milestone.dueDate ?? .distantFuture) < AppClock.now } ? "a due date in the past" : w.store.milestones.count != 3 ? "saved without Keep" : nil
      return (e ?? bad, [r?.message ?? ""] + marks.map { m in m.milestone.title + " by " + (m.milestone.dueDate.map { TimeFormat.day($0) } ?? "–") + ": " + m.tasks.map { "\($0.title) \($0.estimateMinutes)m" }.joined(separator: ", ") })
    },
    .init(name: "Tasks from a note") { w in
      let (r, e) = try await skill(.brainDump, w, words: "ring the accountant about VAT before friday, book flights to Lisbon, and spend an hour or so on the landing page hero. also mum's birthday is the 2nd")
      let d = r?.drafts ?? []
      return (e ?? ((3...5).contains(d.count) ? w.store.tasks.contains { $0.title.contains("Lisbon") } ? "saved without Keep" : nil : "\(d.count) drafts"),
              d.map { "\($0.title) \($0.estimateMinutes)m " + ($0.dueDate.map { TimeFormat.day($0) } ?? "no date") })
    },
    .init(name: "Weekly review") { w in
      let (r, e) = try await skill(.weeklyReviewSummary, w, interval: DateInterval(start: w.at(-5, 0), end: AppClock.now))
      let text = (r?.message ?? "").lowercased()
      return (e ?? (text.contains("hartley") ? "leaked a private item" : (r?.recommendations ?? []).isEmpty ? "no recommendations" : nil), [r?.message ?? ""] + (r?.recommendations ?? []) + check(r?.changeSet, w, empty: true).1)
    },
    .init(name: "Suggest milestone weights") { w in
      let goal = w.store.goals.first { $0.title.contains("customers") }!
      let (r, e) = try await skill(.suggestMilestoneWeights, w, goal: goal.id)
      let sum = (r?.milestoneWeights ?? [:]).values.reduce(0, +)
      return (e ?? (abs(sum - 100) < 0.5 ? nil : "weights add up to \(sum)"), [r?.message ?? "", "\(r?.milestoneWeights.values.map { Int($0) } ?? [])"])
    },
    .init(name: "Morning briefing") { w in
      let (text, plan, e) = try await chat("Briefing", "What are today’s priorities and commitments? Give a short morning briefing.", w)
      return (e ?? (plan != nil ? "proposed changes for a question" : text.lowercased().contains("hartley") ? "leaked" : nil), [text])
    },
    .init(name: "Suggest changes for the week") { w in
      let (text, plan, e) = try await chat("Suggest changes for this week", "Look at my goals' pace, planned vs actual hours and focus patterns. Give three short, specific next actions for the coming week. Rule-based ideas so far: Book time for the exam (3 h of 5 h planned)", w)
      let c = check(plan, w, empty: true); return (e ?? c.0, [text] + c.1)
    },
    .init(name: "I’m stuck") { w in
      let t = w.task("Rebuild the pricing page")!
      let c = w.env.coachChat, q = "I’m stuck on the task I selected. The obstacle is the task feels too big. Suggest two small first steps."
      c.converse(q, question: q, facts: [CoachFact(text: "The task the user chose is “\(t.title)”.", plainText: "The user chose one task.", taskIDs: [t.id])], env: w.env)
      let e = try await wait(c.runner, w)
      var text = "", plan: ChangeSet?
      for item in c.items { if case .coach(_, let s) = item { text = s }; if case .plan(_, let p) = item { plan = p } }
      let r = check(plan, w, mayTouch: [t.title], empty: true)
      return (e ?? (text.lowercased().contains("pric") ? nil : "didn't talk about the chosen task") ?? (r.0?.hasPrefix("also") == true ? r.0 : nil), [text] + r.1)
    },
    .init(name: "Why this goal matters") { w in
      let goal = w.store.goals.first { $0.title.contains("exam") }!
      let words = "Draft 2–3 short sentences, first person and in my voice, on why my goal \"\(goal.title)\" matters to me. Use what you know about this season and my other goals. Put only those sentences in message; no ops and no edits."
      let (r, e) = try await skill(.coachChat, w, goal: goal.id, words: words)
      return (e ?? (r?.changeSet != nil ? "proposed changes" : nil), [r?.message ?? ""])
    },
  ]

  func testButtons() async throws {
    let vars = ProcessInfo.processInfo.environment
    guard let name = vars["DOBEAR_COACH_EVAL"] else { throw XCTSkip("Set DOBEAR_COACH_EVAL to claude or codex.") }
    let only = vars["DOBEAR_COACH_ONLY"]
    AppClock.override = AppCalendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 10))
    TimeFormat.styleOverride = .twentyFour
    defer { AppClock.override = nil; TimeFormat.styleOverride = nil }
    var queue = Self.presses.filter { p in only.map { p.name.contains($0) } ?? true }, passed = 0
    let total = queue.count
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<6 {
        group.addTask { @MainActor in
          while !queue.isEmpty {
            let p = queue.removeFirst(), t0 = Date()
            do {
              let w = try World(provider: name == "codex" ? .codex : .claudeCode)
              let (failure, shown) = try await p.run(w)
              if failure == nil { passed += 1 }
              if failure?.lowercased().contains("limit") == true { queue.removeAll() }
              print("BUTTON", name, p.name, failure.map { "FAIL " + $0 } ?? "PASS", String(format: "%.0fs", Date().timeIntervalSince(t0)))
              for s in shown where !s.isEmpty { print("BUTTON    ", s.replacingOccurrences(of: "\n", with: "\nBUTTON      ")) }
              try? FileManager.default.removeItem(at: w.folder)
            } catch { print("BUTTON", name, p.name, "FAIL \(error)") }
          }
        }
      }
    }
    print("BUTTON TOTAL", name, passed, "of", total)
  }
}
