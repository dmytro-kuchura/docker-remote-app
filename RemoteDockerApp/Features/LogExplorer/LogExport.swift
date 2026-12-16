import DockerCore
import Foundation
import Observation

/// How exported lines are written.
nonisolated struct LogExportFormat: Sendable, Hashable {
    /// Prefix each line with its ISO 8601 timestamp (local time zone, milliseconds).
    var includesTimestamps = true
    /// Prefix each line with `[container]`.
    var includesContainerNames = true
    /// Mark stderr lines with `[stderr]`.
    var marksStderr = true
    /// Keep terminal escape sequences (colors) instead of stripping them.
    var keepsANSI = false

    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true, timeZone: .current)

    func format(text: String, timestamp: Date, stream: LogStreamKind, source: LogSource) -> String {
        var line = ""
        if includesTimestamps {
            line += timestamp.formatted(Self.timestampStyle)
            line += " "
        }
        if includesContainerNames {
            line += "[\(source.containerName)] "
        }
        if marksStderr, stream == .stderr {
            line += "[stderr] "
        }
        line += keepsANSI ? text : ANSIParser.strip(text)
        return line
    }
}

/// What to export: a time window of some containers' logs, optionally narrowed by a query.
nonisolated struct LogExportRequest: Sendable {
    var start: Date
    var end: Date
    var format = LogExportFormat()
    /// Only lines matching the query and every filter are written, when set.
    var query: LogQuery?
    var filters: [LogFilter] = []

    /// The Engine options for one container: the whole window, no tail limit, no follow.
    var logOptions: LogOptions {
        LogOptions(follow: false, tail: nil, timestamps: true, since: start, until: end)
    }
}

/// Writes container logs to a file, merged across containers in time order.
///
/// Each container's stream is already in time order, so the streams are merged line by line
/// rather than collected first: memory stays small however long the window is. The Engine works
/// in whole seconds, so lines outside the exact window are dropped here.
nonisolated enum LogExporter {
    struct Input {
        let source: LogSource
        let lines: AsyncThrowingStream<[DockerLogLine], any Error>
    }

    /// Merges `inputs` into `url` and returns how many lines were written.
    ///
    /// The file is written to a temporary location and moved into place only on success, so a
    /// cancelled or failed export never leaves a partial file behind.
    @concurrent
    static func export(
        _ inputs: [Input],
        request: LogExportRequest,
        to url: URL,
        progress: @Sendable (Int) async -> Void = { _ in }
    ) async throws -> Int {
        let fileManager = FileManager.default
        let directory = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? fileManager.removeItem(at: directory) }
        let temporary = directory.appendingPathComponent(url.lastPathComponent)
        guard fileManager.createFile(atPath: temporary.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
        }
        let handle = try FileHandle(forWritingTo: temporary)
        var written = 0
        do {
            var output = Data()
            output.reserveCapacity(Self.flushThreshold + 4_096)
            written = try await merge(inputs, request: request) { line in
                output.append(contentsOf: line.utf8)
                output.append(UInt8(ascii: "\n"))
                if output.count >= Self.flushThreshold {
                    try handle.write(contentsOf: output)
                    output.removeAll(keepingCapacity: true)
                }
            } progress: { count in
                await progress(count)
            }
            try handle.write(contentsOf: output)
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: temporary)
        } else {
            try fileManager.moveItem(at: temporary, to: url)
        }
        return written
    }

    /// Merges the inputs in time order and hands each formatted line to `write`.
    ///
    /// Ties keep the order of `inputs`. A line without a timestamp takes the previous one of its
    /// container. Returns how many lines were written.
    @concurrent
    static func merge(
        _ inputs: [Input],
        request: LogExportRequest,
        write: (String) throws -> Void,
        progress: (Int) async -> Void = { _ in }
    ) async throws -> Int {
        let cursors = inputs.map { Cursor(source: $0.source, lines: $0.lines) }
        let filters = request.filters.filter(\.isEnabled)
        let needsRecord = request.query != nil || !filters.isEmpty
        var written = 0
        var nextID = 0

        while true {
            try Task.checkCancellation()
            var best: Cursor?
            var bestTimestamp = Date.distantFuture
            for cursor in cursors {
                guard let head = try await cursor.head() else { continue }
                if best == nil || head.timestamp < bestTimestamp {
                    best = cursor
                    bestTimestamp = head.timestamp
                }
            }
            guard let best, let head = best.take() else { break }
            guard head.timestamp >= request.start, head.timestamp <= request.end else { continue }

            if needsRecord {
                let record = LogRecord(id: nextID, line: head.line, source: best.source, receivedAt: head.timestamp)
                nextID += 1
                guard filters.allSatisfy({ $0.matches(record) }), request.query?.matches(record) ?? true else { continue }
            }
            try write(request.format.format(text: head.line.text, timestamp: head.timestamp, stream: head.line.stream, source: best.source))
            written += 1
            if written.isMultiple(of: Self.progressInterval) {
                await progress(written)
            }
        }
        // A cancelled stream just ends, which must not pass for a complete export.
        try Task.checkCancellation()
        await progress(written)
        return written
    }

    private static let flushThreshold = 256 * 1_024
    private static let progressInterval = 2_000

    /// One container's stream, read a batch at a time.
    private final class Cursor {
        struct Head {
            let line: DockerLogLine
            let timestamp: Date
        }

        let source: LogSource
        private var iterator: AsyncThrowingStream<[DockerLogLine], any Error>.AsyncIterator
        private var batch: [DockerLogLine] = []
        private var index = 0
        private var lastTimestamp = Date.distantPast
        private var isFinished = false

        init(source: LogSource, lines: AsyncThrowingStream<[DockerLogLine], any Error>) {
            self.source = source
            self.iterator = lines.makeAsyncIterator()
        }

        /// The next line, without consuming it; nil once the stream has ended.
        @concurrent
        func head() async throws -> Head? {
            while index >= batch.count {
                guard !isFinished else { return nil }
                if let next = try await iterator.next() {
                    batch = next
                    index = 0
                } else {
                    isFinished = true
                    batch = []
                    index = 0
                    return nil
                }
            }
            let line = batch[index]
            return Head(line: line, timestamp: line.timestamp ?? lastTimestamp)
        }

        /// Consumes the line ``head()`` returned.
        func take() -> Head? {
            guard index < batch.count else { return nil }
            let line = batch[index]
            index += 1
            let timestamp = line.timestamp ?? lastTimestamp
            lastTimestamp = timestamp
            return Head(line: line, timestamp: timestamp)
        }
    }
}

