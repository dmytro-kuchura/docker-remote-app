import Foundation

/// A pinned `field: value` condition, like a Kibana filter pill.
public struct LogFilter: Sendable, Hashable, Identifiable, Codable {
    public var id: String { "\(negated ? "-" : "")\(field):\(value)" }
    public var field: String
    public var value: String
    /// Excludes matching records instead of keeping them.
    public var negated: Bool
    /// Disabled filters stay listed but do not apply.
    public var isEnabled: Bool

    public init(field: String, value: String, negated: Bool = false, isEnabled: Bool = true) {
        self.field = field
        self.value = value
        self.negated = negated
        self.isEnabled = isEnabled
    }

    public func matches(_ record: LogRecord) -> Bool {
        guard isEnabled else { return true }
        let equal = record.value(for: field).map {
            $0.compare(value, options: [.caseInsensitive]) == .orderedSame
        } ?? false
        return equal != negated
    }
}

/// Log records kept sorted by time (then arrival), dropping the oldest beyond a capacity.
public struct LogRecordBuffer: Sendable {
    public enum Change: Sendable, Equatable {
        /// New records went after every existing one.
        case appended(count: Int)
        /// New records were merged in among existing ones.
        case merged
    }

    public private(set) var records: [LogRecord] = []
    public let capacity: Int
    /// Records dropped from the front to stay within ``capacity``.
    public private(set) var droppedCount = 0

    public init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    /// Inserts records in time order.
    ///
    /// - Returns: how the order changed and how many old records were dropped.
    @discardableResult
    public mutating func insert(_ new: [LogRecord]) -> (change: Change, dropped: Int) {
        guard !new.isEmpty else { return (.appended(count: 0), 0) }
        let sorted = new.sorted(by: Self.precedes)
        let change: Change
        if let last = records.last, Self.precedes(sorted[0], last) {
            records = Self.merge(records, sorted)
            change = .merged
        } else {
            records.append(contentsOf: sorted)
            change = .appended(count: sorted.count)
        }
        let overflow = records.count - capacity
        if overflow > 0 {
            records.removeFirst(overflow)
            droppedCount += overflow
        }
        return (change, max(0, overflow))
    }

    public mutating func removeAll() {
        records.removeAll()
        droppedCount = 0
    }

    /// The buffer's order: by timestamp, then by ID.
    public static func precedes(_ lhs: LogRecord, _ rhs: LogRecord) -> Bool {
        (lhs.timestamp, lhs.id) < (rhs.timestamp, rhs.id)
    }

    private static func merge(_ lhs: [LogRecord], _ rhs: [LogRecord]) -> [LogRecord] {
        var result: [LogRecord] = []
        result.reserveCapacity(lhs.count + rhs.count)
        var left = 0
        var right = 0
        while left < lhs.count, right < rhs.count {
            if precedes(rhs[right], lhs[left]) {
                result.append(rhs[right]); right += 1
            } else {
                result.append(lhs[left]); left += 1
            }
        }
        result.append(contentsOf: lhs[left...])
        result.append(contentsOf: rhs[right...])
        return result
    }
}

/// Record counts over time, split by level: the bar chart above the documents.
public struct LogHistogram: Sendable, Equatable {
    public struct Bucket: Sendable, Equatable, Identifiable {
        public let start: Date
        public let end: Date
        /// Counts indexed by ``LogLevel/rawValue``.
        public var counts: [Int]

        public var id: Date { start }
        public var total: Int { counts.reduce(0, +) }

        public func count(_ level: LogLevel) -> Int { counts[level.rawValue] }
    }

    public let interval: TimeInterval
    public let buckets: [Bucket]

    public var maximumTotal: Int { buckets.map(\.total).max() ?? 0 }

