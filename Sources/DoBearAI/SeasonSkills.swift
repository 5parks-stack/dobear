import Foundation
import DoBearCore

/// A setup question. `goal` names the goal it is about (nil = about the season as a whole).
public struct InterviewQuestion: Codable, Hashable, Sendable {
    public let prompt: String
    public let options: [String]
    public var goal: String?
    public init(prompt: String, options: [String], goal: String? = nil) {
        self.prompt = prompt
        self.options = options
        self.goal = goal
    }
}

/// A goal the coach heard in the user's words, before any detail is drafted.
public struct ScannedGoal: Codable, Hashable, Sendable {
    public let title: String
    public let kind: GoalKind
    public init(title: String, kind: GoalKind) { self.title = title; self.kind = kind }
}

/// `seasonInterview`: the goals heard plus the questions needed to plan them.
public struct SeasonScan: Sendable {
    public let goals: [ScannedGoal]
    public let questions: [InterviewQuestion]
}

/// A drafted key task: a short name, an optional note and a realistic estimate in minutes.
public struct SeasonTaskDraft: Hashable, Sendable {
    public let title: String
    public let note: String
    public let minutes: Int
    public let beforeOthers: Bool
    public init(title: String, note: String = "", minutes: Int? = nil, beforeOthers: Bool? = nil) {
        self.beforeOthers = beforeOthers ?? TaskText.mustComeFirst(title + " " + note)
        let split = TaskText.split(title, note: note)
        self.title = split.title
        self.note = split.note
        self.minutes = TaskText.estimate(title: title, note: note, proposed: minutes)
    }
}

public struct SeasonMilestoneDraft: Sendable {
    public let title: String
    public let tasks: [SeasonTaskDraft]
    /// Share of the goal in percent (plan drafts only; weights of one goal sum to 100).
    public var weight: Double?
    /// Season week the milestone is due in, from 1 (plan drafts only).
    public var dueWeek: Int?
    public init(title: String, tasks: [SeasonTaskDraft], weight: Double? = nil, dueWeek: Int? = nil) {
        self.title = title; self.tasks = tasks; self.weight = weight; self.dueWeek = dueWeek
    }
}

/// One fully drafted season goal (`draftSeasonGoals`).
public struct SeasonPlanGoal: Sendable {
    public let title: String
    public let kind: GoalKind
    public let why: String
    public let priority: GoalPriority
    /// Honest hours a week the goal needs.
    public let weeklyHours: Double
    /// One line on where the hours come from.
    public let hoursBasis: String
    public let done: String
    public let target: Double?
    public let unit: String?
    /// Outcome goals: the exam or result date.
    public let resultDue: Date?
    public let ifThen: [GoalObstacle]
    public let milestones: [SeasonMilestoneDraft]
    public let outlook: GoalOutlook?
}

/// How likely a drafted goal is to work out as planned, and what would make it safer.
public struct GoalOutlook: Codable, Hashable, Sendable {
    public enum Level: String, Codable, CaseIterable, Sendable { case comfortable, tight, unlikely }
    public let level: Level
    public let why: String
    /// More hours a week, when more hours would help.
    public let saferHours: Double?
    /// The fix when hours wouldn't help: a lower target, a later date.
    public let saferPlan: String?
    public init(level: Level, why: String, saferHours: Double? = nil, saferPlan: String? = nil) {
        self.level = level; self.why = why; self.saferHours = saferHours; self.saferPlan = saferPlan
    }
}

/// The three voices for the season letter. All first person, present tense, identity-led and wildly optimistic.
public enum LetterTone: String, CaseIterable, Codable, Sendable {
    /// "Of course I can": proving it, confident, a little defiant.
    case prove
    /// "I'm allowed to want all of it": ambition and appetite, growth with no ceiling.
    case want
    /// "It's already who I am": calm certainty, writing as if it is already true.
    case already

