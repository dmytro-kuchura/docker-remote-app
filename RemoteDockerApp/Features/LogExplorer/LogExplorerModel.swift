import DockerCore
import Foundation
import Observation

/// The time window of the log explorer.
nonisolated enum LogTimeRange: Hashable, Sendable {
    /// The last `seconds` before loading (and, when live, everything after).
    case last(TimeInterval)
    /// A fixed window, such as one selected on the histogram.
    case between(Date, Date)
    /// The newest lines of each container, whenever they were written.
    case tail

    static let presets: [(title: String, range: LogTimeRange)] = [
        ("Last 5 minutes", .last(5 * 60)),
        ("Last 15 minutes", .last(15 * 60)),
        ("Last hour", .last(3_600)),
        ("Last 6 hours", .last(6 * 3_600)),
        ("Last 24 hours", .last(86_400)),
        ("Last 7 days", .last(7 * 86_400)),
        ("Latest lines", .tail),
    ]

    var isFixed: Bool {
        if case .between = self { return true }
        return false
    }

    var title: String {
        switch self {
        case let .between(start, end):
            let format = Date.FormatStyle(date: .abbreviated, time: .standard)
            return "\(start.formatted(format)) → \(end.formatted(format))"
        default:
            return Self.presets.first { $0.range == self }?.title ?? "Custom"
        }
    }
}

/// A Kibana Discover–style view over the logs of several containers of one host.
///
/// Streams each selected container's logs into one time-ordered buffer, then filters it with a
/// KQL-like query and pinned filters. The histogram and the field list describe the matching
/// records. Lines are parsed off the main actor and delivered in batches every 250 ms.
@Observable
final class LogExplorerModel {
    enum StreamStatus: Equatable {
        case loading
        case live
        case done
        case failed(String)
    }

    // MARK: Inputs

    var selectedContainerIDs: Set<String> = []
    /// False until the user picks containers; until then the running ones are shown.
    private(set) var hasChosenContainers = false
    var timeRange: LogTimeRange = .last(15 * 60)
    /// Follow new output (not possible for a fixed window).
    var isLive = true
    var linesPerContainer = 2_000
    var queryText = ""
    var filters: [LogFilter] = [] {
        didSet { recomputeVisible() }
    }
    var sortNewestFirst = true
    var expandedRecordIDs: Set<Int> = []
    /// Bumped to reload with unchanged settings.
    var reloadToken = 0
    /// The window to return to after zooming into the histogram.
    private(set) var rangeBeforeZoom: LogTimeRange?
    /// How many matching records the document list renders.
    var displayLimit = LogExplorerModel.pageSize

    static let pageSize = 500
    static let capacity = 50_000
    static let linesPerContainerChoices = [500, 2_000, 10_000, 50_000]

    // MARK: Results

    private(set) var query = LogQuery.all
    private(set) var queryError: LogQueryError?
    private(set) var buffer = LogRecordBuffer(capacity: LogExplorerModel.capacity)
    /// Matching records, oldest first.
    private(set) var visible: [LogRecord] = []
    private(set) var histogram: LogHistogram?
    private(set) var fieldSummaries: [LogFieldStatistics.FieldSummary] = []
    private(set) var statuses: [String: StreamStatus] = [:]
    private(set) var loadedAt: Date?
    /// Containers whose logs are in the buffer, by ID.
    private(set) var sources: [String: LogSource] = [:]

    private var tasks: [Task<Void, Never>] = []
    private var pending: [LogRecord] = []
    private var flushTask: Task<Void, Never>?
    private var generation = 0

    /// Records summarized in the field list, newest first (Kibana samples 500 too).
    static let fieldSampleSize = 500

    var isStreaming: Bool { statuses.values.contains(.live) }
    var isLoading: Bool { statuses.values.contains(.loading) }

    var failures: [(name: String, message: String)] {
        statuses.compactMap { id, status in
            guard case let .failed(message) = status else { return nil }
            return (sources[id]?.containerName ?? String(id.prefix(12)), message)
        }
        .sorted { $0.name < $1.name }
    }