    /// Buckets `records` across `domain`; records outside it are left out.
    ///
    /// - Parameter targetBucketCount: about how many bars to draw; the interval is rounded to a
    ///   readable step (1 s, 5 s, 1 min, 1 h…) and buckets are aligned to it.
    public static func make(records: some Sequence<LogRecord>, domain: ClosedRange<Date>, targetBucketCount: Int = 60) -> LogHistogram {
        let span = max(domain.upperBound.timeIntervalSince(domain.lowerBound), 1)
        let interval = niceInterval(for: span, targetBucketCount: targetBucketCount)
        let origin = (domain.lowerBound.timeIntervalSinceReferenceDate / interval).rounded(.down) * interval
        let bucketCount = Int(((domain.upperBound.timeIntervalSinceReferenceDate - origin) / interval).rounded(.down)) + 1
        let levels = LogLevel.allCases.count
        var counts = Array(repeating: Array(repeating: 0, count: levels), count: bucketCount)
        for record in records where domain.contains(record.timestamp) {
            let index = Int((record.timestamp.timeIntervalSinceReferenceDate - origin) / interval)
            guard counts.indices.contains(index) else { continue }
            counts[index][record.level.rawValue] += 1
        }
        let buckets = counts.enumerated().map { index, counts in
            let start = Date(timeIntervalSinceReferenceDate: origin + Double(index) * interval)
            return Bucket(start: start, end: start.addingTimeInterval(interval), counts: counts)
        }
        return LogHistogram(interval: interval, buckets: buckets)
    }

    static let steps: [TimeInterval] = [
        0.1, 0.25, 0.5, 1, 2, 5, 10, 15, 30,
        60, 120, 300, 600, 900, 1_800,
        3_600, 7_200, 10_800, 21_600, 43_200,
        86_400, 172_800, 604_800,
    ]

    /// The smallest readable step that keeps the bucket count at or below the target.
    public static func niceInterval(for span: TimeInterval, targetBucketCount: Int) -> TimeInterval {
        let raw = span / Double(max(1, targetBucketCount))
        return steps.first { $0 >= raw } ?? (raw / 86_400).rounded(.up) * 86_400
    }
}

/// Field names and their most common values in a sample of records: Kibana's field list.
public enum LogFieldStatistics {
    public struct ValueCount: Sendable, Hashable, Identifiable {
        public let value: String
        public let count: Int
        public var id: String { value }
    }

    public struct FieldSummary: Sendable, Hashable, Identifiable {
        public let name: String
        public let isBuiltIn: Bool
        /// Records in the sample that have the field.
        public let presentCount: Int
        public let sampleSize: Int
        public let topValues: [ValueCount]
        /// Distinct values seen in the sample.
        public let distinctCount: Int
        public var id: String { name }
    }

    /// The built-in fields that make sense to summarize (the message is free text).
    public static let builtInFields: [LogField] = [.container, .level, .stream, .project, .service, .image]

    public static func summarize(_ sample: some Collection<LogRecord>, topCount: Int = 5) -> [FieldSummary] {
        var counts: [String: [String: Int]] = [:]
        for record in sample {
            for field in builtInFields {
                if let value = record.value(for: field.rawValue) {
                    counts[field.rawValue, default: [:]][value, default: 0] += 1
                }
            }
            for (key, value) in record.fields {
                counts[LogField.queryName(forParsed: key), default: [:]][String(value.prefix(200)), default: 0] += 1
            }
        }
        let builtInNames = Set(builtInFields.map(\.rawValue))
        let summaries = counts.map { name, values in
            let top = values
                .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                .prefix(topCount)
                .map { ValueCount(value: $0.key, count: $0.value) }
            return FieldSummary(
                name: name,
                isBuiltIn: builtInNames.contains(name),
                presentCount: values.values.reduce(0, +),
                sampleSize: sample.count,
                topValues: Array(top),
                distinctCount: values.count
            )
        }
        let order = Dictionary(uniqueKeysWithValues: builtInFields.enumerated().map { ($1.rawValue, $0) })
        return summaries.sorted { lhs, rhs in
            switch (order[lhs.name], order[rhs.name]) {
            case let (left?, right?): left < right
            case (.some, nil): true
            case (nil, .some): false
            case (nil, nil): lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        }
    }
}
