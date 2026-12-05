@testable import DockerCore
import Foundation
import Testing

@Suite("DockerSocketClient against a fake Engine")
struct DockerSocketClientTests {
    @Test func pingAndListContainers() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        try await api.ping()
        let containers = try await api.containers()

        #expect(containers.count == 1)
        let web = try #require(containers.first)
        #expect(web.name == "web")
        #expect(web.labels.isEmpty)
        #expect(web.health == .healthy)
        #expect(web.uniquePorts.map(\.displayString) == ["8080:80/tcp"])
        #expect(engine.requests.contains("GET /containers/json?all=true"))
    }

    @Test func engineErrorsCarryTheMessage() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        await #expect(throws: DockerClientError.engine(status: 404, message: "No such container: missing")) {
            _ = try await api.inspectContainer(id: "missing")
        }
    }

    @Test func notModifiedCountsAsSuccess() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        try await api.perform(.start, containerID: "abc")
        try await api.perform(.stop, containerID: "abc", stopTimeout: 5)
        #expect(engine.requests.contains("POST /containers/abc/stop?t=5"))
    }

    @Test func removesImagesByIDAndByTagReference() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        try await api.removeImage(id: "sha256:0123", force: true)
        try await api.removeImage(id: "registry:5000/team/app:1.2")

        #expect(engine.requests.contains("DELETE /images/sha256:0123?force=true"))
        #expect(engine.requests.contains("DELETE /images/registry:5000/team/app:1.2?force=false"))
    }

    @Test func statsStreamDecodesFramesSplitAcrossChunks() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        var usages: [ContainerResourceUsage] = []
        // A buffering policy of `.bufferingNewest(1)` may drop frames for slow consumers,
        // so this test drains the raw stream through the streaming client instead.
        let stream = api.containerStats(id: "abc")
        for try await stats in stream {
            usages.append(StatsCalculator.usage(from: stats))
        }

        #expect(!usages.isEmpty)
        let last = try #require(usages.last)
        // (300 - 100) / (2000 - 1000) × 4 CPUs × 100
        #expect(abs(last.cpuPercent - 80) < 0.0001)
        #expect(last.memoryUsage == 800)
        #expect(last.memoryLimit == 4000)
    }

    @Test func multiplexedLogsAreDemultiplexedIntoLines() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        var lines: [DockerLogLine] = []
        for try await batch in api.containerLogs(id: "abc", options: LogOptions(follow: false, tail: 10), tty: false) {
            lines += batch
        }

        #expect(lines.map(\.text) == ["hello", "oops", "world", "\u{1B}[31mred\u{1B}[0m", "tail without newline"])
        #expect(lines.map(\.stream) == [.stdout, .stderr, .stdout, .stdout, .stdout])
    }

    @Test func rawTTYLogsAreSplitIntoLines() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        var lines: [String] = []
        // The Content-Type header wins over the (wrong) tty hint.
        for try await batch in api.containerLogs(id: "tty", options: LogOptions(follow: false), tty: false) {
            lines += batch.map(\.text)
        }
        #expect(lines == ["line one", "line two"])
    }

    @Test func breakingOutOfAStreamClosesTheConnection() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let api = DockerEngineAPI(socketPath: engine.socketPath)

        var received = 0
        for try await stats in api.containerStats(id: "endless") {
            #expect(StatsCalculator.cpuPercent(stats) > 0)
            received += 1
            if received == 3 { break }
        }

        #expect(received == 3)
        #expect(await engine.eventually { $0.closedConnections == $0.openConnections })
    }

    @Test func shutdownEndsStreamsInFlight() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let client = DockerSocketClient(socketPath: engine.socketPath)
        let api = DockerEngineAPI(client: client)

        let consumer = Task {
            var count = 0
            do {
                for try await _ in api.containerStats(id: "endless") { count += 1 }
            } catch {
                return (count, error as? DockerClientError)
            }
            return (count, nil)
        }
        #expect(await engine.eventually { $0.openConnections == 1 })
        try await Task.sleep(for: .milliseconds(60))
        await client.shutdown()
        let (count, error) = await consumer.value

        #expect(count > 0)
        #expect(error == .clientShutDown)
        await #expect(throws: DockerClientError.clientShutDown) { try await api.ping() }
    }

    @Test func requestsTimeOut() async throws {
        let engine = try await FakeDockerEngine.start()
        defer { Task { await engine.stop() } }
        let client = DockerSocketClient(socketPath: engine.socketPath)

        await #expect(throws: DockerClientError.timedOut(.milliseconds(200))) {
            _ = try await client.send(.get("/slow", timeout: .milliseconds(200)))
        }
    }

    @Test func missingSocketIsReported() async throws {
        let api = DockerEngineAPI(socketPath: "/tmp/dc-test-does-not-exist.sock")
        do {
            try await api.ping()
            Issue.record("ping should fail")
        } catch let DockerClientError.socketUnavailable(path, reason) {
            #expect(path == "/tmp/dc-test-does-not-exist.sock")
            #expect(reason.contains("no such file"))
        }
    }
}

