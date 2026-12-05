import Foundation

/// Pulls fields out of structured log lines: JSON objects and logfmt `key=value` pairs.
public enum LogFieldExtractor {
    /// Nested JSON objects are flattened to dotted keys up to this depth; deeper values stay JSON.
    static let maximumDepth = 4
    /// Lines longer than this are not parsed (a guard against huge dumps).
    static let maximumLength = 16_384

    public static func fields(in message: String) -> [String: String] {
        guard message.utf8.count <= maximumLength else { return [:] }
        if let json = jsonFields(in: message) {
            return json
        }
        return logfmtFields(in: message)
    }

    // MARK: - JSON

    /// Fields of a line that is one JSON object, or nil when it is not.
    static func jsonFields(in message: String) -> [String: String]? {
        let trimmed = message.trimmingCharacters(in: .whitespaces)
        guard trimmed.first == "{", trimmed.last == "}" else { return nil }
        guard case let .object(object)? = try? JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8)) else {
            return nil
        }
        var result: [String: String] = [:]
        flatten(object, prefix: "", depth: 1, into: &result)
        return result
    }

    private static func flatten(_ object: [String: JSONValue], prefix: String, depth: Int, into result: inout [String: String]) {
        for (key, value) in object {
            let name = prefix + key
            switch value {
            case let .object(nested) where depth < maximumDepth && !nested.isEmpty:
                flatten(nested, prefix: name + ".", depth: depth + 1, into: &result)
            case .null:
                continue
            default:
                result[name] = value.text
            }
        }
    }

    // MARK: - logfmt

    /// `key=value` and `key="quoted value"` pairs anywhere in the line.
    ///
    /// Needs at least two pairs, so prose such as `retrying with n=3` does not become a field.
    static func logfmtFields(in message: String) -> [String: String] {
        guard message.contains("=") else { return [:] }
        var result: [String: String] = [:]
        let characters = Array(message.unicodeScalars)
        var index = 0
        let count = characters.count

        func isKeyCharacter(_ scalar: Unicode.Scalar) -> Bool {
            CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "." || scalar == "-" || scalar == "@"
        }

        while index < count {
            // Skip to the start of a token.
            while index < count, CharacterSet.whitespaces.contains(characters[index]) { index += 1 }
            let keyStart = index
            while index < count, isKeyCharacter(characters[index]) { index += 1 }
            let keyEnd = index
            guard keyEnd > keyStart, index < count, characters[index] == "=" else {
                // Not a pair: skip the rest of this token, including quoted text.
                skipToken(characters, &index)
                continue
            }
            index += 1
            var value = ""
            if index < count, characters[index] == "\"" {
                index += 1
                while index < count, characters[index] != "\"" {
                    if characters[index] == "\\", index + 1 < count {
                        index += 1
                    }
                    value.unicodeScalars.append(characters[index])
                    index += 1
                }
                index += 1
            } else {
                while index < count, !CharacterSet.whitespaces.contains(characters[index]) {
                    value.unicodeScalars.append(characters[index])
                    index += 1
                }
            }
            let key = String(String.UnicodeScalarView(characters[keyStart..<keyEnd]))
            result[key] = value
        }
        return result.count >= 2 ? result : [:]
    }

    private static func skipToken(_ characters: [Unicode.Scalar], _ index: inout Int) {
        var quoted = false
        while index < characters.count {
            let scalar = characters[index]
            if scalar == "\"" { quoted.toggle() }
            if !quoted, CharacterSet.whitespaces.contains(scalar) { break }
            index += 1
        }
    }
}

/// Any JSON value, decoded without Foundation's untyped `Any`.
enum JSONValue: Decodable, Sendable, Hashable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    /// The value as field text: strings unquoted, everything else as compact JSON.
    var text: String {
        switch self {
        case .null: "null"
        case let .bool(value): value ? "true" : "false"
        case let .integer(value): String(value)
        case let .number(value): value.rounded() == value && abs(value) < 1e15 ? String(Int64(value)) : String(value)
        case let .string(value): value
        case let .array(values): "[" + values.map(\.jsonText).joined(separator: ",") + "]"
        case let .object(object): "{" + object.keys.sorted().map { "\(JSONValue.string($0).jsonText):\(object[$0]!.jsonText)" }.joined(separator: ",") + "}"
        }
    }

    private var jsonText: String {
        guard case let .string(value) = self else { return text }
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
}
