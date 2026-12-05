import Foundation

/// A query in a subset of Kibana's query language (KQL), evaluated against ``LogRecord``s.
///
/// ```
/// timeout                         free text, case-insensitive, anywhere in the message
/// "connection reset"              a phrase
/// time*out   /HTTP\/1\.[01]/      wildcards and regular expressions
/// level:error  container:web-*    field values (exact, case-insensitive; * wildcards)
/// level:(error OR fatal)          several values for one field
/// level >= warn   status >= 500   ranges: severity for level, numbers when both sides are
/// user_id:*                       the field exists
/// error AND NOT container:db      AND (also implicit), OR, NOT or a leading -, parentheses
/// ```
///
/// Built-in fields are listed in ``LogField``; any other name is looked up in the fields
/// parsed from JSON or logfmt lines. Keywords must be uppercase, so the words "and", "or" and
/// "not" are searched as text.
public struct LogQuery: Sendable {
    public let text: String
    let root: Node?

    /// Matches every record.
    public static let all = LogQuery(text: "", root: nil)

    public var isEmpty: Bool { root == nil }

    public static func parse(_ text: String) throws(LogQueryError) -> LogQuery {
        let tokens = try Tokenizer.tokenize(text)
        guard !tokens.isEmpty else { return .all }
        var parser = Parser(tokens: tokens)
        let root = try parser.parseQuery()
        return LogQuery(text: text, root: root)
    }

    public func matches(_ record: LogRecord) -> Bool {
        root?.matches(record) ?? true
    }

    /// Text worth highlighting in matching messages: free-text and `message:` terms that are
    /// not negated.
    public var highlightTerms: [String] {
        var terms: [String] = []
        root?.collectHighlights(into: &terms, negated: false)
        var seen: Set<String> = []
        return terms.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }
}

/// A syntax error, with the character offset where it was found.
public struct LogQueryError: Error, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public let offset: Int

    public var description: String { "\(message) (at character \(offset + 1))" }
}

// MARK: - Syntax tree

extension LogQuery {
    enum Comparison: String, Sendable {
        case less = "<"
        case lessOrEqual = "<="
        case greater = ">"
        case greaterOrEqual = ">="
    }

    /// A compiled regular expression. `NSRegularExpression` is immutable and documented as
    /// safe to share between threads.
    struct Pattern: @unchecked Sendable {
        let expression: NSRegularExpression

