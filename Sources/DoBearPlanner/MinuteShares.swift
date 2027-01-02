import Foundation

public enum MinuteShares {
    /// Whole minutes for each part that add up to the whole, rounded down like the total beside them. Rounding each
    /// part down by itself loses minutes (43, 3, 2 and 1 under a 50 min total).
    public static func split(_ seconds: [Double]) -> [Int] {
        let parts = seconds.map { max(0, $0) / 60 }
        var out = parts.map { Int($0) }
        let missing = Int(parts.reduce(0, +) + 0.0001) - out.reduce(0, +)
        let byRemainder = parts.indices.sorted { (parts[$0] - Double(out[$0]), $1) > (parts[$1] - Double(out[$1]), $0) }
        for i in byRemainder.prefix(max(0, missing)) { out[i] += 1 }
        return out
    }
}
