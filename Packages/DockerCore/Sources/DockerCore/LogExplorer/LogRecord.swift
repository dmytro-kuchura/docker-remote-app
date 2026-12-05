import Foundation

/// Severity of a log line, detected from structured fields or level words in the text.
///
/// Ordered by severity, so queries such as `level >= warn` compare with `<` and `>`.
/// ``unknown`` sorts lowest and never satisfies a lower bound.
public enum LogLevel: Int, Sendable, Hashable, CaseIterable, Comparable, Codable {
    case unknown = 0
    case trace
    case debug
    case info
    case warning
    case error
    case fatal

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    /// The name used in queries and shown in the UI.
    public var name: String {
        switch self {
        case .unknown: "unknown"
        case .trace: "trace"
        case .debug: "debug"
        case .info: "info"
        case .warning: "warn"
        case .error: "error"
        case .fatal: "fatal"
        }
    }

    /// Parses level names used by common loggers (`WARNING`, `err`, `crit`, `I`…) and the
    /// numeric levels of pino and bunyan (10 trace … 60 fatal).
    public init?(name: String) {
        let lowered = name.trimmingCharacters(in: .whitespaces).lowercased()
        if let numeric = Int(lowered) {
            switch numeric {
            case 10: self = .trace
            case 20: self = .debug
            case 30: self = .info
            case 40: self = .warning
            case 50: self = .error
            case 60: self = .fatal
            default: return nil
            }
            return
        }
        switch lowered {
        case "trace", "trc", "verbose", "finest", "finer": self = .trace
        case "debug", "dbg", "d", "fine": self = .debug
        case "info", "inf", "i", "information", "informational", "notice", "config": self = .info
        case "warn", "warning", "wrn", "w": self = .warning
        case "error", "err", "e", "eror", "severe": self = .error
        case "fatal", "crit", "critical", "panic", "emerg", "emergency", "alert", "f", "dpanic": self = .fatal
        case "unknown": self = .unknown
        default: return nil
        }
    }
}

/// The container a log line came from.
public struct LogSource: Sendable, Hashable {
    public let containerID: String
    public let containerName: String
    public let image: String
    public let composeProject: String?
    public let composeService: String?

    public init(containerID: String, containerName: String, image: String = "", composeProject: String? = nil, composeService: String? = nil) {
        self.containerID = containerID
        self.containerName = containerName
        self.image = image
        self.composeProject = composeProject
        self.composeService = composeService
    }

    public init(container: ContainerSummary) {
        self.init(
            containerID: container.id,
            containerName: container.name,
            image: container.image,
            composeProject: container.composeProject,
            composeService: container.composeService
        )
    }
}

/// One searchable log entry: a line of container output with its source, level and parsed fields.
public struct LogRecord: Sendable, Hashable, Identifiable {
    /// Increases in arrival order; breaks timestamp ties.
    public let id: Int
    public let timestamp: Date
    public let source: LogSource
    public let stream: LogStreamKind
    public let level: LogLevel
    /// The line without terminal escape sequences.
    public let message: String
    /// The original line, kept only when it contained escape sequences.
    public let ansiText: String?
    /// Fields parsed from a JSON object or `key=value` pairs in the line.
    public let fields: [String: String]

    public init(
        id: Int,
        timestamp: Date,
        source: LogSource,
        stream: LogStreamKind,
        level: LogLevel,
        message: String,
        ansiText: String? = nil,
        fields: [String: String] = [:]
    ) {
        self.id = id
        self.timestamp = timestamp
        self.source = source
        self.stream = stream
        self.level = level
        self.message = message
        self.ansiText = ansiText
        self.fields = fields
    }

    /// Builds a record from a decoded line: strips escape codes, parses fields and detects the level.
    ///
    /// - Parameter receivedAt: used when the Engine sent no timestamp.
    public init(id: Int, line: DockerLogLine, source: LogSource, receivedAt: Date = Date()) {
        let hasEscapes = line.text.contains("\u{1B}")
        let message = hasEscapes ? ANSIParser.strip(line.text) : line.text
        let fields = LogFieldExtractor.fields(in: message)
        self.init(
            id: id,
            timestamp: line.timestamp ?? receivedAt,
            source: source,
            stream: line.stream,
            level: LogLevelDetector.detect(message: message, fields: fields),
            message: message,
            ansiText: hasEscapes ? line.text : nil,
            fields: fields
        )
    }

    /// The text to render: the original line with its colors when it had any.
    public var displayText: String { ansiText ?? message }

    /// The value of a built-in field (see ``LogField``) or of a parsed field; `fields.<key>`
    /// reaches a parsed field that a built-in one shadows.
    public func value(for field: String) -> String? {
        switch LogField.builtIn(named: field) {
        case .container: source.containerName
        case .containerID: source.containerID
        case .image: source.image.isEmpty ? nil : source.image
        case .project: source.composeProject
        case .service: source.composeService
        case .stream: stream.name
        case .level: level.name
        case .message: message
        case nil:
            if let value = fields[field] { value }
            else if field.hasPrefix(LogField.parsedPrefix) { fields[String(field.dropFirst(LogField.parsedPrefix.count))] }
            else { nil }
        }
    }
}

/// Fields every record has, whatever its text.
public enum LogField: String, Sendable, CaseIterable {
    case container
    case containerID = "container_id"
    case image
    case project
    case service
    case stream
    case level
    case message

    /// Prefix that reaches a parsed field whose name a built-in field takes, such as a JSON `level`.
    public static let parsedPrefix = "fields."

    /// The name under which a parsed field is queried: its own, unless a built-in field shadows it.
    public static func queryName(forParsed key: String) -> String {
        builtIn(named: key) == nil ? key : parsedPrefix + key
    }

    /// Resolves a built-in field name or one of its aliases (`stack`, `container.name`…).
    public static func builtIn(named name: String) -> LogField? {
        switch name.lowercased() {
        case "container", "container.name": .container
        case "container_id", "container.id": .containerID
        case "image", "container.image": .image
        case "project", "stack", "compose.project": .project
        case "service", "compose.service": .service
        case "stream": .stream
        case "level": .level
        case "message": .message
        default: nil
        }
    }
}

extension LogStreamKind {
    public var name: String {
        switch self {
        case .stdin: "stdin"
        case .stdout: "stdout"
        case .stderr: "stderr"
        }
    }
}