    /// The records the document list shows, in display order.
    var displayedRecords: ArraySlice<LogRecord> {
        sortNewestFirst
            ? ArraySlice(visible.suffix(displayLimit).reversed())
            : visible.prefix(displayLimit)
    }

    // MARK: - Containers

    /// Picks the running containers until the user has chosen some.
    func applyDefaultSelection(from containers: [ContainerSummary]) {
        guard !hasChosenContainers else { return }
        let running = Set(containers.filter { $0.state.isActive }.map(\.id))
        if running != selectedContainerIDs {
            selectedContainerIDs = running
        }
    }

    func setSelection(_ ids: Set<String>) {
        hasChosenContainers = true
        selectedContainerIDs = ids
    }

    func toggle(containerID: String) {
        var ids = selectedContainerIDs
        if ids.contains(containerID) {
            ids.remove(containerID)
        } else {
            ids.insert(containerID)
        }
        setSelection(ids)
    }

    // MARK: - Query and filters

    /// Parses the query text; on a syntax error the previous query stays in effect.
    func applyQuery() {
        do {
            let parsed = try LogQuery.parse(queryText)
            queryError = nil
            guard parsed.text != query.text else { return }
            query = parsed
            recomputeVisible()
        } catch {
            queryError = error
        }
    }

    func addFilter(field: String, value: String, negated: Bool) {
        if let index = filters.firstIndex(where: { $0.field == field && $0.value == value }) {
            filters[index].negated = negated
            filters[index].isEnabled = true
        } else {
            filters.append(LogFilter(field: field, value: value, negated: negated))
        }
    }

    func removeFilter(_ filter: LogFilter) {
        filters.removeAll { $0.id == filter.id }
    }

    /// Narrows the window to a range picked on the histogram.
    func zoom(to start: Date, _ end: Date) {
        guard end.timeIntervalSince(start) >= 0.05 else { return }
        if !timeRange.isFixed {
            rangeBeforeZoom = timeRange
        }
        timeRange = .between(start, end)
    }

    func resetZoom() {
        timeRange = rangeBeforeZoom ?? .last(15 * 60)
        rangeBeforeZoom = nil
    }

    func selectPreset(_ range: LogTimeRange) {
        rangeBeforeZoom = nil
        timeRange = range
    }

    // MARK: - Loading