    /// The answer the user picks in setup.
    public var choice: String {
        switch self {
        case .prove: return "Watch me prove it"
        case .want: return "I want all of it"
        case .already: return "It’s already who I am"
        }
    }
}

/// The identity-led season letter: an opening line and a full letter (about 150 to 200 words).
public struct SeasonLetter: Hashable, Sendable {
    /// The opening line, e.g. "This season I’m becoming someone who does the things other people only talk about."
    public let identity: String
    /// The rest of the letter, paragraphs separated by blank lines, no sign-off.
    public let body: String
    public let tone: LetterTone
    /// "When it gets hard, I…", from their if-then plans. Kept for the manifesto, not shown in the letter.
    public let whenHard: String
    public init(identity: String, body: String, tone: LetterTone, whenHard: String) {
        self.identity = identity; self.body = body; self.tone = tone; self.whenHard = whenHard
    }
}

public struct SeasonPlanDraft: Sendable {
    public let goals: [SeasonPlanGoal]
    public let letter: SeasonLetter?
}

public enum SeasonSkillDraft: Sendable {
    case scan(SeasonScan)
    case plan(SeasonPlanDraft)
    case milestones([SeasonMilestoneDraft])
}

enum SeasonSkills {
    static let kinds = GoalKind.allCases.map(\.rawValue)

    private static let text: [String: Any] = ["type": "string", "minLength": 1, "maxLength": 500]
    private static func nullable(_ type: String) -> [String: Any] { ["type": [type, "null"]] }
    private static func object(_ fields: [String: Any]) -> [String: Any] {
        ["type": "object", "properties": fields, "required": fields.keys.sorted(), "additionalProperties": false]
    }
    private static func array(_ items: [String: Any], _ range: ClosedRange<Int>) -> [String: Any] {
        ["type": "array", "minItems": range.lowerBound, "maxItems": range.upperBound, "items": items]
    }
    private static var taskSchema: [String: Any] {
        object(["beforeOthers": ["type": "boolean"], "title": ["type": "string", "minLength": 1, "maxLength": 60],
                "note": ["type": ["string", "null"], "maxLength": 500] as [String: Any],
                "minutes": ["type": "integer", "minimum": 5, "maximum": 600]])
    }

    static func schema(_ skill: CoachSkill) -> [String: Any] {
        switch skill {
        case .seasonInterview:
            let goal = object(["title": text, "kind": ["enum": kinds]])
            let question = object(["prompt": text, "goal": nullable("string"),
                                   "options": ["type": "array", "maxItems": 4, "items": text] as [String: Any]])
            return object(["goals": array(goal, 1...8), "questions": array(question, 3...8)])
        case .draftSeasonGoals:
            let milestone = object(["title": text, "weight": ["type": "number", "minimum": 1, "maximum": 100],
                                    "dueWeek": ["type": "integer", "minimum": 1], "tasks": array(taskSchema, 1...5)])
            let ifThen = object(["if": text, "then": text])
            let goal = object([
                "title": text, "kind": ["enum": kinds], "why": text, "priority": ["enum": ["must", "worth"]],
                "weeklyHours": ["type": "number", "minimum": 0.5, "maximum": 80], "hoursBasis": text, "done": text,
                "target": ["type": ["number", "null"], "exclusiveMinimum": 0] as [String: Any], "unit": nullable("string"),
                "resultDue": nullable("string"), "ifThen": array(ifThen, 1...3), "milestones": array(milestone, 2...6),
                "outlook": object(["level": ["enum": GoalOutlook.Level.allCases.map(\.rawValue)], "why": ["type": "string", "minLength": 1, "maxLength": 120],
                                   "saferHours": ["type": ["number", "null"], "minimum": 0.5, "maximum": 80] as [String: Any],
                                   "saferPlan": ["type": ["string", "null"], "maxLength": 120] as [String: Any]]),
            ])
            let letter = object(["tone": ["enum": LetterTone.allCases.map(\.rawValue)], "identity": ["type": "string", "maxLength": 120],
                                 "body": ["type": "string", "minLength": 400, "maxLength": 1250], "whenHard": text])
            return object(["goals": array(goal, 1...6), "letter": letter])
        default:
            return object(["milestones": array(object(["title": text, "tasks": array(taskSchema, 1...4)]), 1...4)])
        }
    }

