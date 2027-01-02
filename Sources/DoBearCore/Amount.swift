import Foundation

/// Numbers people type for goals. A slip of the keyboard (twenty nines, "inf") must never reach the planner:
/// it can't be counted in whole minutes, and what isn't a number can't be saved.
public enum Amount {
    public static let limit = 1_000_000_000.0

    static func sane(_ v: Double, _ range: ClosedRange<Double> = -limit...limit) -> Double {
        v.isFinite ? min(range.upperBound, max(range.lowerBound, v)) : 0
    }

    /// "12", or "2.5" when there is a part left over.
    public static func text(_ v: Double) -> String {
        let v = sane(v)
        return v == v.rounded() ? "\(Int(v))" : String(format: "%.1f", v)
    }

    /// "72.5", "72,5", and "1,500" or "1.500" where the reader's region groups thousands that way.
    public static func typed(_ text: String, locale: Locale = .autoupdatingCurrent) -> Double? {
        var s = text.filter { !$0.isWhitespace }
        if let g = locale.groupingSeparator, g == "," || g == "." {
            let group = NSRegularExpression.escapedPattern(for: g), point = g == "," ? #"\."# : ","
            if s.range(of: "^[-+]?[0-9]{1,3}(\(group)[0-9]{2,3})*\(group)[0-9]{3}(\(point)[0-9]+)?$", options: .regularExpression) != nil {
                s = s.replacingOccurrences(of: g, with: "")
            }
        }
        s = s.replacingOccurrences(of: ",", with: ".")
        guard s.range(of: #"^[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)$"#, options: .regularExpression) != nil, let v = Double(s), abs(v) <= limit else { return nil }
        return v
    }
}