        func matches(_ text: String) -> Bool {
            expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    enum Value: Sendable {
        /// Plain text: contained in free text, equal for fields.
        case text(String)
        /// `*` wildcards: anywhere in free text, the whole value for fields.
        case wildcard(contained: Pattern, whole: Pattern)
        case regex(Pattern)

        func matchesMessage(_ message: String) -> Bool {
            switch self {
            case let .text(text): message.range(of: text, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            case let .wildcard(contained, _): contained.matches(message)
            case let .regex(pattern): pattern.matches(message)
            }
        }

        func matchesField(_ value: String) -> Bool {
            switch self {
            case let .text(text): value.compare(text, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            case let .wildcard(_, whole): whole.matches(value)
            case let .regex(pattern): pattern.matches(value)
            }
        }
    }

    indirect enum Node: Sendable {
        case and([Node])
        case or([Node])
        case not(Node)
        case freeText(Value)
        case field(String, Value)
        case exists(String)
        case compare(String, Comparison, String)

        func matches(_ record: LogRecord) -> Bool {
            switch self {
            case let .and(nodes):
                return nodes.allSatisfy { $0.matches(record) }
            case let .or(nodes):
                return nodes.contains { $0.matches(record) }
            case let .not(node):
                return !node.matches(record)
            case let .freeText(value):
                return value.matchesMessage(record.message)
            case let .field(name, value):
                guard let fieldValue = record.value(for: name) else { return false }
                // The message is long text: search inside it, as free text does.
                if LogField.builtIn(named: name) == .message {
                    return value.matchesMessage(fieldValue)
                }
                return value.matchesField(fieldValue)
            case let .exists(name):
                return record.value(for: name) != nil
            case let .compare(name, comparison, bound):
                return Self.compare(record: record, field: name, comparison: comparison, bound: bound)
            }
        }

        private static func compare(record: LogRecord, field: String, comparison: Comparison, bound: String) -> Bool {
            if LogField.builtIn(named: field) == .level {
                guard let limit = LogLevel(name: bound), record.level != .unknown else { return false }
                return evaluate(record.level.rawValue, comparison, limit.rawValue)
            }
            guard let value = record.value(for: field) else { return false }
            if let number = Double(value), let limit = Double(bound) {
                return evaluate(number, comparison, limit)
            }
            return evaluate(value, comparison, bound)
        }

        private static func evaluate<T: Comparable>(_ lhs: T, _ comparison: Comparison, _ rhs: T) -> Bool {
            switch comparison {
            case .less: lhs < rhs
            case .lessOrEqual: lhs <= rhs
            case .greater: lhs > rhs
            case .greaterOrEqual: lhs >= rhs
            }
        }

        func collectHighlights(into terms: inout [String], negated: Bool) {
            switch self {
            case let .and(nodes), let .or(nodes):
                nodes.forEach { $0.collectHighlights(into: &terms, negated: negated) }
            case let .not(node):
                node.collectHighlights(into: &terms, negated: !negated)
            case let .freeText(.text(text)) where !negated:
                terms.append(text)
            case let .field(name, .text(text)) where !negated && LogField.builtIn(named: name) == .message:
                terms.append(text)
            default:
                break
            }
        }
    }
}

// MARK: - Tokenizer

private enum Token: Equatable {
    case word(String)
    case quoted(String)
    case regex(String)
    case leftParen, rightParen, colon
    case comparison(LogQuery.Comparison)
    case and, or, not
}

private struct PositionedToken {
    let token: Token
    let offset: Int
}

private enum Tokenizer {
    static func tokenize(_ text: String) throws(LogQueryError) -> [PositionedToken] {
        let characters = Array(text)
        var tokens: [PositionedToken] = []
        var index = 0

        func atTokenStart() -> Bool {
            guard let last = tokens.last else { return true }
            switch last.token {
            case .leftParen, .and, .or, .not: return true
            default: return index > 0 && characters[index - 1].isWhitespace
            }
        }

        while index < characters.count {
            let character = characters[index]
            let start = index
            switch character {
            case _ where character.isWhitespace:
                index += 1
            case "(":
                tokens.append(.init(token: .leftParen, offset: start)); index += 1
            case ")":
                tokens.append(.init(token: .rightParen, offset: start)); index += 1
            case ":":
                tokens.append(.init(token: .colon, offset: start)); index += 1
            case "<", ">":
                index += 1
                let orEqual = index < characters.count && characters[index] == "="
                if orEqual { index += 1 }
                let comparison: LogQuery.Comparison = character == "<"
                    ? (orEqual ? .lessOrEqual : .less)
                    : (orEqual ? .greaterOrEqual : .greater)
                tokens.append(.init(token: .comparison(comparison), offset: start))
            case "\"":
                index += 1
                var value = ""
                var closed = false
                while index < characters.count {
                    let next = characters[index]
                    if next == "\\", index + 1 < characters.count {
                        value.append(characters[index + 1]); index += 2
                    } else if next == "\"" {
                        closed = true; index += 1; break
                    } else {
                        value.append(next); index += 1
                    }
                }
                guard closed else { throw LogQueryError(message: "Unterminated quote", offset: start) }
                tokens.append(.init(token: .quoted(value), offset: start))
            case "/" where atTokenStart():
                // A regular expression only when the closing slash ends the token, so
                // paths such as /api/users stay plain words.
                if let (pattern, end) = regexLiteral(characters, from: index) {
                    tokens.append(.init(token: .regex(pattern), offset: start))
                    index = end
                } else {
                    tokens.append(.init(token: word(characters, &index), offset: start))
                }
            case "-" where atTokenStart() && index + 1 < characters.count && !characters[index + 1].isWhitespace:
                tokens.append(.init(token: .not, offset: start)); index += 1
            default:
                tokens.append(.init(token: word(characters, &index), offset: start))
            }
        }
        return tokens
    }

    /// A bare word, or one of the keywords. Backslash escapes the next character.
    private static func word(_ characters: [Character], _ index: inout Int) -> Token {
        var word = ""
        while index < characters.count {
            let next = characters[index]
            if next.isWhitespace || "():\"<>".contains(next) { break }
            if next == "\\", index + 1 < characters.count {
                word.append(characters[index + 1]); index += 2
                continue
            }
            word.append(next); index += 1
        }
        return switch word {
        case "AND", "&&": .and
        case "OR", "||": .or
        case "NOT": .not
        default: .word(word)
        }
    }

    /// `/pattern/` starting at `start`, when the closing slash is followed by the end of the
    /// token. Returns the pattern and the index after the closing slash.
    private static func regexLiteral(_ characters: [Character], from start: Int) -> (String, Int)? {
        var index = start + 1
        var pattern = ""
        while index < characters.count {
            let next = characters[index]
            if next == "\\", index + 1 < characters.count, characters[index + 1] == "/" {
                pattern.append("/"); index += 2
            } else if next == "/" {
                index += 1
                let ends = index == characters.count || characters[index].isWhitespace || characters[index] == ")"
                return ends && !pattern.isEmpty ? (pattern, index) : nil
            } else {
                pattern.append(next); index += 1
            }
        }
        return nil
    }
}

// MARK: - Parser

/// query := or ; or := and (OR and)* ; and := unary ([AND] unary)* ;
/// unary := NOT unary | primary ; primary := ( or ) | term
private struct Parser {
    let tokens: [PositionedToken]
    var position = 0

    init(tokens: [PositionedToken]) {
        self.tokens = tokens
    }

    private var current: Token? { position < tokens.count ? tokens[position].token : nil }
    private var currentOffset: Int { position < tokens.count ? tokens[position].offset : (tokens.last.map { $0.offset + 1 } ?? 0) }

    private func peek(_ distance: Int = 1) -> Token? {
        position + distance < tokens.count ? tokens[position + distance].token : nil
    }

    mutating func parseQuery() throws(LogQueryError) -> LogQuery.Node {
        let node = try parseOr()
        if current != nil {
            throw LogQueryError(message: current == .rightParen ? "Unbalanced )" : "Unexpected input", offset: currentOffset)
        }
        return node
    }

    private mutating func parseOr() throws(LogQueryError) -> LogQuery.Node {
        var nodes = [try parseAnd()]
        while current == .or {
            position += 1
            nodes.append(try parseAnd())
        }
        return nodes.count == 1 ? nodes[0] : .or(nodes)
    }

    private mutating func parseAnd() throws(LogQueryError) -> LogQuery.Node {
        var nodes = [try parseUnary()]
        while let token = current, token != .or, token != .rightParen {
            if token == .and { position += 1 }
            nodes.append(try parseUnary())
        }
        return nodes.count == 1 ? nodes[0] : .and(nodes)
    }

    private mutating func parseUnary() throws(LogQueryError) -> LogQuery.Node {
        if current == .not {
            position += 1
            return .not(try parseUnary())
        }
        return try parsePrimary()
    }

    private mutating func parsePrimary() throws(LogQueryError) -> LogQuery.Node {
        let offset = currentOffset
        switch current {
        case .leftParen:
            position += 1
            let node = try parseOr()
            guard current == .rightParen else { throw LogQueryError(message: "Missing )", offset: currentOffset) }
            position += 1
            return node

        case let .word(name) where peek() == .colon:
            position += 2
            return try parseFieldValue(field: name)

        case let .word(name):
            if case let .comparison(comparison)? = peek() {
                position += 2
                guard let bound = try scalarValue() else {
                    throw LogQueryError(message: "Expected a value after \(comparison.rawValue)", offset: currentOffset)
                }
                return .compare(name, comparison, bound)
            }
            position += 1
            return .freeText(try Self.value(word: name, offset: offset))

        case let .quoted(text):
            position += 1
            return .freeText(.text(text))

        case let .regex(pattern):
            position += 1
            return .freeText(.regex(try Self.regex(pattern, offset: offset)))

        case nil:
            throw LogQueryError(message: "Expected a search term", offset: offset)
        case .rightParen:
            throw LogQueryError(message: "Unbalanced )", offset: offset)
        default:
            throw LogQueryError(message: "Expected a search term", offset: offset)
        }
    }

    /// After `field:`: a value, `*`, or a parenthesized list of values joined by AND/OR.
    private mutating func parseFieldValue(field: String) throws(LogQueryError) -> LogQuery.Node {
        let offset = currentOffset
        switch current {
        case .word("*"):
            position += 1
            return .exists(field)
        case let .word(word):
            position += 1
            return .field(field, try Self.value(word: word, offset: offset))
        case let .quoted(text):
            position += 1
            return .field(field, .text(text))
        case let .regex(pattern):
            position += 1
            return .field(field, .regex(try Self.regex(pattern, offset: offset)))
        case .leftParen:
            position += 1
            let node = try parseValueList(field: field)
            guard current == .rightParen else { throw LogQueryError(message: "Missing )", offset: currentOffset) }
            position += 1
            return node
        default:
            throw LogQueryError(message: "Expected a value for \(field)", offset: offset)
        }
    }

    private mutating func parseValueList(field: String) throws(LogQueryError) -> LogQuery.Node {
        var alternatives: [LogQuery.Node] = []
        var conjunction: [LogQuery.Node] = []
        while let token = current, token != .rightParen {
            switch token {
            case .or:
                position += 1
                alternatives.append(Self.combine(conjunction))
                conjunction = []
            case .and:
                position += 1
            case .not:
                position += 1
                conjunction.append(.not(try parseFieldValue(field: field)))
            default:
                conjunction.append(try parseFieldValue(field: field))
            }
        }
        guard !conjunction.isEmpty else { throw LogQueryError(message: "Expected a value for \(field)", offset: currentOffset) }
        alternatives.append(Self.combine(conjunction))
        return alternatives.count == 1 ? alternatives[0] : .or(alternatives)
    }

    private static func combine(_ nodes: [LogQuery.Node]) -> LogQuery.Node {
        nodes.count == 1 ? nodes[0] : .and(nodes)
    }

    private mutating func scalarValue() throws(LogQueryError) -> String? {
        switch current {
        case let .word(word), let .quoted(word):
            position += 1
            return word
        default:
            return nil
        }
    }

    private static func value(word: String, offset: Int) throws(LogQueryError) -> LogQuery.Value {
        guard word.contains("*") else { return .text(word) }
        let body = word.split(separator: "*", omittingEmptySubsequences: false)
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: ".*")
        return .wildcard(
            contained: try regex(body, offset: offset),
            whole: try regex("^" + body + "$", offset: offset)
        )
    }

    private static func regex(_ pattern: String, offset: Int) throws(LogQueryError) -> LogQuery.Pattern {
        do {
            return LogQuery.Pattern(expression: try NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]))
        } catch {
            throw LogQueryError(message: "Invalid regular expression", offset: offset)
        }
    }
}