    /// How drafts treat the user's "Not doing this season" list.
    private static let limits = "If they list what they are not doing this season, those are limits: never add a milestone, task, session or time that breaks one. "

    static func instruction(_ skill: CoachSkill) -> String {
        switch skill {
        case .seasonInterview:
            return "Read the user's words about the season ahead. List every distinct goal they describe, never dropping one, as a title of at most 8 words, "
                + "with its kind: outcome (an exam, test or result on a date), project (something to build, ship or finish), stretch (an ambitious attempt that may not come off), "
                + "keepUp (keep something steady inside a range, like weight, grades or an inbox), standard (anything else). "
                + "Improve each title: a clear result that starts with a verb, spelling fixed, vague wording made plain, their numbers, dates and names kept. "
                + "Never add a number, date or ambition they didn't give; ask about it instead. Split a line only when it holds goals that need separate plans. "
                + "Ask 4 to 8 concise questions you need answered to plan each goal realistically: exam, event or deadline dates; current level or progress; "
                + "courses, materials or coaching already in place; fixed commitments; how much time they can really give; what usually derails them. "
                + "Prioritise missing details that change the first week: existing routines, what is already booked, starting point, prerequisites and recovery. "
                + "Do not repeat answered questions or ask for session count, length or weekdays; the app collects these separately. Be specific to their goals and name them. Set goal to the goal title a question is about, or null for the season as a whole. "
                + "Options are up to 4 short suggested answers, or an empty array when only a written answer makes sense. "
                + "Do not ask how to rank or prioritise goals; the user orders them separately."
        case .draftSeasonGoals:
            return "Draft the full season plan from the user's words, their answers, their goal order (first = most important) and their free hours. "
                + "Use only goals in the final ranked list, in that order, retaining their exact titles. Treat earlier ideas as context. "
                + "Respect separate session lengths. Each recurring task represents one session, never a weekly total. Start with actions feasible this week, "
                + "honour existing progress and prerequisites, and put later work in later milestones. Prefer 2 to 4 milestones and 1 to 2 tasks each unless more are needed. "
                + "For every goal: a short title (at most 8 words); its kind (outcome, project, stretch, keepUp or standard); why it matters in their words; "
                + "priority must for the top goals and worth for the rest; weeklyHours = the hours a week that make the goal comfortable to reach, not the bare minimum. Work it out: "
                + "the total hours it needs from where they are now, using known effort where it exists (official study-hour guidance for exams, standard training plans for races, "
                + "typical scope for projects), plus about a fifth for slow weeks, divided by the weeks they really have (up to the exam or result date, not the whole season). "
                + "When they have plenty of free hours, never leave a goal tight that more hours would make safe: give it those hours in this draft, "
                + "up to what a person can use well (rest days for training, about 5 focused hours a day for study) and with all goals together inside their comfortable total. "
                + "If the goals need more than that, still give honest numbers, the app asks them to trade off; "
                + "hoursBasis = one short line with that sum, like \"60 h over 4 weeks\"; done = what done looks like, concrete and checkable; "
                + "target and unit together for a countable goal, else null for both; keep a target they gave, and never invent one their hours or sessions can’t reach; resultDue = the exam or result date as YYYY-MM-DD for outcome goals when known, else null; "
                + "ifThen = 1 to 3 concrete if-then plans for their likely obstacles; milestones = 2 to 6 in order, each with a weight in percent (a goal's weights sum to 100), "
                + "the season week it is due (ascending, within the season, before any exam date), and 1 to 5 key tasks. "
                + "The first milestone's tasks add up to about one week of that goal's hours. Set beforeOthers true only for a prerequisite to the rest of this goal, otherwise false. Put prerequisites first. For outside approval, allow time to arrange it and say to tick only once confirmed. Each task title is a short name of at most 6 words; put any explanation in note, or null; "
                + "minutes is a realistic estimate from 5 to 600. "
                + "outlook = your honest view of the goal at these hours and sessions: level comfortable, tight or unlikely; why in at most 12 words; "
                + "saferHours = the hours a week that would make it comfortable, or null when it already is or hours wouldn’t help; "
                + "saferPlan = when hours wouldn’t help, one concrete change in at most 12 words, like a lower target, a later date or more sessions, else null. "
                + "Before you reply, check the sums for every goal: sessions a week times weeks reaches the target, weeklyHours times weeks covers the milestones’ work, "
                + "and nothing is due after its exam. Fix what is yours to fix. What the user set themselves stays, and the outlook says so if it falls short. "
                + limits + "The letter must never go against them either, and never lists them. "
                + "letter: a short motivating letter from the user to themselves, first person, present tense, identity-led and wildly optimistic, "
                + "as if they can do anything. Never mention hours, costs, schedules, methods, obstacles, falling behind or anything negative; never lecture. "
                + "The letter is about the season as a whole and who they are becoming in it, not about the goals: it must still be true if a goal is swapped for another. "
                + "Never list, explain or describe the goals, their tasks or their targets; at most one passing glimpse of them in the whole letter. "
                + "Draw on their answers for what they care about and how they talk. Never invent personal history. "
                + "Do not use their name. tone is one of: prove (\"Of course I can\": confident, a little defiant, "
                + "aiming high is the point, every day proves who they are), want (\"I'm allowed to want all of it\": appetite and ambition, "
                + "says plainly what they want from their life, getting better every week with no ceiling), already (\"It's already who I am\": calm certainty, "
                + "they already are this person and the season just shows it). "
                + "Use the tone the user chose if their answers include one; otherwise pick the one that fits how they write and what they want. "
                + "identity = the opening line, one sentence, e.g. \"This season I’m becoming someone who…\" or \"I’m someone who…\". "
                + "body = 3 to 6 short paragraphs, 130 to 200 words in total, separated by blank lines, ending on a short punchy line; no greeting, no sign-off, no date. "
                + "whenHard = one sentence starting \"When it gets hard, I\" built from their if-then plans."
        default:
            return "For the supplied goal, propose milestones in order, each with concrete first tasks. Build on what the user has already started, their current plan or routine, their time and fixed days, and what done looks like. "
                + "Set beforeOthers true only for a prerequisite to the rest of this goal, otherwise false. Put prerequisites first. For outside approval, allow time to arrange it and say to tick only once confirmed. Each task title is a short name of at most 6 words, like \"Daily 5-min workout\"; put any explanation in note, or null. "
                + "Minutes is a realistic estimate of the least time the task actually needs; 5 is allowed. Milestone titles are short too. " + limits
        }
    }

