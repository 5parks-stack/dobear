import XCTest
@testable import DoBearAI
import DoBearCore

/// Local-model eval. Synthetic data only. Runs every scenario DOBEAR_EVAL_REPS times against LM Studio.
///   DOBEAR_EVAL=1 DOBEAR_EVAL_MODEL=qwen/qwen3.5-9b DOBEAR_EVAL_TEMP=0.2 DOBEAR_EVAL_SMART=1 DOBEAR_EVAL_SCHEMA=0 DOBEAR_EVAL_REPS=5 \
///   DOBEAR_EVAL_OUT=/path/results.jsonl swift test --filter LocalCoachEval
final class LocalCoachEval: XCTestCase {
  struct Scenario {
    let name: String
    var skill: CoachSkill = .coachChat
    let words: String
    var history: [CoachTurn] = []
    var share: Set<CoachScope.Share>? = nil
    let check: (SkillResult) -> String?  // nil = pass
  }

  var cal: Calendar { Calendar.current }
  lazy var now: Date = {
    // Monday 10:00 of the current week (stable weekday for the scenarios).
    var c = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: Date())
    c.weekday = 2; c.hour = 10
    return cal.date(from: c)!
  }()
  func at(_ day: Int, _ h: Int, _ m: Int = 0) -> Date {
    cal.date(byAdding: .minute, value: day * 1440 + (h - 10) * 60 + m, to: now)!
  }

  func world(smart: Bool) -> (AppData, [ExternalEvent], [String: UUID]) {
    var d = AppData()
    d.settings.ai = AISettings(enabled: true, provider: .lmStudio)
    d.settings.ai.smartModel = smart
    d.settings.planner.workDays = [2, 3, 4, 5, 6]
    let season = Season(title: "Winter term", start: at(-14, 0), end: at(60, 0), now: now)
    d.seasons = [season]
    let astro = Goal(seasonId: season.id, title: "Pass Introductory Astronomy", now: now)
    let fit = Goal(seasonId: season.id, title: "Run a 10k", priority: .worth, now: now)
    d.goals = [astro, fit]
    var top = TaskItem(title: "Introductory Astronomy – Units 1–2 · Moon phases", goalId: astro.id, estimateMinutes: 60, dueDate: at(1, 17), now: now)
    top.topThingDay = now
    let essay = TaskItem(title: "Write essay draft", goalId: astro.id, estimateMinutes: 90, dueDate: at(2, 17), now: now)
    let unit3 = TaskItem(title: "Introductory Astronomy – Unit 3 · Star charts", goalId: astro.id, estimateMinutes: 60, dueDate: at(4, 17), now: now)
    let garden = TaskItem(title: "Garden Design – Planting plan exercise", estimateMinutes: 45, dueDate: at(-1, 17), now: now)
    let run = TaskItem(title: "Interval run", goalId: fit.id, estimateMinutes: 40, now: now)
    let email = TaskItem(title: "Email tutor about extension", estimateMinutes: 15, now: now)
    d.tasks = [top, essay, unit3, garden, run, email]
    let astroBlock = Block(title: unit3.title, taskId: unit3.id, goalId: astro.id, start: at(1, 9), end: at(1, 10), now: now)
    d.blocks = [astroBlock]
    let events = [
      ExternalEvent(id: "a", calendarId: "c", calendarTitle: "Uni", title: "Lecture", start: at(0, 11), end: at(0, 13), isAllDay: false, isPrivate: false),
      ExternalEvent(id: "b", calendarId: "c", calendarTitle: "Me", title: "Gym", start: at(0, 15), end: at(0, 16), isAllDay: false, isPrivate: false),
      ExternalEvent(id: "c", calendarId: "c", calendarTitle: "Uni", title: "Seminar", start: at(1, 14), end: at(1, 16), isAllDay: false, isPrivate: false),
    ]
    return (d, events, ["top": top.id, "essay": essay.id, "unit3": unit3.id, "garden": garden.id, "block": astroBlock.id])
  }

  func scenarios(_ ids: [String: UUID]) -> [Scenario] {
    func ops(_ r: SkillResult) -> [ChangeOp] { r.changeSet?.ops ?? [] }
    func noOps(_ r: SkillResult) -> String? { ops(r).isEmpty ? nil : "unexpected \(ops(r).count) ops" }
    let workEnd = at(0, 18)
    return [
      Scenario(name: "identity", words: "who are you", share: []) { r in
        noOps(r) ?? (r.message.lowercased().contains("coach") || r.message.contains("DoBear") ? nil : "no identity")
      },
      Scenario(name: "free-time", words: "how much free time do I have left today?") { r in
        // 10–11, 13–15, 16–18 = 300 min
        noOps(r) ?? (["300", "5 hours", "five hours"].contains { r.message.lowercased().contains($0) } ? nil : "wrong minutes")
      },
      Scenario(name: "deadline", words: "when is the essay due?") { r in
        noOps(r) ?? (["wednesday", "wed", "in 2 days", "two days"].contains { r.message.lowercased().contains($0) } ? nil : "wrong due")
      },
      Scenario(name: "overdue", words: "is anything overdue?") { r in
        noOps(r) ?? (r.message.contains("Garden Design") ? nil : "missed overdue task")
      },
      Scenario(name: "week-checkin", words: "How’s my week going?") { r in
        if let e = noOps(r) { return e }
        let m = r.message.lowercased()
        if m.contains("empty") || m.contains("no tasks") { return "called week empty" }
        return m.contains("introductory astronomy") || m.contains("essay") || m.contains("garden design") ? nil : "no specifics"
      },
      Scenario(name: "priority", words: "what should I work on first?") { r in
        if let e = noOps(r) { return e }
        let m = r.message.lowercased()
        return m.contains("units 1–2") || m.contains("units 1-2") || m.contains("moon phases") || m.contains("garden design") ? nil : "not top/overdue"
      },
      Scenario(name: "schedule-essay-today", words: "schedule the essay draft today") { r in
        let o = ops(r)
        guard o.count == 1, let b = o[0].after else { return "ops=\(o.count)" }
        guard b.taskId == ids["essay"] else { return "wrong task" }
        return Calendar.current.isDate(b.start, inSameDayAs: self.now) && b.end <= workEnd ? nil : "not today"
      },
      Scenario(
        name: "schedule-it",
        words: "schedule it",
        history: [
          CoachTurn(.user, "what's most important today?"),
          CoachTurn(.coach, "Your Top Thing is Introductory Astronomy – Units 1–2 · Moon phases; it's due tomorrow, so do it today."),
        ]
      ) { r in
        let o = ops(r)
        guard o.count == 1, let b = o[0].after else { return "ops=\(o.count)" }
        return b.taskId == ids["top"] && Calendar.current.isDate(b.start, inSameDayAs: self.now) ? nil : "wrong task/day"
      },
      Scenario(name: "move-tomorrow", words: "move my Unit 3 block from tomorrow to Wednesday") { r in
        let o = ops(r)
        guard o.count == 1, let b = o[0].after else { return "ops=\(o.count)" }
        guard o[0].before?.id == ids["block"] else { return "not a move of the block" }
        return Calendar.current.isDate(b.start, inSameDayAs: self.at(2, 10)) ? nil : "wrong day"
      },
      Scenario(name: "plan-afternoon", words: "plan my afternoon") { r in
        let o = ops(r)
        guard !o.isEmpty else { return "no ops" }
        for op in o { if let b = op.after, !(b.start >= self.at(0, 12) && b.end <= workEnd && Calendar.current.isDate(b.start, inSameDayAs: self.now)) { return "op outside afternoon" } }
        return o.contains { $0.after?.taskId == ids["top"] || $0.after?.taskId == ids["garden"] } ? nil : "skipped top/overdue"
      },
      Scenario(name: "plan-week", skill: .planWeek, words: "") { r in
        let o = ops(r)
        guard o.count >= 3 else { return "ops=\(o.count)" }
        return o.contains { $0.after?.taskId == ids["top"] } ? nil : "top thing not planned"
      },
    ]
  }

  func testEval() async throws {
    let env = ProcessInfo.processInfo.environment
    try XCTSkipUnless(env["DOBEAR_EVAL"] != nil)
    let reps = Int(env["DOBEAR_EVAL_REPS"] ?? "3") ?? 3
    let smart = env["DOBEAR_EVAL_SMART"] == "1"
    let out = URL(fileURLWithPath: env["DOBEAR_EVAL_OUT"] ?? NSTemporaryDirectory() + "eval.jsonl")
    let only = env["DOBEAR_EVAL_ONLY"].map { Set($0.split(separator: ",").map(String.init)) }
    let (data, events, ids) = world(smart: smart)
    var provider = LMStudioProvider(settings: data.settings.ai)
    provider.model = env["DOBEAR_EVAL_MODEL"]
    provider.temperature = env["DOBEAR_EVAL_TEMP"].flatMap(Double.init)
    provider.structured = env["DOBEAR_EVAL_SCHEMA"] != "0"
    if let r = env["DOBEAR_EVAL_REASONING"] { provider.reasoning = r }
    let config = "model=\(provider.model ?? "?") temp=\(provider.temperature.map { "\($0)" } ?? "default") smart=\(smart) schema=\(provider.structured) reasoning=\(provider.reasoning)"
    if !FileManager.default.fileExists(atPath: out.path) { FileManager.default.createFile(atPath: out.path, contents: nil) }
    let handle = try FileHandle(forWritingTo: out)
    handle.seekToEndOfFile()
    for s in scenarios(ids) where only?.contains(s.name) ?? true {
      for rep in 0..<reps {
        var input = CoachInput(data: data)
        input.now = now
        input.events = events
        input.words = s.words
        input.history = s.history
        input.historyLimit = 3
        if s.skill == .coachChat {
          var scope = CoachScope.suggested(for: s.words, goals: data.goals)
          if let share = s.share { scope.shares = share }
          input.scope = scope
        }
        let p = ContextGateway.preview(skill: s.skill, input: input)
        let log = AIRequestLogEntry(skill: s.skill.rawValue, provider: .lmStudio, sharedSummary: [], characterCount: 0, outcome: "")
        let t0 = Date()
        var firstTry = true
        var failure: String?
        var message = ""
        var raw = ""
        do {
          var result: SkillResult
          do {
            raw = try await provider.complete(p.request)
            result = try SkillValidator.decode(raw, preview: p, log: log)
          } catch {
            firstTry = false
            result = try SkillValidator.decode(try await provider.complete(p.repairRequest()), preview: p, log: log, allowIncompleteFallback: true)
          }
          message = result.message
          failure = s.check(result)
        } catch {
          failure = "error: \(error.localizedDescription)"
        }
        let row: [String: Any] = [
          "config": config, "scenario": s.name, "rep": rep, "pass": failure == nil, "firstTry": firstTry,
          "failure": failure ?? "", "seconds": Date().timeIntervalSince(t0), "chars": p.characterCount,
          "message": String(message.prefix(400)), "raw": String(raw.prefix(1500)),
        ]
        handle.write(try JSONSerialization.data(withJSONObject: row) + Data("\n".utf8))
        print("EVAL", config, s.name, rep, failure ?? "PASS", String(format: "%.1fs", Date().timeIntervalSince(t0)))
      }
    }
    try handle.close()
  }
}
