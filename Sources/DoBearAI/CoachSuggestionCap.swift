import Foundation
import DoBearPlanner

/// The Coach page shows at most `limit` suggestions in total across "Noticed" nudges and Next steps,
/// ranked by importance with the two lists interleaved (not "all nudges first").
public enum CoachSuggestionCap {
  public static let limit = 8

  /// Importance of a Next-steps card on the nudge weight scale (0-100). Earlier cards (already ranked) win ties.
  public static func weight(kind: InsightStats.Recommendation.Kind, index: Int) -> Int {
    let base: Int
    switch kind {
    case .move, .split: base = 68
    case .schedule: base = 62
    case .protect: base = 52
    case .rest: base = 48
    }
    return base - index
  }

  /// Which items survive, as indices into each input. Inputs are in display order; ties favour nudges, then position.
  public static func keep(nudgeWeights: [Int], recWeights: [Int], limit: Int = limit) -> (nudges: [Int], recs: [Int]) {
    struct Entry { var weight: Int; var isNudge: Bool; var index: Int }
    var all = nudgeWeights.enumerated().map { Entry(weight: $0.element, isNudge: true, index: $0.offset) }
    all += recWeights.enumerated().map { Entry(weight: $0.element, isNudge: false, index: $0.offset) }
    all.sort { a, b in
      if a.weight != b.weight { return a.weight > b.weight }
      if a.isNudge != b.isNudge { return a.isNudge }
      return a.index < b.index
    }
    let top = all.prefix(max(0, limit))
    return (top.filter(\.isNudge).map(\.index).sorted(), top.filter { !$0.isNudge }.map(\.index).sorted())
  }

  public static func apply(nudges: [Nudge], recs: [InsightStats.Recommendation], limit: Int = limit)
    -> (nudges: [Nudge], recs: [InsightStats.Recommendation]) {
    let k = keep(
      nudgeWeights: nudges.map(\.weight),
      recWeights: recs.enumerated().map { weight(kind: $0.element.kind, index: $0.offset) }, limit: limit)
    return (k.nudges.map { nudges[$0] }, k.recs.map { recs[$0] })
  }
}