/// The state of the "Download Logs" sheet: the window, containers and format, and the export.
@Observable
final class LogExportModel {
    enum Phase: Equatable {
        case editing
        case exporting(lines: Int)
        case finished(url: URL, lines: Int)
        case failed(String)
    }

    var start: Date
    var end: Date
    var containerIDs: Set<String>
    var format = LogExportFormat()
    /// Write only lines matching the explorer's query and filters.
    var appliesSearch = false
    private(set) var phase = Phase.editing

    private var task: Task<Void, Never>?

    init(start: Date, end: Date, containerIDs: Set<String>) {
        self.start = start
        self.end = end
        self.containerIDs = containerIDs
    }

    static let presets: [(title: String, seconds: TimeInterval)] = [
        ("15 min", 15 * 60),
        ("1 hour", 3_600),
        ("6 hours", 6 * 3_600),
        ("24 hours", 86_400),
        ("7 days", 7 * 86_400),
    ]

    /// Sets the window to the last `seconds` up to now.
    func selectLast(_ seconds: TimeInterval, now: Date = Date()) {
        end = now
        start = now.addingTimeInterval(-seconds)
    }

    var isExporting: Bool {
        if case .exporting = phase { return true }
        return false
    }

    /// Why the export cannot start yet, if it cannot.
    var validationMessage: String? {
        if containerIDs.isEmpty { return "Pick at least one container." }
        if start >= end { return "The start must be before the end." }
        return nil
    }

    /// A file name such as `web-logs-20261214-0930-1030.log` (or the host name for several containers).
    func suggestedFileName(hostName: String, containerNames: [String]) -> String {
        let base = containerNames.count == 1 ? containerNames[0] : hostName
        let day = Date.VerbatimFormatStyle(format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)", timeZone: .current, calendar: .current)
        let time = Date.VerbatimFormatStyle(format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)", timeZone: .current, calendar: .current)
        let sameDay = Calendar.current.isDate(start, inSameDayAs: end)
        let window = sameDay
            ? "\(start.formatted(day))-\(start.formatted(time))-\(end.formatted(time))"
            : "\(start.formatted(day))-\(start.formatted(time))-\(end.formatted(day))-\(end.formatted(time))"
        let safe = base.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." ? $0 : "-" }
        return "\(String(safe))-logs-\(window).log"
    }

    /// Streams the window of every chosen container into `url`.
    func run(session: HostSession, query: LogQuery?, filters: [LogFilter], to url: URL) {
        guard validationMessage == nil, !isExporting else { return }
        guard let api = session.api else {
            phase = .failed("Not connected to the Docker engine.")
            return
        }
        var request = LogExportRequest(start: start, end: end, format: format)
        if appliesSearch {
            request.query = query
            request.filters = filters
        }
        // Sorted by name, so lines with the same timestamp always come out in the same order.
        let containers = session.containers
            .filter { containerIDs.contains($0.id) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let inputs = containers.map { container in
            LogExporter.Input(
                source: LogSource(container: container),
                lines: api.containerLogs(id: container.id, options: request.logOptions, tty: session.details[container.id]?.config.tty ?? false)
            )
        }
        phase = .exporting(lines: 0)
        let report: @Sendable (Int) async -> Void = { [weak self] count in
            await self?.reportProgress(count)
        }
        task = Task { [weak self] in
            do {
                let lines = try await LogExporter.export(inputs, request: request, to: url, progress: report)
                self?.phase = .finished(url: url, lines: lines)
            } catch is CancellationError {
                self?.phase = .editing
            } catch {
                self?.phase = Task.isCancelled ? .editing : .failed(HostSession.describe(error))
            }
            self?.task = nil
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        if isExporting { phase = .editing }
    }

    /// Back to editing after a finished or failed export.
    func reset() {
        phase = .editing
    }

    private func reportProgress(_ count: Int) {
        if isExporting { phase = .exporting(lines: count) }
    }
}

extension LogExplorerModel {
    /// The window the explorer shows, as fixed dates: the starting point of an export.
    func exportWindow(now: Date = Date()) -> (start: Date, end: Date) {
        switch timeRange {
        case let .last(seconds):
            return (now.addingTimeInterval(-seconds), now)
        case let .between(start, end):
            return (start, end)
        case .tail:
            let oldest = buffer.records.first?.timestamp ?? now.addingTimeInterval(-3_600)
            return (min(oldest, now.addingTimeInterval(-60)), now)
        }
    }
}
