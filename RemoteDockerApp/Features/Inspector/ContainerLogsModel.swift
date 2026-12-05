import DockerCore
import Foundation
import Observation

/// Streams a container's logs and keeps a bounded, searchable buffer of rendered lines.
@Observable
final class ContainerLogsModel {
    struct Line: Identifiable, Equatable {
        let id: Int
        let stream: LogStreamKind
        let timestamp: Date?
        let plainText: String
        let attributed: AttributedString
    }

    enum Status: Equatable {
        case idle
        case streaming
        case ended
        case failed(String)
    }

    private(set) var lines: [Line] = []
    private(set) var status: Status = .idle
    /// Lines dropped from the front of the buffer to stay within ``maximumLines``.
    private(set) var droppedLineCount = 0
    var query = ""
    var showsTimestamps = false
    var autoScroll = true

    let maximumLines: Int
    let tail: Int
    private var task: Task<Void, Never>?
    private var nextID = 0

    init(maximumLines: Int = 10_000, tail: Int = 200) {
        self.maximumLines = maximumLines
        self.tail = tail
    }

    var visibleLines: [Line] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return lines }
        return lines.filter { $0.plainText.localizedCaseInsensitiveContains(trimmed) }
    }

    /// Starts following the logs, replacing any previous stream.
    func start(api: DockerEngineAPI, containerID: String, tty: Bool) {
        stop()
        lines = []
        droppedLineCount = 0
        status = .streaming
        let options = LogOptions(follow: true, tail: tail, timestamps: true)
        task = Task { [weak self] in
            do {
                for try await batch in api.containerLogs(id: containerID, options: options, tty: tty) {
                    self?.append(batch)
                }
                if !Task.isCancelled {
                    self?.status = .ended
                }
            } catch {
                if !Task.isCancelled {
                    self?.status = .failed(HostSession.describe(error))
                }
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func clear() {
        droppedLineCount += lines.count
        lines.removeAll()
    }

    private func append(_ batch: [DockerLogLine]) {
        var rendered: [Line] = []
        rendered.reserveCapacity(batch.count)
        for line in batch {
            rendered.append(Line(
                id: nextID,
                stream: line.stream,
                timestamp: line.timestamp,
                plainText: ANSIParser.strip(line.text),
                attributed: ANSIAttributedString.make(from: line.text)
            ))
            nextID += 1
        }
        lines.append(contentsOf: rendered)
        if lines.count > maximumLines {
            let overflow = lines.count - maximumLines
            lines.removeFirst(overflow)
            droppedLineCount += overflow
        }
    }
}
