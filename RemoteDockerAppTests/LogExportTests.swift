import DockerCore
import Foundation
@testable import RemoteDockerApp
import SwiftUI
import Testing

struct LogExportTests {
    private static func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_800_000_000 + seconds)
    }

    private static func input(_ name: String, _ batches: [[(TimeInterval?, String)]], stream: LogStreamKind = .stdout) -> LogExporter.Input {
        let lines = AsyncThrowingStream<[DockerLogLine], any Error> { continuation in
            for batch in batches {
                continuation.yield(batch.map { DockerLogLine(stream: stream, timestamp: $0.0.map(date), text: $0.1) })
            }
            continuation.finish()
        }
        return LogExporter.Input(source: LogSource(containerID: name, containerName: name), lines: lines)
    }

    private static func plain(start: TimeInterval = 0, end: TimeInterval = 1_000) -> LogExportRequest {
        var request = LogExportRequest(start: date(start), end: date(end))
        request.format.includesTimestamps = false
        return request
    }

    private static func merge(_ inputs: [LogExporter.Input], _ request: LogExportRequest) async throws -> [String] {
        var lines: [String] = []
        let count = try await LogExporter.merge(inputs, request: request) { lines.append($0) }
        #expect(count == lines.count)
        return lines
    }

    @Test func mergesContainersInTimeOrderAcrossBatches() async throws {
        let lines = try await Self.merge([
            Self.input("api", [[(1, "a1"), (4, "a4")], [(6, "a6")]]),
            Self.input("db", [[(2, "d2")], [(4, "d4"), (5, "d5")]]),
        ], Self.plain())
        #expect(lines == ["[api] a1", "[db] d2", "[api] a4", "[db] d4", "[db] d5", "[api] a6"])
    }

    @Test func dropsLinesOutsideTheExactWindow() async throws {
        // The Engine rounds the window to whole seconds, so it sends a little more.
        let lines = try await Self.merge([
            Self.input("api", [[(9.5, "early"), (10, "start"), (15, "middle"), (20, "end"), (20.4, "late")]]),
        ], Self.plain(start: 10, end: 20))
        #expect(lines == ["[api] start", "[api] middle", "[api] end"])
    }

    @Test func lineWithoutTimestampFollowsThePreviousOne() async throws {
        let lines = try await Self.merge([
            Self.input("api", [[(3, "first"), (nil, "continued")]]),
            Self.input("db", [[(4, "later")]]),
        ], Self.plain())
        #expect(lines == ["[api] first", "[api] continued", "[db] later"])
    }

    @Test func appliesTheQueryAndFilters() async throws {
        var request = Self.plain()
        request.query = try LogQuery.parse("level >= warn")
        request.filters = [LogFilter(field: "container", value: "db", negated: true)]
        let lines = try await Self.merge([
            Self.input("api", [[(1, "level=info msg=ok"), (2, "level=error msg=boom")]]),
            Self.input("db", [[(3, "level=error msg=ignored")]]),
        ], request)
        #expect(lines == ["[api] level=error msg=boom"])
    }

    @Test func formatsTimestampsStreamsAndColors() throws {
        let source = LogSource(containerID: "x", containerName: "web")
        var format = LogExportFormat()
        let colored = "\u{1B}[31mred\u{1B}[0m"
        let line = format.format(text: colored, timestamp: Self.date(0), stream: .stderr, source: source)
        #expect(line.hasSuffix(" [web] [stderr] red"))
        #expect(try Date(line.prefix { $0 != " " }.description, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) == Self.date(0))

        format = LogExportFormat(includesTimestamps: false, includesContainerNames: false, marksStderr: false, keepsANSI: true)
        #expect(format.format(text: colored, timestamp: Self.date(0), stream: .stderr, source: source) == colored)
    }

    @Test func writesTheFileAndReplacesAnOldOne() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("web.log")
        try Data("old contents that are longer\n".utf8).write(to: url)

        let count = try await LogExporter.export([Self.input("web", [[(1, "one"), (2, "two")]])], request: Self.plain(), to: url)
        #expect(count == 2)
        #expect(try String(contentsOf: url, encoding: .utf8) == "[web] one\n[web] two\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["web.log"])
    }

    @Test func failedStreamLeavesNoFile() async throws {
        struct Broken: Error {}
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("web.log")
        let lines = AsyncThrowingStream<[DockerLogLine], any Error> { continuation in
            continuation.yield([DockerLogLine(stream: .stdout, timestamp: Self.date(1), text: "one")])
            continuation.finish(throwing: Broken())
        }
        let input = LogExporter.Input(source: LogSource(containerID: "web", containerName: "web"), lines: lines)
        await #expect(throws: Broken.self) {
            _ = try await LogExporter.export([input], request: Self.plain(), to: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func requestReadsTheWholeWindow() {
        let options = LogExportRequest(start: Self.date(0), end: Self.date(60)).logOptions
        #expect(options.tail == nil)
        #expect(!options.follow)
        #expect(options.timestamps)
        #expect(options.since == Self.date(0))
        #expect(options.until == Self.date(60))
    }

    @MainActor
    @Test func suggestsAFileNameAndValidates() {
        var calendar = Calendar.current
        calendar.timeZone = .current
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9, minute: 30))!
        let model = LogExportModel(start: start, end: start.addingTimeInterval(3_600), containerIDs: ["a"])
        #expect(model.suggestedFileName(hostName: "Local", containerNames: ["web/1"]) == "web-1-logs-20261214-0930-1030.log")
        #expect(model.suggestedFileName(hostName: "Local", containerNames: ["a", "b"]) == "Local-logs-20261214-0930-1030.log")
        #expect(model.validationMessage == nil)

        model.end = start
        #expect(model.validationMessage != nil)
        model.selectLast(600, now: start)
        model.containerIDs = []
        #expect(model.validationMessage == "Pick at least one container.")
    }

    @MainActor
    @Test func exportStartsFromTheExplorerWindow() {
        let explorer = LogExplorerModel()
        let now = Self.date(1_000)
        explorer.selectPreset(.last(3_600))
        #expect(explorer.exportWindow(now: now) == (now.addingTimeInterval(-3_600), now))
        explorer.zoom(to: Self.date(10), Self.date(20))
        #expect(explorer.exportWindow(now: now) == (Self.date(10), Self.date(20)))
    }
}
