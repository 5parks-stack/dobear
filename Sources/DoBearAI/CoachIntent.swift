import Foundation
import DoBearCore
import DoBearPlanner

/// What the owner's own words allow. Read on this Mac, never by the model: a reply can only propose a removal the owner
/// asked for, and only a time the owner named may sit outside work hours or skip the usual gap around events.
public enum OwnerWords {
  private static func matches(_ pattern: String, _ text: String) -> [[String?]] {
    guard let r = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
    let ns = text as NSString
    return r.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
      (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }
  }
  static func has(_ pattern: String, _ text: String) -> Bool {
    text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
  }

  /// Clock times named in the text, in minutes from midnight. "at 4" counts as both 04:00 and 16:00.
  public static func clockMinutes(in text: String) -> Set<Int> {
    var out = Set<Int>()
    func add(_ hour: Int, _ minute: Int, both: Bool) {
      guard (0...23).contains(hour), (0...59).contains(minute) else { return }
      out.insert(hour * 60 + minute)
      if both && hour < 12 { out.insert((hour + 12) * 60 + minute) }
      if both && hour == 12 { out.insert(minute) }
    }
    for m in matches(#"\b(\d{1,2})(?:[:.](\d{2}))?\s*([ap])\.?m\b"#, text) {
      guard let h = m[1].flatMap({ Int($0) }), (1...12).contains(h) else { continue }
      add(h % 12 + (m[3]?.lowercased() == "p" ? 12 : 0), m[2].flatMap { Int($0) } ?? 0, both: false)
    }
    for m in matches(#"\b(\d{1,2}):(\d{2})\b(?!\s*[ap]\.?m)"#, text) {
      if let h = m[1].flatMap({ Int($0) }), let min = m[2].flatMap({ Int($0) }) { add(h, min, both: true) }
    }
    for m in matches(#"\b(?:at|to|from|for|till|until|around|about|it|@)\s+(\d{1,2})\b(?!\s*(?::|\.\d|%|[ap]\.?m|m\b|h\b|min|hour|hr|day|week|month|task|st\b|nd\b|rd\b|th\b|jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec))"#, text) {
      if let h = m[1].flatMap({ Int($0) }) { add(h, 0, both: true) }
    }
    if has(#"\b(noon|midday)\b"#, text) { out.insert(720) }
    if has(#"\bmidnight\b"#, text) { out.insert(0) }
    return out
  }

  /// Lengths the owner named, in minutes.
  static func lengths(in words: String) -> Set<Int> { BlockLength.explicitMinutes(in: words) }

  /// "yes please", "go ahead", "do it": agreeing to what the coach just offered.
  public static func agrees(_ words: String) -> Bool {
    let t = words.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.count <= 60 && has(#"^(yes|yep|yeah|yup|ya|ok|okay|sure|please do|please|do it|do that|do so|go ahead|go for it|sounds good|that works|works for me|perfect|great|fine|correct|exactly|right)\b"#, t)
      || t.count <= 60 && has(#"^(just |then |so )?(let'?s )?(do|sort|fix|handle|propose|make) (it|that|this|them|these|those|both|all|everything)( all| both| of (it|them)| changes)*( out)?( please| then| for me| now)*[.!]*$|^(both|all of (it|them|that))( please)?[.!]*$"#,
        t.replacingOccurrences(of: "’", with: "'"))
  }

  /// "put it back", "undo that": the earlier times in the chat count as named.
  static func reverts(_ words: String) -> Bool {
    has(#"\b(back to|put (it|that|them) back|undo|revert|as it was|where it was|original)\b"#, words)
  }

  /// A short answer to a question Coach asked ("2pm", "Saturday then"), read with the request it answers.
  static func withRequest(_ words: String, history: [CoachTurn]) -> String {
    guard words.count <= 40, let last = history.last, last.role == .coach, last.text.contains("?"),
      let request = history.last(where: { $0.role == .user }) else { return words }
    return request.text + "\n" + words
  }

  private static func withoutDueDates(_ text: String) -> String {
    text.replacingOccurrences(
      of: #"(?i)\b(due|deadline)\b.*?(?=[,.;!?\n]|\b(and|but|so|then|can|could|please|book|put|move|find|fit|do|plan|schedule)\b|$)"#, with: " ", options: .regularExpression)
  }

  /// The last day named, "tomorrow" or a weekday, that isn't when something is due.
  static func day(in text: String, now: Date, calendar: Calendar) -> Date? {
    let today = calendar.startOfDay(for: now)
    let names = ["sun", "mon", "tues", "wednes", "thurs", "fri", "satur"]
    guard let word = matches(#"\b(tomorrow|(sun|mon|tues|wednes|thurs|fri|satur)day)\b"#, withoutDueDates(text)).last else { return nil }
    guard let name = word[2]?.lowercased(), let i = names.firstIndex(of: name) else { return calendar.date(byAdding: .day, value: 1, to: today) }
    return calendar.nextDate(after: today.addingTimeInterval(-1), matching: DateComponents(weekday: i + 1), matchingPolicy: .nextTime)
  }

  /// Evenings, weekends and other time outside work hours, asked for in words. When something is due ("due tomorrow
  /// night") says nothing about when to do it.
  static func wantsOffHours(_ text: String) -> Bool {
    let words = withoutDueDates(text)
    return has(#"\b(evenings?|tonight|nights?|weekends?|saturdays?|sundays?|after work|before work|early|late|outside (my )?work)\b"#, words)
      || has(#"\b(after|from|until|till|before) \d{1,2}(:\d{2})?\s*(am|pm)?\b"#, words)
  }

  /// Words that can set, change or drop a lasting rule. The AI decides what the rule is; this only stops it from saving
  /// one out of a message that has nothing of the kind.
  static func mayHoldRule(_ words: String) -> Bool {
    has(#"\b(only|never|always|every|each|usually|from now on|in general|remember|rules?|forget|prefer|rather|hate|avoid|any ?more|no longer|can'?t|cannot|won'?t|don'?t|do not|not (before|after|on|in|at)|no \w+( \w+)? (before|after|on|in|at)|nothing (before|after|on|in|at)|mornings|afternoons|evenings|nights|weekends|weekdays|(mon|tues|wednes|thurs|fri|satur|sun)days|free (after|before|from|on)|any ?time)\b"#,
        words.replacingOccurrences(of: "’", with: "'"))
  }
  /// "Don't book anything before 10", "never on Fridays": about when to plan, not "leave my plan alone".
  static func limitsTimes(_ words: String) -> Bool {
    has(#"\b(only|never|don'?t|do not|no|not|nothing|can'?t)\b[^.!?]{0,40}\b(before|after|on|at|in the)\s+(\d|noon|lunch|the weekend|weekends?|weekdays?|mornings?|afternoons?|evenings?|nights?|(mon|tues|wednes|thurs|fri|satur|sun)days?)"#,
        words.replacingOccurrences(of: "’", with: "'"))
  }
  /// The message gives at least one number, so a rule's times can be checked against it.
  static func namesNumber(_ words: String) -> Bool { has(#"\d"#, words) }
  /// "after 6", "9-5", "between 7 and 9pm": every time of day a number in a rule can mean.
  static func ruleMinutes(in words: String) -> Set<Int> {
    var out = Set<Int>()
    for m in matches(#"(\d{1,2})(?:[:.](\d{2}))?\s*(?:[ap]\.?m)?"#, words) {
      guard let h = m[1].flatMap({ Int($0) }), h <= 24 else { continue }
      let minute = m[2].flatMap { Int($0) } ?? 0
      out.formUnion([h, h + 12, h == 12 ? 0 : h].filter { $0 <= 24 }.map { $0 * 60 + minute })
    }
    return out
  }
  /// This time is an exception to the rules: "just this once", "ignore my rule".
  static func makesException(_ words: String) -> Bool {
    has(#"\b(just|only) (this|for) (once|today|tomorrow|now)\b|\b(this|just) once\b|\b(ignore|break|despite|exception)\b|\banyway\b"#, words)
  }

  /// The message is about the list as a whole ("delete everything overdue", "merge the duplicates"), so all of it is sent.
  static func wholeList(_ words: String) -> Bool {
    if tooMuch(words) || agrees(words) { return false }
    return has(#"\b(everything|every (one|task|reminder)|all (of )?(my|the|these|those|them|overdue|old)|overdue|old (tasks|ones|reminders)|tasks|errands|reminders|to-?dos?|duplicates?|merge|clean ?up|tidy|backlog|unscheduled|unsorted|unplanned|how many|the list|my list|lists?|junk|clutter|old stuff|leftovers)\b"#, words)
  }

  /// The owner asked for something to be taken away.
  static func asksToRemove(_ words: String) -> Bool {
    has(#"\b(delete|remove|cancel|clear|unschedule|un-schedule|unbook|unplan|drop|scrap|bin|trash|erase|get rid|take .*\boff\b|free up|free my|skip|not going to|not doing|won'?t (do|be)|don'?t (want|need)|no longer|never ?mind|undo|revert|another time|some other time)\b"#,
        words.replacingOccurrences(of: "’", with: "'"))
  }

  /// Coach offered to take something away, in any form: "I'd take", "taking … off", "clearing". A yes then covers it.
  static func offersToRemove(_ reply: String) -> Bool {
    asksToRemove(reply) || has(#"\b(tak(e|ing|en)\b[^.?!]*\boff|com(e|es|ing) off|clear(s|ing)?|remov(e|es|ing|als?)|unschedul(e|es|ing)|delet(e|es|ing)|drop(s|ping)?|cancel(s|l?ing)?|unbook(s|ing)?|free(s|ing)? up)\b"#, reply)
  }

  /// "don't", up to the verb. "I don't have time so cancel gym" asks for it, so only words that lead up to the verb may sit between.
  private static let refusal = #"\b(?:don'?t|do not|never|without|avoid|mustn'?t)\s+(?:(?:ever|actually|just|please|you|want|wanna|wish|like|to|go|start|dare)\s+){0,4}"#

  /// "don't pin it" and "do not unpin the dentist".
  static func refusesPin(_ fixed: Bool, _ words: String) -> Bool {
    has(refusal + (fixed ? "" : "un-?") + #"pin(s|ned|ning)?\b"#, words.replacingOccurrences(of: "’", with: "'"))
  }

  /// What the owner said to leave alone: "but don't remove the intro" gives " the intro", "don't cancel it" gives " it".
  static func leavesAlone(_ words: String) -> [String] {
    matches(refusal + #"(?:remov\w*|unschedul\w*|unbook\w*|cancel\w*|clear\w*|drop\w*|skip\w*|delet\w*|scrap\w*|take\b(?=[^.;!?\n]*\boff\b))((?:(?!\b(?:but|and|just|then|so)\b)[^,.;!?\n])*)"#,
            words.replacingOccurrences(of: "’", with: "'")).map { $0[1] ?? "" }
  }

  /// A negative instruction wins even when this is a yes to an earlier offer.
  static func forbidsDeletion(_ words: String) -> Bool {
    if !leavesAlone(words).isEmpty { return true }
    // "I don't want these anymore, delete them" asks for it; "I don't want to delete them" doesn't.
    return matches(#"\b(?:don'?t|do not|never|not to|no|without|avoid|mustn'?t|cannot|can'?t)\s+((?:\w+\s+){0,5}?)(delet\w*|remov\w*|eras\w*|trash\w*|bin\w*|drop\w*|get(?:ting)? rid)\b"#,
            words.replacingOccurrences(of: "’", with: "'")).contains { found in
      let gap = (found[1] ?? "").lowercased(), verb = (found[2] ?? "").lowercased()
      let unwanted = has(#"\b(want|need|longer)\b"#, gap) && !has(#"\bto\s*$"#, gap)
      let asked = ["delete", "remove", "erase", "trash", "bin", "drop", "get rid"].contains(verb)
      return !(unwanted && asked)
    }
  }

  /// Deleting is asked for in words such as these, about tasks. "Take off", "clear" or "cancel" only unbook.
  static func asksToDelete(_ words: String) -> Bool {
    guard !forbidsDeletion(words) else { return false }
    let t = words.replacingOccurrences(of: "’", with: "'")
      .replacingOccurrences(of: #"(?i)\b(delet\w*|remov\w*)\b[^.?!]*\b(from (my |the )?(calendar|schedule|day|plan)|blocks?|off\b)"#, with: " ", options: .regularExpression)
    return has(#"\b(delet(e|es|ing)|remov(e|es|ing)(?! (some|a few|a bit))|get(ting)? rid|scrap|bin|trash|erase|not going to|not doing|won'?t (do|be)|don'?t (want|need)|no longer)\b|\b(drop|cancel)\b[^.?!]*\b(task|reminder|to-?do)s?\b"#, t)
  }

  /// A request to take some of the load off, without saying what: only what may come off should.
  static func lightens(_ words: String) -> Bool {
    let t = words.replacingOccurrences(of: "’", with: "'")
    guard !forbidsChanges(t) else { return false }
    return roughWeek(t) || tooMuch(t)
      || has(#"\b(clear|free|empty)( out| up)? (my |the |this |next )?(day|today|tomorrow|weekend|(mon|tues|wednes|thurs|fri|satur|sun)day|mon|tues?|weds?|thu(rs?)?|fri|sat|sun)\b"#, t)
      || has(#"\b(tak(e|ing)|drop(ping)?|remov(e|ing)|cut(ting)?|clear(ing)?|unschedul(e|ing)|cancel(ling)?) (some|a few|a bit|a couple|something|stuff|things)\b|\bsome( of (it|them|that|these|this))? off\b|\blighten\b|\blighter (day|week|load)\b|\bfree (up )?(some|a bit of|a little) (time|space|room)\b"#, t)
  }

  /// Words that could name a block, leaving out what is to be kept and the words of the request itself.
  static func namedStems(_ words: String) -> Set<String> {
    let t = words.replacingOccurrences(of: #"(?i)\b(keep\w*|leave|except|apart from|but not|not|don'?t)\b[^,.;!?]*"#, with: " ", options: .regularExpression)
    return stems(t).subtracting(stems("monday tuesday wednesday thursday friday saturday sunday mon tue tues wed weds thu thur thurs fri sat sun next weekend off some lighten lighter clear load too much overwhelmed swamped remove unschedule cancel drop"))
  }

  /// "I'm having a bad week", "this week is too much": asking for a lighter week in so many words.
  static func roughWeek(_ words: String) -> Bool {
    let t = words.replacingOccurrences(of: "’", with: "'")
    guard !forbidsChanges(t), !has(#"\b(last|past|previous|isn'?t|wasn'?t|not) (a |an |been a |having a |such a )?(\w+ )?(bad |rough |hard |tough )?week\b"#, t) else { return false }
    let hard = #"(bad|rough|hard|tough|awful|terrible|horrible|difficult|stressful|exhausting|overwhelming|crap|shit|shitty|brutal|heavy)"#
    return has(#"\b"# + hard + #"( \w+)? week\b"#, t)
      || has(#"\bweek\b[^.?!]{0,30}\b("# + hard + #"|too much|a lot|killing me|a mess|a disaster|falling apart)\b"#, t)
      || has(#"\b(burn(t|ed|ing)? out|overwhelmed|exhausted|struggling|can'?t (cope|keep up))\b[^.?!]{0,30}\bweek\b"#, t)
      || has(#"\b(lighter|easier|quieter) week\b|\b(lighten|ease)( up)? (my |the |this )?week\b"#, t)
  }

  /// "I have too much work for the next few days", "too much going on", "I'm overwhelmed": the same, without the word "week".
  static func tooMuch(_ words: String) -> Bool {
    let t = words.replacingOccurrences(of: "’", with: "'")
    guard !forbidsChanges(t),
      !has(#"\b(last (week|month|night|year)|yesterday)\b|\b(not|never|isn'?t|aren'?t|wasn'?t|don'?t (have|feel)|didn'?t (have|feel)|no longer)( \w+){0,2} (too (much|many|busy|full|packed)|overwhelmed|overloaded|overbooked|swamped)\b"#, t),
      !has(#"^\s*(do|did|is|am|are|was|have|how|what|why|when|which|who)\b[^.!]*\?\s*$"#, t) else { return false }
    return has(#"\btoo much (work|going on|on\b|to do|stuff|happening|planned|booked|scheduled)|\btoo many (things|tasks|blocks|commitments|deadlines)\b"#, t)
      || has(#"\b(overwhelmed|overwhelming|overloaded|overbooked|over-booked|swamped|snowed under|drowning|burn(t|ed) out|stretched (too )?thin|can'?t (cope|keep up)|can'?t (do|handle|manage|fit) (it |this |that |them )?all)\b"#, t)
      || has(#"\b(day|days|schedule|calendar|plan|plate|today|tomorrow)( \w+)? (is|are|looks?|feels?)( \w+)? too (much|busy|full|packed|heavy)\b|\btoo (busy|packed)\b"#, t)
      || has(#"\b(lighten|ease)( up)? (my |the |this )?(load|day|days|schedule|calendar|plan|plate|workload)\b"#, t)
  }
  /// "I'm so behind", "I missed everything", "I don't know where to start": asking to catch up, however it is put.
  static func isBehind(_ words: String) -> Bool {
    let t = words.replacingOccurrences(of: "’", with: "'")
    guard !forbidsChanges(t), !has(#"\b(not|never|isn'?t|no longer) (\w+ )?behind\b|\?\s*$"#, t) else { return false }
    return has(#"\b(i'?m|i am|im|got|fallen|falling|way|so|really|super|far|running) (\w+ )?behind\b|\bbehind (on|with)\b|\bcatch(ing)? (me )?up\b"#, t)
      || has(#"\b(missed|skipped|did(n'?t| not) do|haven'?t done) (\w+ )?(everything|all|anything|most|a (lot|bunch|load)|loads|so much)\b"#, t)
      || has(#"\b(don'?t|dont|idk|no idea|not sure) (know )?where to (start|begin)\b|\bstart (over|fresh|again)\b"#, t)
  }
  /// How many days ahead "the next 2-3 days" reaches; three when they don't say.
  static func daysAhead(_ words: String) -> Int {
    let named = matches(#"\bnext (?:(\d{1,2})\s*(?:-|–|to|or)\s*)?(\d{1,2}) days\b"#, words).first.flatMap { $0[2] }.flatMap { Int($0) }
    return min(14, max(3, named ?? 3))
  }

  /// "Delete everything overdue" means all of it; "get rid of the old junk" doesn't reach work that belongs to a goal.
  static func meansAll(_ words: String) -> Bool { has(#"\b(everything|every|all|each|any|both|them|those|these|duplicates?|merge)\b"#, words) }

  /// "Unpin the lecture", "it doesn't have to be then any more".
  static func unpins(_ words: String) -> Bool {
    has(#"\b(un-?pin|not pinned|no longer (fixed|pinned)|(can|could) (now )?(be )?move[d]?|flexible)\b"#, words)
  }

  static func asksToPin(_ words: String) -> Bool {
    has(#"\bpin(ned)?\b"#, words) && !unpins(words) && !has(#"\b(don['’]?t|do not|not|never|no need to|without)\b[^.!?\n]*\bpin"#, words)
  }

  /// The text gives this day: "31 December", "Dec 31st", or, when it has no such date, "tomorrow" or "Thursday" this week.
  static let anyDay = #"\b(today|tonight|tomorrow|(mon|tues?|wed(nes)?|thu(rs)?|fri|sat(ur)?|sun)(day)?|\d{1,2}(st|nd|rd|th)?( of)? (jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*)\b"#
  static func states(_ day: Date, in text: String, now: Date, within: Int = 7, calendar cal: Calendar = AppCalendar.current) -> Bool {
    let month = #"(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*"#
    let dates = matches(#"\b(\d{1,2})(?:st|nd|rd|th)?(?: of)? "# + month + #"\b"#, text).map { ($0[1], $0[2]) }
      + matches(#"\b"# + month + #" (\d{1,2})(?:st|nd|rd|th)?\b(?!:)"#, text).map { ($0[2], $0[1]) }
    let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    let number = cal.component(.day, from: day), name = months[cal.component(.month, from: day) - 1]
    if !dates.isEmpty { return dates.contains { Int($0.0 ?? "") == number && $0.1?.lowercased() == name } }
    let ahead = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: day)).day ?? -1
    if ahead == 0, has(#"\b(today|tonight)\b"#, text) { return true }
    if ahead == 1, has(#"\btomorrow\b"#, text) { return true }
    let days = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    let weekday = days[cal.component(.weekday, from: day) - 1]
    return (0..<within).contains(ahead) && has(#"\b(\#(weekday)|\#(weekday.prefix(3)))\b"#, text)
  }

  /// The owner asked for this very day ("on Friday", "after Friday", "next week", "the 27th"). A day that only says when
  /// something else is ("I have class Monday", "it's due Wednesday") doesn't count.
  static func names(_ day: Date, in words: String, now: Date, calendar cal: Calendar = AppCalendar.current) -> Bool {
    let today = cal.startOfDay(for: now), date = cal.startOfDay(for: day)
    let asks = #"\b(book|put|move|schedule|plan|shift|push|place|work on|find|fit|finish|write|do|free|start|late)\b"#
    let other = #"\b(due|deadline|have|has|got|i'?m|away|busy|working|class(es)?|lectures?|exams?|tests?|shift on)\b"#
    let split = words.replacingOccurrences(of: "’", with: "'")
      .replacingOccurrences(of: #"(?i)[,;.!?\n]+|\b(and|but|so|then|because|since)\b"#, with: "\n", options: .regularExpression)
    let clauses = split.components(separatedBy: "\n").filter { clause in
      guard !has(#"\b(due|deadline|before|until|avoid|not|don'?t|by)\b"#, clause) else { return false }
      return has(asks, clause) && (!has(other, clause) || has(#"\bfree\b"#, clause))
    }
    let number = cal.component(.day, from: date), month = cal.component(.month, from: date) - 1, weekday = cal.component(.weekday, from: date) - 1
    let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    let days = ["sun(day)?s?", "mon(day)?s?", "tue(s)?(day)?s?", "wed(nes)?(day)?s?", "thu(rs?)?(day)?s?", "fri(day)?s?", "sat(ur)?(day)?s?"]
    return clauses.contains { c in
      if has(#"\b(today|tonight)\b"#, c), date == today { return true }
      if has(#"\b(tomorrow|tmrw?)\b"#, c), date == cal.date(byAdding: .day, value: 1, to: today) { return true }
      // Saturday counts wherever the person lives, as it does in speech.
      if has(#"\bweekend\b"#, c), cal.isDateInWeekend(date) || [0, 6].contains(weekday) { return true }
      if has(#"\bnext week\b"#, c), let next = cal.date(byAdding: .day, value: 7, to: today), cal.isDate(date, equalTo: next, toGranularity: .weekOfYear) { return true }
      if has(#"\b(after|from) (the )?weekend\b"#, c), !cal.isDateInWeekend(date), date.timeIntervalSince(today) < 9 * 86_400 { return true }
      if has(#"\b\#(number)(st|nd|rd|th)\b"#, c) || has(#"\b\#(number) \#(months[month])[a-z]*\b|\b\#(months[month])[a-z]* \#(number)\b"#, c) { return true }
      if has(#"\b\#(days[weekday])\b"#, c) { return true }
      return days.indices.contains { d in
        guard has(#"\b(after|from) (this |next )?\#(days[d])\b"#, c),
              let named = (0..<7).compactMap({ cal.date(byAdding: .day, value: $0, to: today) }).first(where: { cal.component(.weekday, from: $0) - 1 == d }) else { return false }
        return date > named
      }
    }
  }

  /// "don't change anything", "just tell me": an answer only, whatever else the message mentions.
  static func forbidsChanges(_ words: String) -> Bool {
    has(#"\b(do not|don'?t|dont|without|not) (move|moving|chang\w*|schedul\w*|edit\w*|touch\w*|book\w*|add\w*|propos\w*) (any|anything|things|stuff|my (plan|calendar|schedule|day|week))|\bjust (tell|answer|asking|curious|wondering|checking)\b|\bno changes\b"#,
        words.replacingOccurrences(of: "’", with: "'"))
  }

  static let common: Set<String> = [
    "the", "and", "for", "with", "that", "this", "from", "into", "about", "task", "tasks", "block", "move", "make", "need", "want",
    "today", "tomorrow", "week", "time", "have", "what", "when", "which", "will", "your", "mine", "please", "could", "would", "should",
    "work", "done", "some", "more", "less", "later", "after", "before", "schedule", "plan", "add", "put", "can", "get", "take", "first", "next",
  ]
  /// Words worth matching to a title, cut to a stem so "calls" finds "call".
  static func stems(_ text: String) -> Set<String> {
    Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
      .filter { $0.count >= 3 && !common.contains($0) }.map { String($0.prefix(5)) })
  }
}

/// A reply points at items by short refs ("slot12", "t3"), and a model can pick the wrong one while its message names the
/// right one. So each change also carries the item's title, and the two must agree before the owner sees it.
enum ItemName {
  static func plain(_ text: String) -> String {
    text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
      .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
  }
  /// `said` means `title`: the same words, or no other item fits them better.
  static func agrees(_ said: String, _ title: String, others: [String]) -> Bool {
    let a = plain(said), b = plain(title)
    if a.isEmpty || b.isEmpty || a == b { return true }
    if others.contains(where: { plain($0) == a }) { return false }
    let words = Set(a.split(separator: " "))
    func score(_ t: String) -> Double {
      let own = Set(plain(t).split(separator: " "))
      return own.isEmpty ? 0 : Double(own.intersection(words).count) / Double(own.union(words).count)
    }
    let mine = score(title)
    return mine > 0 && !others.contains { score($0) > mine }
  }
  /// The message names another item in full and none of the words of the one being changed.
  static func contradicts(message: String, changed title: String, others: [String]) -> Bool {
    let text = " " + plain(message) + " "
    let own = plain(title).split(separator: " ").filter { $0.count >= 3 }
    guard !own.isEmpty, !own.contains(where: { text.contains(" " + $0 + " ") }) else { return false }
    return others.contains { let t = plain($0); return t.count >= 5 && t != plain(title) && text.contains(" " + t + " ") }
  }
  static let mismatch = CoachRefusal("its item doesn't match its ref; look the item up again and use its own ref",
    owner: "Coach mixed it up with something else")
}

/// Why one proposed change can't be used. `forCoach` goes back to the provider in the single repair try, so it never
/// holds a title the request didn't already contain; `forOwner` is shown when the change is left out.
struct CoachRefusal: Error, Equatable {
  let forCoach: String
  let forOwner: String
  init(_ forCoach: String, owner: String) { self.forCoach = forCoach; forOwner = owner }
  static let malformed = CoachRefusal("a field is missing, unknown or out of range", owner: "Coach’s suggestion wasn’t clear")
  static let taken = CoachRefusal("it overlaps something already booked", owner: "that time is taken")
  static let past = CoachRefusal("it's in the past", owner: "that time has passed")
}

extension GatewayPreview {
  /// Only a clock attached to this request can override work hours. Someone else's
  /// appointment, a deadline or an exclusion in the same message gives no permission.
  func askedForTime(_ date: Date, title: String) -> Bool { foundOnline(date, title: title) || timeRequests(date, title: title).contains { onItsDay(date, $0) } }

  /// The start isn't Coach's own choice: the owner named it for this item, it's an event found online, they told Coach when
  /// the thing happens ("I have the dentist on Friday at 3"), or it already waits for review at that time.
  func settled(_ date: Date, title: String) -> Bool {
    foundOnline(date, title: title) || happens(date, title: title) || waits(date, title: title)
      || timeRequests(date, title: title).contains { onItsDay(date, $0) }
  }

  /// Words that name a day must name this one.
  private func onItsDay(_ date: Date, _ text: String) -> Bool {
    !OwnerWords.has(OwnerWords.anyDay, text) || OwnerWords.states(date, in: text, now: now, within: 14)
  }

  /// A pinned booking may move here: a settled time, on its own day unless the owner named another.
  func movesPinned(_ block: Block, to date: Date, title: String) -> Bool {
    settled(date, title: title) && (AppCalendar.current.isDate(date, inSameDayAs: block.start)
      || OwnerWords.states(date, in: words + (OwnerWords.agrees(words) ? "\n" + previousReply : ""), now: now, within: 14))
  }

  /// Coach's judgement decides whether a booking is pinned, but only at a start that is settled, or when the owner says to pin it.
  func pins(_ fixed: Bool?, at date: Date, title: String) -> Bool {
    foundOnline(date, title: title) ? fixed != false : fixed == true && (OwnerWords.asksToPin(words) || settled(date, title: title))
  }

  private func waits(_ date: Date, title: String) -> Bool {
    waiting.contains { set in
      (set.ops.compactMap(\.after) + (set.edits ?? []).compactMap(\.block)).contains {
        $0.start == date && $0.title.compare(title, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
      }
    }
  }

  private func happens(_ date: Date, title: String) -> Bool {
    let minute = SkillValidator.minuteOfDay(date), stems = OwnerWords.stems(title)
    let clock = #"\d{1,2}([:.]\d{2})?\s*(am|pm)?\b"#
    // The time may have come just before a question of Coach's ("how long is it?").
    return [words, wordsBefore].contains { text in
      // "It can't move", "don't let me forget" say it's fixed; they don't rule the time out.
      text.replacingOccurrences(of: #"(?i)\b(can['’]?t|cannot|can not|won['’]?t|must ?n['’]?t|don['’]?t|do not|is ?n['’]?t|not)\s+(be\s+)?(let me (forget|miss)|(let|have) (it|that|this) move|mov(e|ed|able)|shift(ed)?|chang(e|ed)|reschedul\w+|flexible|negotiable|forget|miss)\b"#, with: " ", options: .regularExpression)
        .replacingOccurrences(of: #"(?i)[;!?\n]+|\.(?!\d)|\b(but|so|then|because)\b"#, with: "\n", options: .regularExpression)
        .components(separatedBy: "\n").contains { clause in
          OwnerWords.clockMinutes(in: clause).contains(minute) && !OwnerWords.stems(clause).isDisjoint(with: stems)
            && !OwnerWords.has(#"\b(due|deadline|avoid|not|don['’]?t|can['’]?t|free)\b"#, clause)
            && !OwnerWords.has(#"\b(before|until|till|after|by)\s+((about|around|the)\s+)?"# + clock, clause)
            && onItsDay(date, clause)
        }
    }
  }

  /// Coach read this event's date and start time on the web, in this chat. The title must be about the same thing.
  func foundOnline(_ date: Date, title: String) -> Bool {
    let minute = SkillValidator.minuteOfDay(date), stems = OwnerWords.stems(title)
    return online.contains { text in
      OwnerWords.clockMinutes(in: text).contains(minute) && !OwnerWords.stems(text).isDisjoint(with: stems) && OwnerWords.states(date, in: text, now: now)
    }
  }

  /// The same words must name the clock time and the day.
  func askedOnDay(_ date: Date, title: String) -> Bool {
    foundOnline(date, title: title) || timeRequests(date, title: title).contains { OwnerWords.names(date, in: $0.hasPrefix("book ") ? $0 : "book " + $0, now: now) }
  }

  private func timeRequests(_ date: Date, title: String) -> [String] {
    let minute = SkillValidator.minuteOfDay(date)
    guard namedMinutes.contains(minute) else { return [] }
    let text = words + (OwnerWords.agrees(words) ? "\n" + previousReply : "")
    let clock = #"\d{1,2}([:.]\d{2})?\s*(am|pm)?\b"#
    let clauses = text.replacingOccurrences(of: "’", with: "'")
      // "I've got to", "don't forget to" introduce the request; they aren't about something else.
      .replacingOccurrences(of: #"(?i)\b(i'?ve |i have |i )?(got to|gotta|have to|need to)\b|\bdon'?t forget( to)?\b"#, with: " ", options: .regularExpression)
      // "Gym on Friday, 7pm" is one request.
      .replacingOccurrences(of: #"(?i),\s*(?=(at\s+)?\d{1,2}([:.]\d{2})?\s*(am|pm)?\s*([,;!?.\n]|$))"#, with: " ", options: .regularExpression)
      .replacingOccurrences(of: #"(?i)[,;!?\n]+|\.(?!\d)|\b(and|but|so|then|because)\b"#, with: "\n", options: .regularExpression)
    let offered = offeredTime(date, title: title).map { [$0] } ?? []
    return offered + clauses.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { clause in
      guard OwnerWords.clockMinutes(in: clause).contains(minute),
        !OwnerWords.has(#"\b(due|deadline|busy|have|has|got|avoid|not|don'?t|can'?t (do|make|manage|attend))\b"#, clause),
        !OwnerWords.has(#"\b(before|until|till|after|between|by)\s+((about|around|the)\s+)?"# + clock, clause)
      else { return false }
      return !OwnerWords.stems(title).isDisjoint(with: OwnerWords.stems(clause))
        || OwnerWords.has(#"\b(book|move|schedule|put|shift|start|do) (it|that|this)\b"#, clause)
    }
  }

  /// "The reading won't fit in your work hours. Would 07:00 to 08:30 tomorrow work?", then "yes". The question needn't
  /// repeat the name: the yes covers the item Coach named last just before it, at the one start it offered.
  private func offeredTime(_ date: Date, title: String) -> String? {
    guard OwnerWords.agrees(words) else { return nil }
    // DoBear's own note about what was proposed and kept follows on a line in brackets.
    let reply = previousReply.replacingOccurrences(of: #"(\n\[[^\n]*\])+\s*$"#, with: "", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard reply.hasSuffix("?") else { return nil }
    let sentences = reply.replacingOccurrences(of: #"(?<=[.!?])\s+|\n+"#, with: "\n", options: .regularExpression)
      .components(separatedBy: "\n").filter { !$0.isEmpty }
    guard sentences.count > 1, let question = sentences.last,
      OwnerWords.has(#"^(would|could|does|do|can|shall|should|how about|what about|is|want)\b"#, question),
      !OwnerWords.has(#"\b(or|not|avoid|due|deadline|before|until|till|after|between|by)\b"#, question),
      let first = question.range(of: #"\d{1,2}([:.]\d{2})?\s*([ap]\.?m\b)?"#, options: [.regularExpression, .caseInsensitive]),
      case let clock = String(question[first]), OwnerWords.clockMinutes(in: "at " + clock).contains(SkillValidator.minuteOfDay(date)),
      // "07:00" is the morning, never 19:00.
      !clock.hasPrefix("0") || AppCalendar.current.component(.hour, from: date) < 12
    else { return nil }
    let namesDay = OwnerWords.has(#"\b(today|tonight|tomorrow|(mon|tues|wednes|thurs|fri|satur|sun)day|\d{1,2}(st|nd|rd|th)?\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec))"#, question)
    guard OwnerWords.names(date, in: "book " + question, now: now)
      || !namesDay && OwnerWords.names(date, in: "book " + sentences.suffix(2).joined(separator: " "), now: now) else { return nil }
    let said = sentences[sentences.count - 2].components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
    func last(_ name: String) -> Int? {
      let stems = OwnerWords.stems(name)
      return said.lastIndex { !OwnerWords.stems($0).isDisjoint(with: stems) }
    }
    guard let mine = last(title) else { return nil }
    let others = slots.values.map(\.task.title).filter { $0 != title }
    return others.contains { (last($0) ?? -1) >= mine } ? nil : question
  }

  /// A date-only deadline holds through that day. A clock deadline holds through that minute.
  func checkDeadline(_ due: Date?, start: Date, end: Date) throws -> Bool {
    guard let due else { return false }
    let cal = AppCalendar.current
    let limit = cal.startOfDay(for: due) == due ? cal.date(byAdding: .day, value: 1, to: due)! : due
    guard limit > now, end > limit else { return false }
    let text = words + (OwnerWords.agrees(words) ? "\n" + previousReply : "")
    let late = text.range(of: #"(?i)\b(late is (fine|ok|okay)|can go in late|even (if|though) .{0,24}late)\b"#, options: .regularExpression) != nil
    guard late || (cal.startOfDay(for: start) > cal.startOfDay(for: due) && OwnerWords.names(start, in: text, now: now)) else {
      throw CoachRefusal("would end after its due date; find time before it, or leave it and say it doesn't fit", owner: "that’s after its due date")
    }
    return true
  }
}
