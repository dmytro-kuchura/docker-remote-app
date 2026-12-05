import Foundation

/// Compact formatting for sizes, percentages and ages, in the style of Kubernetes dashboards.
public enum ResourceFormatting {
    /// Binary units with Kubernetes suffixes: `512B`, `12Ki`, `449Mi`, `2.00Gi`, `16.0Gi`, `128Gi`.
    ///
    /// Mi and smaller show whole numbers; Gi and larger show three significant digits.
    public static func bytes(_ value: UInt64) -> String {
        let units = ["B", "Ki", "Mi", "Gi", "Ti", "Pi"]
        var amount = Double(value)
        var unit = 0
        while amount >= 1024, unit < units.count - 1 {
            amount /= 1024
            unit += 1
        }
        if unit <= 2 {
            // Round first so 1023.6Mi becomes 1.00Gi rather than 1024Mi.
            let rounded = amount.rounded()
            if rounded >= 1024, unit < units.count - 1 {
                return "1.00\(units[unit + 1])"
            }
            return "\(Int(rounded))\(units[unit])"
        }
        return "\(threeSignificantDigits(amount))\(units[unit])"
    }

    /// `1.45%`, `12.3%`, `250%`.
    public static func percent(_ value: Double) -> String {
        guard value.isFinite else { return "0%" }
        return "\(threeSignificantDigits(max(0, value)))%"
    }

    /// The two largest units of an elapsed time: `45s`, `12m 5s`, `3h 44m`, `2d 5h`, `1y 23d`.
    public static func age(from start: Date, to end: Date = Date()) -> String {
        let total = max(0, Int(end.timeIntervalSince(start)))
        let minute = 60, hour = 3_600, day = 86_400, year = 365 * day
        switch total {
        case ..<minute:
            return "\(total)s"
        case ..<hour:
            return join(total / minute, "m", total % minute, "s")
        case ..<day:
            return join(total / hour, "h", total % hour / minute, "m")
        case ..<year:
            return join(total / day, "d", total % day / hour, "h")
        default:
            return join(total / year, "y", total % year / day, "d")
        }
    }

    private static func join(_ major: Int, _ majorUnit: String, _ minor: Int, _ minorUnit: String) -> String {
        minor == 0 ? "\(major)\(majorUnit)" : "\(major)\(majorUnit) \(minor)\(minorUnit)"
    }

    private static func threeSignificantDigits(_ value: Double) -> String {
        let fractionDigits: Int
        switch value {
        case ..<10: fractionDigits = 2
        case ..<100: fractionDigits = 1
        default: fractionDigits = 0
        }
        return String(format: "%.\(fractionDigits)f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}
