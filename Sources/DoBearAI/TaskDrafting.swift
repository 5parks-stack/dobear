import Foundation
import DoBearCore
import DoBearPlanner

/// Deterministic clean-up for drafted task text: short names, explanations in notes, realistic minutes.
public enum TaskText {
  public static let maxTitleWords = 6
  /// Milestones are results, not calendar blocks, so they have room for the whole phrase.
  public static let maxMilestoneWords = 10
  /// Goals keep the user's own phrase.
  public static let maxGoalWords = 12
  private static let trailing: Set<String> = [
    "a", "an", "the", "and", "or", "to", "for", "of", "with", "in", "on", "at", "by", "from", "right", "after", "before",
    "such", "as", "so", "that", "then", "into", "each", "every", "your", "my",
  ]

  /// Splits a drafted title into a short name (at most `maxWords` words) and a note.
  /// When the title is shortened, the full original sentence goes into the note, so nothing is lost.
  public static func split(_ raw: String, note: String? = nil, maxWords: Int = maxTitleWords) -> (title: String, note: String) {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let extra = (note ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    var head = text
    for sep in [": ", " — ", " – ", " - ", " (", "; ", ", ", ". ", " so that ", " so ", " until ", " because "] {
      if let r = head.range(of: sep), head.distance(from: head.startIndex, to: r.lowerBound) >= 3 {
        head = String(head[..<r.lowerBound])
      }
    }
    var words = head.split(whereSeparator: \.isWhitespace).map(String.init)
    if words.count > maxWords { words = Array(words.prefix(maxWords)) }
    while words.count > 1, let last = words.last, trailing.contains(last.lowercased().trimmingCharacters(in: .punctuationCharacters)) {
      words.removeLast()
    }
    var title = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:.-–— "))
    if title.isEmpty { title = String(text.prefix(40)) }
    if let first = title.first, first.isLowercase { title = first.uppercased() + title.dropFirst() }
    let cut = title != text.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
    var notes: [String] = []
    if cut { notes.append(text.hasSuffix(".") || text.hasSuffix("…") ? text : text + ".") }
    if !extra.isEmpty, !notes.contains(extra) { notes.append(extra) }
    return (title, notes.joined(separator: "\n"))
  }

  /// Minutes stated in text, such as "5-minute", "30 min", "1h", "1.5 hours" or "1h 30m". Nil when none.
  public static func minutes(in text: String) -> Int? {
    let pattern = #"(\d+(?:[.,]\d+)?)\s*-?\s*(hours?|hrs?|h|minutes?|mins?|m)\b(?:\s*(\d+)\s*-?\s*(minutes?|mins?|m)\b)?"#
    guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
    let ns = text as NSString
    guard let m = re.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
    let value = Double(ns.substring(with: m.range(at: 1)).replacingOccurrences(of: ",", with: ".")) ?? 0
    let unit = ns.substring(with: m.range(at: 2)).lowercased()
    var total = unit.hasPrefix("h") ? value * 60 : value
    if m.range(at: 3).location != NSNotFound { total += Double(ns.substring(with: m.range(at: 3))) ?? 0 }
    return total.rounded() > 0 ? Int(min(600, max(5, total.rounded()))) : nil
  }

  /// A realistic estimate: the proposed minutes when valid (5…600), else a duration stated in the text, else 30.
  public static func estimate(title: String, note: String = "", proposed: Int? = nil) -> Int {
    if let p = proposed, (5...600).contains(p) { return p }
    return minutes(in: title) ?? minutes(in: note) ?? 30
  }
}

extension TaskText {
  /// Older drafts carried only prose. Restrict the fallback to explicit sequencing.
  public static func mustComeFirst(_ text: String) -> Bool {
    text.lowercased().range(of: #"\b(before (?:the |your |our |my )?(?:first (?:\w+ )?(?:session|lesson|visit|meeting|class|run)|anything else|starting|you start|the rest)|must (?:come|happen|be done) first|do this first)\b"#, options: .regularExpression) != nil
  }
}