    /// Restarts every stream for the current containers, window and line limit.
    func load(session: HostSession) {
        stop()
        generation += 1
        let generation = self.generation
        buffer.removeAll()
        pending = []
        visible = []
        expandedRecordIDs = []
        displayLimit = Self.pageSize
        statuses = [:]
        let now = Date()
        loadedAt = now

        let containers = session.containers.filter { selectedContainerIDs.contains($0.id) }
        sources = Dictionary(uniqueKeysWithValues: containers.map { ($0.id, LogSource(container: $0)) })
        recomputeVisible()
        guard let api = session.api else { return }

        let follow = isLive && !timeRange.isFixed
        var options = LogOptions(follow: false, tail: linesPerContainer, timestamps: true)
        switch timeRange {
        case let .last(seconds):
            options.since = now.addingTimeInterval(-seconds)
            if !follow { options.until = now }
        case let .between(start, end):
            options.since = start
            options.until = end
        case .tail:
            break
        }

        for (index, container) in containers.enumerated() {
            let source = LogSource(container: container)
            var containerOptions = options
            // A stopped container's stream would end at once anyway.
            containerOptions.follow = follow && container.state.isActive
            let tty = session.details[container.id]?.config.tty ?? false
            statuses[container.id] = containerOptions.follow ? .live : .loading
            let containerID = container.id
            let deliver: @Sendable ([LogRecord]) async -> Void = { [weak self] records in
                await self?.enqueue(records, generation: generation)
            }
            // Detached, so parsing lines (JSON, logfmt, levels) stays off the main actor.
            let task = Task.detached { [weak self] in
                do {
                    try await Self.stream(api: api, source: source, index: index, options: containerOptions, tty: tty, deliver: deliver)
                    await self?.streamEnded(containerID, generation: generation, status: .done)
                } catch {
                    let status = StreamStatus.failed(HostSession.describe(error))
                    await self?.streamEnded(containerID, generation: generation, status: status)
                }
            }
            tasks.append(task)
        }
    }

    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        flushTask?.cancel()
        flushTask = nil
        flush()
        for (id, status) in statuses where status == .live || status == .loading {
            statuses[id] = .done
        }
    }

    /// Reads one container's logs and turns lines into records off the main actor.
    ///
    /// Record IDs combine the stream index with a per-stream counter, so they are unique within
    /// a load without coordinating between streams.
    nonisolated private static func stream(
        api: DockerEngineAPI,
        source: LogSource,
        index: Int,
        options: LogOptions,
        tty: Bool,
        deliver: @Sendable ([LogRecord]) async -> Void
    ) async throws {
        var sequence = 0
        for try await batch in api.containerLogs(id: source.containerID, options: options, tty: tty) {
            try Task.checkCancellation()
            let receivedAt = Date()
            let records = batch.map { line in
                defer { sequence += 1 }
                return LogRecord(id: index << 40 | sequence, line: line, source: source, receivedAt: receivedAt)
            }
            await deliver(records)
        }
    }

    private func enqueue(_ records: [LogRecord], generation: Int) {
        guard generation == self.generation, !records.isEmpty else { return }
        pending.append(contentsOf: records)
        guard flushTask == nil else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.flushTask = nil
            self?.flush()
        }
    }

    private func streamEnded(_ containerID: String, generation: Int, status: StreamStatus) {
        guard generation == self.generation else { return }
        statuses[containerID] = status
        flush()
    }

    /// Moves pending records into the buffer and updates the results.
    private func flush() {
        guard !pending.isEmpty else { return }
        let new = pending
        pending = []
        let (change, dropped) = buffer.insert(new)
        guard case let .appended(count) = change else {
            recomputeVisible()
            return
        }
        // The common live case: the new lines are the newest, so only they need filtering.
        if dropped > 0, let oldest = buffer.records.first {
            visible.removeAll { LogRecordBuffer.precedes($0, oldest) }
        }
        visible.append(contentsOf: buffer.records.suffix(count).filter(matches))
        refreshSummaries()
    }

    // MARK: - Results

    private func matches(_ record: LogRecord) -> Bool {
        if case let .between(start, end) = timeRange, !(start...end).contains(record.timestamp) {
            return false
        }
        return filters.allSatisfy { $0.matches(record) } && query.matches(record)
    }

    private func recomputeVisible() {
        visible = buffer.records.filter(matches)
        displayLimit = Self.pageSize
        refreshSummaries()
    }

    private func refreshSummaries() {
        histogram = LogHistogram.make(records: visible, domain: histogramDomain(), targetBucketCount: 70)
        fieldSummaries = LogFieldStatistics.summarize(visible.suffix(Self.fieldSampleSize))
    }

    /// The span the histogram covers: the requested window, stretched to the newest line.
    func histogramDomain() -> ClosedRange<Date> {
        let now = Date()
        let newest = buffer.records.last?.timestamp
        switch timeRange {
        case let .last(seconds):
            let start = (loadedAt ?? now).addingTimeInterval(-seconds)
            let end = max(isLive ? now : (loadedAt ?? now), newest ?? start)
            return start...max(end, start.addingTimeInterval(1))
        case let .between(start, end):
            return start...max(end, start.addingTimeInterval(0.1))
        case .tail:
            guard let oldest = buffer.records.first?.timestamp, let newest else {
                return now.addingTimeInterval(-60)...now
            }
            return oldest...max(newest, oldest.addingTimeInterval(1))
        }
    }
}
