import Foundation
import DoBearCore

/// Offline plans are values. Setup assigns record IDs only when inserting them into a draft.
public enum StarterPlans {
    public struct Step: Equatable {
        public var title: String
        public var minutes: Int
    }
    public struct Stage: Equatable {
        public var title: String
        public var week: Int
        public var steps: [Step]
    }

    public static func due(kind: GoalKind, order: Int, count: Int, start: Date, deadline: Date, calendar: Calendar) -> Date {
        let first = calendar.startOfDay(for: start)
        let days = max(0, calendar.dateComponents([.day], from: first, to: calendar.startOfDay(for: deadline)).day ?? 0)
        let end = kind == .outcome ? days - 1 : days, first7 = min(6, days / 4)
        // The first step inside week one, the last at the end (the day before an exam), the rest evenly between.
        let offset = order >= count - 1 ? end : order == 0 ? first7 : max(first7, days * order / max(1, count - 1))
        return calendar.date(byAdding: .day, value: max(0, offset), to: first)!
    }

    /// Goals that are exercise: three sessions a week, later in the day, unless the user says otherwise.
    public static func isWorkout(_ title: String) -> Bool {
        title.range(of: #"\b(work[ -]?outs?|working out|gym|lift weights|weightlifting|powerlifting|calisthenics|(strength|weight|workout|gym) (training|plan|program|programme)|exercise|fitness)\b"#,
                    options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Projects that are a course of exercise ("12-week strength programme"), which need sessions and retests, not parts.
    static func isTraining(_ title: String) -> Bool {
        isWorkout(title) || title.range(of: #"\b(couch to 5k|[0-9]+ ?k (run|race|training)|(running|marathon|triathlon|cycling|swimming) (plan|program|programme|training|block))\b"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// An interview or an application: an outcome with nothing to study chapter by chapter.
    public static func hasNoSyllabus(_ title: String) -> Bool {
        title.range(of: #"\b(interviews?|apply|applying|applications?)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Tasks for a milestone the user has renamed: only its title is known.
    public static func steps(for milestone: String, minutes: Int) -> [Step] {
        let name = milestone.trimmingCharacters(in: .whitespacesAndNewlines), work = min(120, max(10, minutes))
        return [Step(title: "List what “\(name)” needs", minutes: 15),
                Step(title: "Do the first thing on the list", minutes: work),
                Step(title: "Check “\(name)” and plan what’s left", minutes: 15)]
    }

    /// Four steps from a standing start to the finish, spread over the season. Nothing is assumed done unless the user said so.
    public static func make(title: String, kind: GoalKind, weeks: Int, support: Bool = false,
                            done: String? = nil, started: String? = nil, routine: String? = nil,
                            progress: String? = nil, weeklyMinutes: Int = 0, sessions: Int = 0,
                            length: Int? = nil, days: Set<Int> = [], timing: String? = nil) -> [Stage] {
        func clean(_ text: String?) -> String { (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        let name = clean(title), finish = clean(done), prior = clean(started), habit = clean(routine)
        let running = !support && kind == .standard && name.range(of: #"\b(run|running|jog|jogging)\b"#,
            options: [.regularExpression, .caseInsensitive]) != nil
        let training = !support && isTraining(name)
        let count = max(1, sessions > 0 ? sessions : days.isEmpty ? (support ? 1 : 3) : days.count)
        let suggested = weeklyMinutes > 0 ? weeklyMinutes / count / 5 * 5 : 45
        let limit = running ? 30 : support ? 20 : 90
        let minutes = min(120, max(10, length ?? min(limit, suggested)))
        let work = min(minutes, 60)
        let last = max(1, weeks)
        var plan: [Stage] = []
        func add(_ label: String, _ week: Int, _ tasks: [(String, Int)]) {
            plan.append(Stage(title: label, week: min(last, max(1, week)), steps: tasks.map {
                Step(title: $0.0, minutes: min(120, max(10, $0.1)))
            }))
        }
        let second = 1 + (last - 1) / 3 + ((last - 1) % 3 == 2 ? 1 : 0), third = 1 + ((last - 1) * 2 + 1) / 3
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        let chosen = days.sorted().filter { (1...7).contains($0) }.map { names[$0 - 1] }.joined(separator: ", ")
        let when = [chosen, clean(timing)].filter { !$0.isEmpty }.joined(separator: ", ")
        let slot = when.isEmpty ? "Choose days and a time" : "Reserve \(when)"
        switch support ? .standard : kind {
        case .outcome where name.localizedCaseInsensitiveContains("interview"):
            add("Role and likely questions researched", 1, [
                ("Read up on who is interviewing you for “\(name)” and what they look for", 30),
                ("List the 10 questions you’re most likely to get", 25), ("Pick the examples from your own work you could use", 20)])
            add("Main answers prepared", second, [
                ("Write short notes for your first five “\(name)” answers", work), ("Write short notes for the other five", work),
                ("Prepare three questions to ask them", 15)])
            add("Every answer practised out loud", third, [
                ("Say each “\(name)” answer out loud without notes", work), ("Record two answers and listen back", 30),
                ("Rewrite the answers that sounded weak", 30)])
            add("Mock interview done", last, [
                ("Do a mock “\(name)” under real conditions", 45), ("Fix the two weakest answers", 30),
                ("Plan the day: time, place, clothes and papers", 15)])
        case .outcome where hasNoSyllabus(name):
            add("Requirements and deadline clear", 1, [
                ("List everything “\(name)” asks for, with dates", 25), ("Ask for any references or documents you need", 15),
                ("Read a strong example and note what makes it good", 25)])
            add("First full draft written", second, [
                ("Outline your answer to each part of “\(name)”", 30), ("Draft the hardest part first", minutes), ("Draft the rest", minutes)])
            add("Draft improved with feedback", third, [
                ("Ask someone you trust to read the “\(name)” draft", 15), ("Rewrite the parts they questioned", minutes),
                ("Cut it to the word limit", 30)])
            add("Application ready to send", last, [
                ("Check “\(name)” against the list of requirements", 20), ("Read it out loud and fix mistakes", 30),
                ("Send it and save a copy", 15)])
        case .outcome:
            let stage = progress ?? prior
            if stage.hasPrefix("Mostly revising") {
                add("First past paper marked", 1, [
                    ("Do a past paper for “\(name)” with a time limit", minutes), ("Mark it and list the topics that lost marks", 25),
                    ("Put those topics in order, worst first", 10)])
                add("Weakest topics studied again", second, [
                    ("Study the weakest “\(name)” topic again from the start", minutes), ("Study the next two weakest topics", minutes),
                    ("Do practice questions on all three", work)])
                add("Second past paper beats the first", third, [
                    ("Do a second “\(name)” past paper with a time limit", minutes), ("Mark it and compare it with the first", 25),
                    ("Study what still loses marks", work)])
            } else {
                let half = stage.hasPrefix("About half"), some = half || stage.hasPrefix("About a quarter")
                add("Study plan ready", 1, [
                    (some ? "List the topics still to study for “\(name)”" : "List every topic in “\(name)”", 25),
                    ("Collect your notes, books and one past paper", 20), ("Give each week its topics, leaving the last weeks for practice", 20),
                    (some ? "Study the next topic" : "Study the first topic", minutes)])
                add(half ? "Three quarters of the topics studied" : "Half the topics studied", second, [
                    ("Study the next topic on the list and make short notes", minutes), ("Do practice questions on the “\(name)” topics so far", work),
                    ("Write down what you remember without notes, then fill the gaps", 25)])
                add("All topics studied", third, [
                    ("Study the remaining “\(name)” topics and make short notes", minutes), ("Do practice questions on the newest topics", work),
                    ("Test yourself on every topic and list the weak ones", 30)])
            }
            add("Full practice paper done", last, [
                ("Study your weakest topics again", work),
                ("Do a full “\(name)” past paper under real conditions", min(120, max(45, minutes))),
                ("Mark it and correct every mistake", 30), ("Read through your short notes one last time", 25)])
        case .project where training:
            add("Starting point recorded", 1, [
                ("Choose \(count) training \(count == 1 ? "day" : "days") for “\(name)”", 10),
                ("Do an easy first session and write down the results", minutes), ("Note what felt too easy or too hard", 10)])
            add("Regular training in place", second, [
                ("Do every planned session of “\(name)” for one full week", minutes), ("Make the main session slightly harder", minutes),
                ("Change any day or time you keep missing", 10)])
            add("Clear progress since the start", third, [
                ("Repeat the first session and compare the results", minutes), ("Work on the part that improved least", minutes),
                ("Plan the last weeks of “\(name)”", 15)])
            add("Final retest done", last, [
                ("Do the last planned session of “\(name)”", minutes), ("Take an easy day, then retest against the first session", minutes),
                ("Write down what improved and what comes next", 15)])
        case .project:
            add("Plan ready", 1, [
                (finish.isEmpty ? "Decide what finished looks like for “\(name)”" : "List what “\(finish)” needs", 15),
                ("List the main parts in the order you’ll do them", 25), ("Gather what you need for the first part", 20),
                ("Start the first part", work)])
            add("First part finished", second, [
                ("Finish the first part of “\(name)”", minutes), ("Show it to someone and note what they say", 20),
                ("Adjust the plan for the other parts", 15)])
            add("Rough full version finished", third, [
                ("Work through the next part of “\(name)”", minutes), ("Finish the remaining parts, rough is fine", minutes),
                ("Go through it from start to finish and list what needs work", 30)])
            add("Final version finished", last, [
                ("Fix the biggest problem on the list", minutes), ("Ask someone for feedback on the whole thing", 20),
                ("Finish the last details of “\(name)”", work)])
        case .stretch:
            add("Ready for a first try", 1, [
                ("Find out what “\(name)” takes, from someone who has done it", 30), ("Choose a smaller version to try first", 15),
                ("Set a day and place for the first try", 10)])
            add("Smaller version done", second, [
                ("Practise the part you’re least sure of", minutes), ("Try the smaller version of “\(name)”", minutes),
                ("Note what helped and what got in the way", 10)])
            add("Harder version done", third, [
                ("Change one thing based on your notes", 15), ("Try a version closer to the real “\(name)”", minutes),
                ("Compare it with the first try", 15)])
            add("Real attempt made", last, [
                ("Plan the day of “\(name)”", 15), ("Make the real attempt", minutes), ("Write down how it went and what you’d try next", 15)])
        case .keepUp:
            add("Starting point and target range set", 1, [
                ("Choose how you’ll measure “\(name)”", 10), ("Take the first reading and write it down", 10),
                (finish.isEmpty ? "Set the lowest and highest you’re happy with" : "Write down the target range “\(finish)”", 15)])
            add("Weekly check-in in place", second, [
                ("Choose a weekly time to check “\(name)”", 10), ("Make one small change that moves it towards the range", work),
                ("Compare the latest readings with the first", 15)])
            add("In range two weeks running", third, [
                ("Work out what usually pushes “\(name)” out of range", 15), ("Choose one fix for each cause", 15),
                ("Try the fix and check the next reading", 20)])
            add("Still in range at the end of the season", last, [
                ("Look back at every reading of “\(name)”", 15), ("Keep the fixes that worked, drop the rest", 10),
                ("Decide how often to check from now on", 10)])
        case .standard where support || running || isWorkout(name) || sessions > 0 || !days.isEmpty:
            let activity = support ? "check-in" : running ? "run" : "session"
            let prepare = running ? "Choose an easy route and set out your kit" : "Prepare what you need for the first \(activity)"
            add("First week of \(activity)s done", 1, [
                ("\(slot) for “\(name)”", 10), (prepare, 10), ("Do an easy first \(activity) for “\(name)”", minutes)])
            add("Steady routine in place", second, [
                ("Check which weeks had \(count) × \(TimeFormat.duration(minutes: minutes)) of “\(name)”", 10),
                ("Change the day or time you keep missing", 10), ("Do one \(activity) that is a step harder", minutes)])
            add("Clear progress since week one", third, [
                ("Repeat your first \(activity) of “\(name)” and compare", minutes), ("Work on the part that improved least", minutes),
                ("Choose a target for the last weeks", 10)])
            add("A full season of “\(name)”", last, [
                ("Go for the target you chose", minutes), ("Write down what changed since week one", 15),
                ("Decide what to keep doing next season", 10)])
        case .standard:
            add("Target and plan clear", 1, [
                ("Decide what you want “\(name)” to look like by the end of the season", 15),
                ("List what you need to learn, get or arrange", 25), ("\(slot) to work on it", 10), ("Do the first thing on the list", work)])
            add("Basics in place", second, [
                ("Work through the next things on the “\(name)” list", minutes), ("Ask someone who has done it what they’d do first", 20),
                ("Cross off what you no longer need", 10)])
            add("Hardest part done", third, [
                ("Pick the part of “\(name)” you’ve been putting off", 10), ("Work on that part first", minutes),
                ("Check how far you are from the target and adjust", 15)])
            add("Season target reached", last, [
                ("Finish what’s left for “\(name)”", minutes), ("Compare where you are with the target", 15),
                ("Decide what comes next", 10)])
        }
        // The user's own finish line is the last milestone. "First week done" is an old placeholder topics leave out.
        if !finish.isEmpty {
            if finish.lowercased() == "first week done" { plan[3].steps.append(Step(title: finish, minutes: 15)) }
            else { plan[3].title = finish }
        }
        if !habit.isEmpty { plan[0].steps.insert(Step(title: habit, minutes: minutes), at: kind == .project ? 1 : 0) }
        if !prior.isEmpty && !["Not started", "About a quarter", "About half", "Mostly revising"].contains(prior) {
            plan[0].steps.insert(Step(title: "Continue from “\(prior)”", minutes: work), at: kind == .project ? 1 : 0)
        }
        var used = Set<String>()
        func unique(_ text: String) -> String {
            var candidate = text, n = 1
            while !used.insert(candidate.lowercased()).inserted { n += 1; candidate = "\(text) (\(n))" }
            return candidate
        }
        for i in plan.indices {
            plan[i].title = unique(plan[i].title)
            for j in plan[i].steps.indices { plan[i].steps[j].title = unique(plan[i].steps[j].title) }
        }
        return plan
    }
}