    static func instructions(_ skill: CoachSkill) -> String {
        let data = try! JSONSerialization.data(withJSONObject: schema(skill), options: .sortedKeys)
        return instruction(skill) + " Return JSON matching this schema: " + String(decoding: data, as: UTF8.self)
    }

    // MARK: Validation

    static func validate(_ data: Data, skill: CoachSkill) throws -> SeasonSkillDraft {
        let bad = CoachError.invalid("Coach returned an incomplete season draft.")
        guard data.count <= 200_000, let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw bad }
        func valid(_ string: String) -> Bool { (1...500).contains(string.trimmingCharacters(in: .whitespacesAndNewlines).count) && string.count <= 500 }
        func str(_ o: [String: Any], _ k: String) throws -> String {
            guard let s = o[k] as? String, valid(s) else { throw bad }
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func optionalStr(_ o: [String: Any], _ k: String) throws -> String? {
            guard let v = o[k], !(v is NSNull) else { return nil }
            guard let s = v as? String, s.count <= 500 else { throw bad }
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
        func kind(_ o: [String: Any]) throws -> GoalKind {
            guard let raw = o["kind"] as? String, let k = GoalKind(rawValue: raw) else { throw bad }
            return k
        }
        // Advice only, so a malformed one is dropped, never the whole plan.
        func outlook(_ value: Any?) -> GoalOutlook? {
            guard let o = value as? [String: Any], let level = (o["level"] as? String).flatMap(GoalOutlook.Level.init(rawValue:)),
                  let why = try? str(o, "why") else { return nil }
            let hours = (o["saferHours"] as? NSNumber)?.doubleValue
            return GoalOutlook(level: level, why: why, saferHours: hours.flatMap { $0.isFinite && $0 > 0 ? min(80, ($0 * 2).rounded() / 2) : nil },
                               saferPlan: (try? optionalStr(o, "saferPlan")) ?? nil)
        }
        func unique(_ titles: [String]) -> Bool { Set(titles.map { $0.lowercased() }).count == titles.count }
        func tasks(_ list: Any?, _ range: ClosedRange<Int>) throws -> [SeasonTaskDraft] {
            guard let list = list as? [Any], range.contains(list.count) else { throw bad }
            return try list.map { item in
                if let text = item as? String {
                    guard valid(text) else { throw bad }
                    return SeasonTaskDraft(title: text)
                }
                guard let o = item as? [String: Any], Set(o.keys).isSubset(of: ["title", "note", "minutes", "beforeOthers"]) else { throw bad }
                let t = try str(o, "title")
                guard o["note"] == nil || o["note"] is NSNull || o["note"] is String else { throw bad }
                let note = (o["note"] as? String) ?? ""
                guard note.count <= 500 else { throw bad }
                var minutes: Int?
                if let m = o["minutes"], !(m is NSNull) {
                    guard let n = m as? NSNumber, n.doubleValue == n.doubleValue.rounded() else { throw bad }
                    minutes = (5...600).contains(n.intValue) ? n.intValue : nil
                }
                guard o["beforeOthers"] == nil || o["beforeOthers"] is Bool else { throw bad }
                return SeasonTaskDraft(title: t, note: note, minutes: minutes, beforeOthers: o["beforeOthers"] as? Bool)
            }
        }

        switch skill {
        case .seasonInterview:
            guard Set(root.keys) == ["goals", "questions"], let g = root["goals"] as? [[String: Any]], (1...8).contains(g.count),
                  let q = root["questions"] as? [[String: Any]], (3...8).contains(q.count) else { throw bad }
            let goals = try g.map { ScannedGoal(title: TaskText.split(try str($0, "title"), maxWords: TaskText.maxGoalWords).title, kind: try kind($0)) }
            guard unique(goals.map(\.title)) else { throw bad }
            let questions: [InterviewQuestion] = try q.map { o in
                guard Set(o.keys).isSubset(of: ["prompt", "goal", "options"]) else { throw bad }
                let options = (o["options"] as? [Any] ?? [])
                guard options.count <= 4 else { throw bad }
                let texts = try options.map { v -> String in
                    guard let s = v as? String, valid(s) else { throw bad }
                    return s.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                guard Set(texts).count == texts.count else { throw bad }
                return InterviewQuestion(prompt: try str(o, "prompt"), options: texts, goal: try optionalStr(o, "goal"))
            }
            guard unique(questions.map(\.prompt)) else { throw bad }
            return .scan(SeasonScan(goals: goals, questions: questions))

        case .draftSeasonGoals:
            guard let g = root["goals"] as? [[String: Any]], (1...6).contains(g.count),
                  Set(root.keys).isSubset(of: ["goals", "letter"]) else { throw bad }
            let day = DateFormatter()
            day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
            let goals: [SeasonPlanGoal] = try g.map { o in
                guard let p = o["priority"] as? String, let priority = GoalPriority(rawValue: p) else { throw bad }
                guard let h = (o["weeklyHours"] as? NSNumber)?.doubleValue, h.isFinite, h > 0 else { throw bad }
                let target = (o["target"] as? NSNumber)?.doubleValue
                let unit = try optionalStr(o, "unit")
                guard (target == nil) == (unit == nil), target.map({ $0.isFinite && $0 > 0 }) ?? true else { throw bad }
                let ifThen: [GoalObstacle] = (o["ifThen"] as? [[String: Any]] ?? []).prefix(3).compactMap { r in
                    guard let i = r["if"] as? String, let t = r["then"] as? String, valid(i), valid(t) else { return nil }
                    return GoalObstacle(obstacle: i.trimmingCharacters(in: .whitespacesAndNewlines), plan: t.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                guard let ms = o["milestones"] as? [[String: Any]], (1...6).contains(ms.count) else { throw bad }
                var milestones: [SeasonMilestoneDraft] = try ms.map { m in
                    let w = (m["weight"] as? NSNumber)?.doubleValue ?? 0
                    let due = (m["dueWeek"] as? NSNumber)?.intValue
                    return SeasonMilestoneDraft(title: TaskText.split(try str(m, "title"), maxWords: TaskText.maxMilestoneWords).title, tasks: try tasks(m["tasks"], 1...5),
                                                weight: w.isFinite && w > 0 ? w : nil, dueWeek: due.map { max(1, min(52, $0)) })
                }
                guard unique(milestones.map(\.title)) else { throw bad }
                // Weights are shares: rescale to 100 when the coach's don't add up.
                let total = milestones.compactMap(\.weight).reduce(0, +)
                if total > 0, abs(total - 100) > 0.5 {
                    milestones = milestones.map { var x = $0; x.weight = x.weight.map { ($0 * 100 / total).rounded() }; return x }
                }
                milestones.sort { ($0.dueWeek ?? 99) < ($1.dueWeek ?? 99) }
                return SeasonPlanGoal(
                    title: TaskText.split(try str(o, "title"), maxWords: TaskText.maxGoalWords).title, kind: try kind(o), why: (try optionalStr(o, "why")) ?? "",
                    priority: priority, weeklyHours: min(80, max(0.5, (h * 2).rounded() / 2)),
                    hoursBasis: (try optionalStr(o, "hoursBasis")) ?? "", done: (try optionalStr(o, "done")) ?? "",
                    target: target, unit: unit, resultDue: (try optionalStr(o, "resultDue")).flatMap { day.date(from: String($0.prefix(10))) },
                    ifThen: ifThen, milestones: milestones, outlook: outlook(o["outlook"]))
            }
            guard unique(goals.map(\.title)) else { throw bad }
            var letter: SeasonLetter?
            if let l = root["letter"] as? [String: Any] {
                if let i = try? str(l, "identity"), i.count <= 120, !i.contains(where: \.isNewline),
                   let body = (l["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), (400...1250).contains(body.count),
                   body.filter(\.isNewline).count <= 10,
                   let tone = (l["tone"] as? String).flatMap(LetterTone.init(rawValue:)) {
                    letter = SeasonLetter(identity: i, body: body, tone: tone, whenHard: (try? str(l, "whenHard")) ?? "")
                }
            }
            return .plan(SeasonPlanDraft(goals: goals, letter: letter))

        default:
            guard Set(root.keys) == ["milestones"], let rows = root["milestones"] as? [[String: Any]], (1...4).contains(rows.count),
                  rows.allSatisfy({ Set($0.keys) == ["title", "tasks"] }) else { throw bad }
            var result: [SeasonMilestoneDraft] = []
            for row in rows {
                result.append(SeasonMilestoneDraft(title: TaskText.split(try str(row, "title"), maxWords: TaskText.maxMilestoneWords).title, tasks: try tasks(row["tasks"], 1...4)))
            }
            guard Set(rows.compactMap { $0["title"] as? String }).count == rows.count else { throw bad }
            return .milestones(result)
        }
    }
}
