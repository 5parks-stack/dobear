import DoBearCore
import Foundation

/// Whether a goal's weekly plan can reach its target by its end. Plain sums, no AI.
public enum GoalSums {
  public enum Unit: Sendable { case sessions, hours }

  /// What the plan reaches when it falls short, and what each week would need instead.
  public struct Shortfall: Equatable, Sendable {
    public let unit: Unit
    public let target: Int
    public let reached: Int
    /// Sessions a week, or hours a week in half-hour steps.
    public let weekly: Double
  }

  private static let sessionWords: Set<String> = [
    "session", "workout", "visit", "class", "lesson", "practice", "run", "training", "gym", "ride", "swim",
  ]

  public static func unit(_ text: String) -> Unit? {
    let words = text.lowercased().split { !$0.isLetter }.map(String.init)
    if words.contains(where: { ["h", "hr", "hrs", "hour", "hours"].contains($0) }) { return .hours }
    let singular = words.flatMap { w in [w, w.hasSuffix("es") ? String(w.dropLast(2)) : w, w.hasSuffix("s") ? String(w.dropLast()) : w] }
    return singular.contains(where: sessionWords.contains) ? .sessions : nil
  }

  /// nil when the plan reaches the target, or the unit isn't something the calendar counts.
  public static func shortfall(target: Double?, unit text: String, sessions: Int, weekMinutes: Int, days: Int) -> Shortfall? {
    guard let target, target > 0, target < 10_000, days > 0, let unit = unit(text) else { return nil }
    let weeks = Double(days) / 7
    let weekly = unit == .sessions ? Double(sessions) : Double(weekMinutes) / 60
    guard weekly > 0 else { return nil }
    // Half a session of rounding is not a shortfall.
    let reached = Int((weekly * weeks).rounded())
    guard Double(reached) < target else { return nil }
    let need = target / weeks
    return Shortfall(unit: unit, target: Int(target.rounded(.up)), reached: reached,
                     weekly: unit == .sessions ? (need - 0.05).rounded(.up) : (need * 2).rounded(.up) / 2)
  }

  /// Hours a week a goal can be raised to while all goals stay within a comfortable share of the free time.
  /// nil when that leaves less than an extra hour.
  public static func raised(_ current: Double, to wanted: Double, total: Double, free: Double?) -> Double? {
    let room = free.map { $0 * Defaults.comfortableShare - total } ?? .infinity
    let hours = (min(wanted, current + room) * 2).rounded(.down) / 2
    return hours >= current + 1 ? hours : nil
  }

  /// `text` with a whole number swapped: "Go 23 times" to "Go 18 times", never touching "2300" or "2.23".
  public static func replacing(_ old: Int, with new: Int, in text: String) -> String {
    text.replacingOccurrences(of: "(?<![0-9.,])\(old)(?![0-9]|[.,][0-9])", with: "\(new)", options: .regularExpression)
  }

  public static func mentions(_ number: Int, in text: String) -> Bool {
    replacing(number, with: number + 1, in: text) != text
  }
}
