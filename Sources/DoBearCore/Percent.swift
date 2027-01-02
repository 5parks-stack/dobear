import Foundation

/// The one rounding rule for percentages: to the nearest whole percent, halves up (62.5 → 63). SwiftUI's
/// `.formatted(.percent)` rounds halves to even (62.5 → 62), so screens that mixed the two disagreed; don't use it.
public enum Percent {
    /// 0.625 → 63. Values that aren't numbers read as 0.
    public static func whole(_ fraction: Double) -> Int {
        fraction.isFinite ? Int((fraction * 100).rounded()) : 0
    }
    /// "63%".
    public static func text(_ fraction: Double) -> String { "\(whole(fraction))%" }
}
