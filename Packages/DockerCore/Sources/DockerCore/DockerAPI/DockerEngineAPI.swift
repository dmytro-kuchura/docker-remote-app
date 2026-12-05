import Foundation
import NIOCore
import NIOExtras
import NIOFoundationCompat

/// Options for `GET /containers/{id}/logs`.
public struct LogOptions: Sendable, Hashable {
    /// Keep the connection open and deliver new output as it is written.
    public var follow: Bool
    /// Number of lines to return from the end of the log; nil returns everything.
    public var tail: Int?
    /// Prefix each line with the Engine's timestamp (parsed into ``DockerLogLine/timestamp``).
    public var timestamps: Bool
    /// Only output written at or after this time (sent rounded down to the second).
    public var since: Date?
    /// Only output written before this time (sent rounded up to the second; API 1.35+).
    public var until: Date?

    public init(follow: Bool = true, tail: Int? = 200, timestamps: Bool = false, since: Date? = nil, until: Date? = nil) {
        self.follow = follow
        self.tail = tail
        self.timestamps = timestamps
        self.since = since
        self.until = until
    }

    /// The query items of `GET /containers/{id}/logs`.
    var queryItems: [URLQueryItem] {
        var items = [
            URLQueryItem(name: "stdout", value: "true"),
            URLQueryItem(name: "stderr", value: "true"),
            URLQueryItem(name: "follow", value: follow ? "true" : "false"),
            URLQueryItem(name: "timestamps", value: timestamps ? "true" : "false"),
            URLQueryItem(name: "tail", value: tail.map(String.init) ?? "all"),
        ]
        // The Engine reads Unix seconds; whole seconds keep the window inclusive, and callers
        // trim the edges with the parsed timestamps.
        if let since {
            items.append(URLQueryItem(name: "since", value: String(Int64(since.timeIntervalSince1970.rounded(.down)))))
        }
        if let until {
            items.append(URLQueryItem(name: "until", value: String(Int64(until.timeIntervalSince1970.rounded(.up)))))
        }
        return items
    }
}

/// Container lifecycle operations.
public enum ContainerAction: String, Sendable, Hashable, CaseIterable {
    case start, stop, restart, pause, unpause, kill

    public var displayName: String {
        switch self {
        case .start: "Start"
        case .stop: "Stop"
        case .restart: "Restart"
        case .pause: "Pause"
        case .unpause: "Resume"
        case .kill: "Kill"
        }
    }
}

/// Typed access to the Docker Engine API endpoints the app uses.
public struct DockerEngineAPI: Sendable {
    public let client: DockerSocketClient

    public init(client: DockerSocketClient) {
        self.client = client
    }

    public init(socketPath: String) {
        self.init(client: DockerSocketClient(socketPath: socketPath))
    }

    // MARK: - System