/// Read-only checks against the real local Engine. Run with `DOCKER_LIVE_TESTS=1 swift test`.
@Suite("Live Docker Engine", .enabled(if: ProcessInfo.processInfo.environment["DOCKER_LIVE_TESTS"] == "1"))
struct LiveDockerEngineTests {
    let api: DockerEngineAPI

    init() throws {
        let socket = try #require(DockerSocketLocator.locate(), "no local Docker socket")
        api = DockerEngineAPI(socketPath: socket)
    }

    @Test func readsInfoContainersAndDetails() async throws {
        try await api.ping()
        let info = try await api.info()
        #expect(info.cpuCount > 0)
        #expect(info.memoryTotal > 0)

        let containers = try await api.containers()
        for container in containers {
            let details = try await api.inspectContainer(id: container.id)
            #expect(details.id == container.id)
        }
        _ = try await api.images()
        _ = try await api.volumes()
        _ = try await api.networks()
    }

    @Test func streamsStatsAndLogsOfARunningContainer() async throws {
        let containers = try await api.containers()
        guard let running = containers.first(where: { $0.state == .running }) else { return }

        var frames = 0
        for try await stats in api.containerStats(id: running.id) {
            let usage = StatsCalculator.usage(from: stats)
            #expect(usage.memoryLimit > 0)
            frames += 1
            if frames == 2 { break }
        }
        #expect(frames == 2)

        let details = try await api.inspectContainer(id: running.id)
        var lines = 0
        for try await batch in api.containerLogs(id: running.id, options: LogOptions(follow: false, tail: 5, timestamps: true), tty: details.config.tty) {
            lines += batch.count
            #expect(batch.allSatisfy { $0.timestamp != nil })
        }
        #expect(lines <= 5)
    }

    @Test func logWindowAndRecordsOfRunningContainers() async throws {
        let running = try await api.containers().filter { $0.state == .running }.prefix(4)
        let since = Date().addingTimeInterval(-86_400)
        var buffer = LogRecordBuffer(capacity: 10_000)
        for (index, container) in running.enumerated() {
            let options = LogOptions(follow: false, tail: 500, timestamps: true, since: since)
            var sequence = 0
            for try await batch in api.containerLogs(id: container.id, options: options, tty: false) {
                buffer.insert(batch.map { line in
                    defer { sequence += 1 }
                    return LogRecord(id: index << 40 | sequence, line: line, source: LogSource(container: container))
                })
            }
        }
        let records = buffer.records
        // The Engine applies `since` (to the second); the buffer keeps time order across containers.
        #expect(records.allSatisfy { $0.timestamp >= since.addingTimeInterval(-1) })
        #expect(zip(records, records.dropFirst()).allSatisfy { !LogRecordBuffer.precedes($1, $0) })
        guard let first = records.first, let last = records.last else { return }
        let histogram = LogHistogram.make(records: records, domain: first.timestamp...last.timestamp)
        #expect(histogram.buckets.map(\.total).reduce(0, +) == records.count)
    }
}
