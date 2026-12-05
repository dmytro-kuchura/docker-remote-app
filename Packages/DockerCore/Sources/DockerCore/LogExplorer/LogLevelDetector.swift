import Foundation

/// Guesses the severity of a log line.
///
/// Structured fields win (`level`, `severity`, `lvl`…). Otherwise the start of the line is
/// scanned for a level word: uppercase anywhere (`ERROR`, `WARN`), lowercase only where loggers
/// put it (`[error]`, `<warn>`, `level: …`, `error:` at the start), so prose such as
/// "no error occurred" is not taken for an error. glog prefixes (`E1205 10:00:00…`) count too.
public enum LogLevelDetector {
    static let levelFieldNames = [
        "level", "lvl", "severity", "log.level", "loglevel", "log_level", "levelname", "level_name", "@l", "@level",
    ]
    /// How much of the line is scanned for a level word.
    static let scanLength = 160

    public static func detect(message: String, fields: [String: String]) -> LogLevel {
        for name in levelFieldNames {
            if let value = fields[name], let level = LogLevel(name: value) {
                return level
            }
        }
        return detect(in: message)
    }

    static func detect(in message: String) -> LogLevel {
        let scalars = Array(message.unicodeScalars.prefix(scanLength))
        if let glog = glogLevel(scalars) {
            return glog
        }
        var index = 0
        var isFirstWord = true
        while index < scalars.count {
            guard isLetter(scalars[index]) else {
                index += 1
                continue
            }
            let start = index
            while index < scalars.count, isLetter(scalars[index]) { index += 1 }
            let length = index - start
            // Single letters (the T and Z of ISO timestamps) do not end the leading position.
            defer { if length > 1 { isFirstWord = false } }
            guard (3...11).contains(length) else { continue }
            let word = String(String.UnicodeScalarView(scalars[start..<index]))
            guard let level = wordLevel(word) else { continue }

            let before = start > 0 ? scalars[start - 1] : nil
            let after = index < scalars.count ? scalars[index] : nil
            let isUppercase = word == word.uppercased()
            let isEnclosed = (before == "[" && after == "]") || (before == "<" && after == ">") || (before == "(" && after == ")")
            let isLabel = isFirstWord && (after == ":" || after == "]")
            if isUppercase || isEnclosed || isLabel {
                return level
            }
        }
        return .unknown
    }

    /// Words that name a level. Single letters are left out: they only count in glog prefixes.
    private static func wordLevel(_ word: String) -> LogLevel? {
        switch word.lowercased() {
        case "trace", "trc", "verbose": .trace
        case "debug", "dbg": .debug
        case "info", "inf", "notice": .info
        case "warn", "warning", "wrn": .warning
        case "error", "err", "eror", "severe", "exception": .error
        case "fatal", "crit", "critical", "panic", "emerg", "emergency": .fatal
        default: nil
        }
    }

    /// `I1205 10:00:00.000000 …`: a level letter, then month and day.
    private static func glogLevel(_ scalars: [Unicode.Scalar]) -> LogLevel? {
        guard scalars.count > 6, scalars[5] == " " else { return nil }
        guard scalars[1...4].allSatisfy({ ("0"..."9").contains($0) }) else { return nil }
        switch scalars[0] {
        case "I": return .info
        case "W": return .warning
        case "E": return .error
        case "F": return .fatal
        default: return nil
        }
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }
}