    /// `GET /_ping`: returns normally when the Engine answers `OK`.
    public func ping() async throws {
        let response = try await client.send(.get("/_ping", timeout: .seconds(10)))
        let text = String(decoding: response.body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text == "OK" else {
            throw DockerClientError.decoding(type: "ping", reason: "expected OK, got \(text.prefix(80))")
        }
    }

    /// `GET /info`: host capacity and engine facts.
    public func info() async throws -> SystemInfo {
        try await client.send(.get("/info")).decode(SystemInfo.self)
    }

    // MARK: - Containers

    /// `GET /containers/json`.
    public func containers(all: Bool = true) async throws -> [ContainerSummary] {
        try await client
            .send(.get("/containers/json", query: [URLQueryItem(name: "all", value: all ? "true" : "false")]))
            .decode([ContainerSummary].self)
    }

    /// `GET /containers/{id}/json`.
    public func inspectContainer(id: String) async throws -> ContainerDetails {
        try await client.send(.get("/containers/\(Self.escape(id))/json")).decode(ContainerDetails.self)
    }

    /// A single stats sample without the one-second priming delay.
    public func containerStatsSnapshot(id: String) async throws -> ContainerStats {
        try await client
            .send(.get("/containers/\(Self.escape(id))/stats", query: [
                URLQueryItem(name: "stream", value: "false"),
                URLQueryItem(name: "one-shot", value: "true"),
            ]))
            .decode(ContainerStats.self)
    }

    /// `GET /containers/{id}/stats?stream=true`: one frame about every second until cancelled.
    ///
    /// Only the newest frame is buffered: a slow consumer skips frames instead of falling behind.
    /// The stream finishes when the container stops.
    public func containerStats(id: String) -> AsyncThrowingStream<ContainerStats, any Error> {
        jsonLineStream(
            .get("/containers/\(Self.escape(id))/stats", query: [URLQueryItem(name: "stream", value: "true")]),
            as: ContainerStats.self,
            bufferingPolicy: .bufferingNewest(1)
        )
    }

    /// `GET /containers/{id}/logs`: batches of complete lines, one batch per chunk the Engine sends.
    ///
    /// - Parameter tty: whether the container was created with a TTY. Engines with API 1.42 and
    ///   later announce the stream format in `Content-Type`; this is the fallback for older ones.
    public func containerLogs(id: String, options: LogOptions = LogOptions(), tty: Bool) -> AsyncThrowingStream<[DockerLogLine], any Error> {
        let request = DockerRequest.get("/containers/\(Self.escape(id))/logs", query: options.queryItems)
        let client = self.client

        return AsyncThrowingStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task {
                do {
                    try await client.withStreamingResponse(request) { head, body in
                        let contentType = head[header: "content-type"] ?? ""
                        let multiplexed = contentType.contains("multiplexed-stream")
                            || (!contentType.contains("raw-stream") && !tty)
                        var assembler = LogLineAssembler(parsesTimestamps: options.timestamps)

                        if multiplexed {
                            let frames = NIOSingleStepByteToMessageProcessor(DockerLogFrameDecoder())
                            for try await chunk in body {
                                var lines: [DockerLogLine] = []
                                try frames.process(buffer: chunk) { frame in
                                    lines += assembler.append(frame.payload, stream: frame.stream)
                                }
                                if !lines.isEmpty { continuation.yield(lines) }
                            }
                        } else {
                            for try await chunk in body {
                                let lines = assembler.append(chunk, stream: .stdout)
                                if !lines.isEmpty { continuation.yield(lines) }
                            }
                        }
                        let rest = assembler.flush()
                        if !rest.isEmpty { continuation.yield(rest) }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? nil : error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs a lifecycle operation. `stop`, `restart` and `kill` wait for the Engine to finish.
    ///
    /// - Parameter stopTimeout: seconds to wait before killing on `stop` and `restart`;
    ///   nil uses the container's configured stop timeout.
    public func perform(_ action: ContainerAction, containerID id: String, stopTimeout: Int? = nil) async throws {
        var query: [URLQueryItem] = []
        if let stopTimeout, action == .stop || action == .restart {
            query.append(URLQueryItem(name: "t", value: String(stopTimeout)))
        }
        // Stopping waits for the container's stop timeout (10 s by default, configurable).
        _ = try await client.send(.post(
            "/containers/\(Self.escape(id))/\(action.rawValue)",
            query: query,
            timeout: .seconds(Int64((stopTimeout ?? 30) + 90))
        ))
    }

    /// `DELETE /containers/{id}`.
    public func removeContainer(id: String, force: Bool = false, removeVolumes: Bool = false) async throws {
        _ = try await client.send(.delete("/containers/\(Self.escape(id))", query: [
            URLQueryItem(name: "force", value: force ? "true" : "false"),
            URLQueryItem(name: "v", value: removeVolumes ? "true" : "false"),
        ], timeout: .seconds(90)))
    }

    // MARK: - Images, volumes, networks

    /// `GET /images/json`.
    public func images() async throws -> [ImageSummary] {
        try await client.send(.get("/images/json")).decode([ImageSummary].self)
    }

    /// `DELETE /images/{name}`.
    ///
    /// - Parameter reference: an image ID, or a `repository:tag` reference to remove just that
    ///   tag (the image itself goes when its last tag does). Slashes in repository names are kept.
    public func removeImage(id reference: String, force: Bool = false) async throws {
        _ = try await client.send(.delete("/images/\(Self.escape(reference, keepingSlashes: true))", query: [
            URLQueryItem(name: "force", value: force ? "true" : "false"),
        ], timeout: .seconds(120)))
    }

    /// `GET /volumes`.
    public func volumes() async throws -> [VolumeSummary] {
        try await client.send(.get("/volumes")).decode(VolumeListResponse.self).volumes
    }

    /// `DELETE /volumes/{name}`.
    public func removeVolume(name: String, force: Bool = false) async throws {
        _ = try await client.send(.delete("/volumes/\(Self.escape(name))", query: [
            URLQueryItem(name: "force", value: force ? "true" : "false"),
        ], timeout: .seconds(60)))
    }

    /// `GET /networks`.
    public func networks() async throws -> [NetworkSummary] {
        try await client.send(.get("/networks")).decode([NetworkSummary].self)
    }

    /// `DELETE /networks/{id}`.
    public func removeNetwork(id: String) async throws {
        _ = try await client.send(.delete("/networks/\(Self.escape(id))", timeout: .seconds(60)))
    }

    // MARK: - Helpers

    /// Decodes a newline-delimited JSON stream, one value per line.
    private func jsonLineStream<Value: Decodable & Sendable>(
        _ request: DockerRequest,
        as type: Value.Type,
        bufferingPolicy: AsyncThrowingStream<Value, any Error>.Continuation.BufferingPolicy
    ) -> AsyncThrowingStream<Value, any Error> {
        let client = self.client
        return AsyncThrowingStream(bufferingPolicy: bufferingPolicy) { continuation in
            let task = Task {
                do {
                    try await client.withStreamingResponse(request) { _, body in
                        let decoder = JSONDecoder()
                        let lines = NIOSingleStepByteToMessageProcessor(LineBasedFrameDecoder(), maximumBufferSize: 16 << 20)
                        let emit: (ByteBuffer) throws -> Void = { line in
                            guard line.readableBytesView.contains(where: { $0 > 0x20 }) else { return }
                            do {
                                continuation.yield(try decoder.decode(Value.self, from: line))
                            } catch {
                                throw DockerClientError.decoding(type: String(describing: Value.self), reason: String(describing: error))
                            }
                        }
                        for try await chunk in body {
                            try lines.process(buffer: chunk, emit)
                        }
                        try lines.finishProcessing(seenEOF: true, emit)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: Task.isCancelled ? nil : error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Percent-encodes a path segment (names and IDs are restricted, but never trust them).
    static func escape(_ segment: String, keepingSlashes: Bool = false) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: keepingSlashes ? "?#" : "/?#")
        return segment.addingPercentEncoding(withAllowedCharacters: allowed) ?? segment
    }
}
