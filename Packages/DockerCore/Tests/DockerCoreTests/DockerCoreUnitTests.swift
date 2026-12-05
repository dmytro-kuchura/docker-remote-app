@testable import DockerCore
import Foundation
import NIOCore
import Testing

@Suite("Stats calculation")
struct StatsCalculatorTests {
    private func stats(memory: ContainerStats.MemoryStats, total: UInt64 = 0, system: UInt64? = nil) -> ContainerStats {
        ContainerStats(
            cpuStats: .init(totalUsage: total, perCPUUsage: [1, 2], systemCPUUsage: system, onlineCPUs: nil),
            preCPUStats: .empty,
            memoryStats: memory
        )
    }

    @Test func cpuUsesDeltasAndOnlineCPUs() {
        let frame = ContainerStats(
            cpuStats: .init(totalUsage: 1_500, perCPUUsage: [], systemCPUUsage: 20_000, onlineCPUs: 8),
            preCPUStats: .init(totalUsage: 1_000, perCPUUsage: [], systemCPUUsage: 10_000, onlineCPUs: 8),
            memoryStats: .empty
        )
        #expect(abs(StatsCalculator.cpuPercent(frame) - 40) < 0.0001)
    }

    @Test func cpuIsZeroOnTheFirstFrame() {
        #expect(StatsCalculator.cpuPercent(stats(memory: .empty, total: 500, system: 9_000)) == 0)
    }

    @Test func onlineCPUsFallsBackToPerCPUCounters() {
        #expect(StatsCalculator.onlineCPUs(stats(memory: .empty)) == 2)
    }

    @Test(arguments: [
        ("total_inactive_file", UInt64(300), UInt64(700)),  // cgroup v1
        ("inactive_file", UInt64(300), UInt64(700)),        // cgroup v2
        ("cache", UInt64(300), UInt64(700)),                // engines before 19.03
        ("inactive_file", UInt64(5_000), UInt64(1_000)),    // never subtract more than the usage
    ])
    func memoryExcludesPageCache(key: String, reclaimable: UInt64, expected: UInt64) {
        let frame = stats(memory: .init(usage: 1_000, limit: 4_000, stats: [key: reclaimable]))
        #expect(StatsCalculator.memoryUsage(frame) == expected)
    }

    @Test func unlimitedMemoryFallsBackToHostMemory() {
        let usage = StatsCalculator.usage(from: stats(memory: .init(usage: 10, limit: 0, stats: [:])), hostMemory: 64)
        #expect(usage.memoryLimit == 64)
    }
}

@Suite("Log stream decoding")
struct LogDecodingTests {
    @Test func frameDecoderWaitsForCompleteFrames() throws {
        var decoder = DockerLogFrameDecoder()
        var buffer = ByteBuffer(bytes: [2, 0, 0, 0, 0, 0, 0, 3, 0x61])
        #expect(try decoder.decode(buffer: &buffer) == nil)
        buffer.writeBytes([0x62, 0x63])
        let frame = try #require(try decoder.decode(buffer: &buffer))
        #expect(frame.stream == .stderr)
        #expect(String(buffer: frame.payload) == "abc")
        #expect(buffer.readableBytes == 0)
    }

    @Test func assemblerKeepsStreamsApartAndParsesTimestamps() {
        var assembler = LogLineAssembler(parsesTimestamps: true)
        var lines = assembler.append(ByteBuffer(string: "2026-12-05T11:47:59.476615428Z par"), stream: .stdout)
        lines += assembler.append(ByteBuffer(string: "2026-12-05T11:48:00Z err\n"), stream: .stderr)
        lines += assembler.append(ByteBuffer(string: "tial\r\n"), stream: .stdout)

        #expect(lines.map(\.text) == ["err", "partial"])
        #expect(lines.map(\.stream) == [.stderr, .stdout])
        #expect(lines.allSatisfy { $0.timestamp != nil })
        #expect(assembler.flush().isEmpty)
    }
}

@Suite("ANSI parsing")
struct ANSIParserTests {
    @Test func plainTextIsOneSegment() {
        #expect(ANSIParser.parse("hello") == [ANSISegment(text: "hello", style: .plain)])
    }

    @Test func appliesColorsAndResets() {
        let segments = ANSIParser.parse("\u{1B}[1;31mERROR\u{1B}[0m done \u{1B}[38;5;208mx\u{1B}[38;2;1;2;3my")
        #expect(segments.map(\.text) == ["ERROR", " done ", "x", "y"])
        #expect(segments[0].style.bold)
        #expect(segments[0].style.foreground == .standard(1))
        #expect(segments[1].style == .plain)
        #expect(segments[2].style.foreground == .palette(208))
        #expect(segments[3].style.foreground == .rgb(1, 2, 3))
    }

    @Test func dropsNonColorSequences() {
        #expect(ANSIParser.strip("\u{1B}[2K\u{1B}]0;title\u{07}a\u{1B}[1Ab\u{1B}(Bc") == "abc")
    }
}

@Suite("Formatting")
struct FormattingTests {
    static let byteCases: [(UInt64, String)] = [
        (512, "512B"),
        (12 << 10, "12Ki"),
        (449 << 20, "449Mi"),
        (2 << 30, "2.00Gi"),
        (16 << 30, "16.0Gi"),
        (128 << 30, "128Gi"),
        ((1 << 30) - 100_000, "1.00Gi"),
    ]

    @Test(arguments: byteCases)
    func bytes(value: UInt64, expected: String) {
        #expect(ResourceFormatting.bytes(value) == expected)
    }

    @Test func percent() {
        #expect(ResourceFormatting.percent(1.4549) == "1.45%")
        #expect(ResourceFormatting.percent(12.34) == "12.3%")
        #expect(ResourceFormatting.percent(250.4) == "250%")
    }

    @Test func age() {
        let start = Date(timeIntervalSince1970: 0)
        #expect(ResourceFormatting.age(from: start, to: start.addingTimeInterval(45)) == "45s")
        #expect(ResourceFormatting.age(from: start, to: start.addingTimeInterval(3 * 3_600 + 44 * 60 + 5)) == "3h 44m")
        #expect(ResourceFormatting.age(from: start, to: start.addingTimeInterval(2 * 86_400 + 5 * 3_600)) == "2d 5h")
        #expect(ResourceFormatting.age(from: start, to: start.addingTimeInterval(7_200)) == "2h")
    }

    @Test func dockerDates() throws {
        let date = try #require(DockerDate.parse("2026-11-13T17:00:50.808077835Z"))
        #expect(abs(date.timeIntervalSince1970 - 1_794_589_250.808) < 0.001)
        #expect(DockerDate.parse("2026-11-13T17:00:50Z") != nil)
        #expect(DockerDate.parse("2026-11-13T17:00:50.123456+02:00") != nil)
        #expect(DockerDate.parse("0001-01-01T00:00:00Z") == nil)
    }
}

@Suite("Models")
struct ModelTests {
    @Test func portsAreDeduplicatedAndSorted() {
        let ports = [
            PortMapping(ip: "::", privatePort: 80, publicPort: 8080, type: "tcp"),
            PortMapping(ip: nil, privatePort: 9000, publicPort: nil, type: "tcp"),
            PortMapping(ip: "0.0.0.0", privatePort: 5432, publicPort: 5432, type: "tcp"),
            PortMapping(ip: "0.0.0.0", privatePort: 80, publicPort: 8080, type: "tcp"),
        ]
        #expect(PortMapping.deduplicated(ports).map(\.displayString) == ["5432:5432/tcp", "8080:80/tcp", "9000/tcp"])
    }

    @Test func imageReferenceSplitsRegistryPorts() throws {
        let json = #"[{"Id":"sha256:0123456789abcdef","RepoTags":["registry:5000/team/app:1.2"],"Created":1,"Size":10,"Containers":-1}]"#
        let image = try #require(try JSONDecoder().decode([ImageSummary].self, from: Data(json.utf8)).first)
        #expect(image.primaryReference.repository == "registry:5000/team/app")
        #expect(image.primaryReference.tag == "1.2")
        #expect(image.shortID == "0123456789ab")
        #expect(image.containers == nil)
    }

    @Test func hostInitials() {
        #expect(DockerHostConfiguration.local.initials == "LC")
        #expect(DockerHostConfiguration(name: "Prod EU", connection: .ssh(.init(host: "a")), badgeColor: .red).initials == "PE")
        #expect(DockerHostConfiguration(name: "staging", connection: .ssh(.init(host: "a")), badgeColor: .red).initials == "ST")
    }

    @Test func hostStoreRoundTripsAndSkipsLocal() throws {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "dc-\(UUID().uuidString)/hosts.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = HostConfigurationStore(fileURL: url)
        let remote = DockerHostConfiguration(
            name: "vps",
            connection: .ssh(.init(host: "vps", user: "deploy", port: 2222)),
            badgeColor: .green
        )

        #expect(try store.load().isEmpty)
        try store.save([.local, remote])
        #expect(try store.load() == [remote])
    }
}

@Suite("SSH command lines")
struct SSHArgumentTests {
    @Test func destinationEndsOptionParsing() {
        let arguments = SSHArguments.destination(.init(host: "prod", user: "deploy", port: 2222))
        #expect(arguments == ["-p", "2222", "-l", "deploy", "--", "prod"])
    }

    @Test(arguments: ["", "-oProxyCommand=x", "two words", "host\nname"])
    func rejectsUnsafeHosts(host: String) {
        #expect(throws: SSHTunnelError.self) { try SSHArguments.validate(.init(host: host)) }
    }

    @Test func rejectsRelativeRemoteSockets() {
        #expect(throws: SSHTunnelError.self) {
            try SSHArguments.validate(.init(host: "prod", remoteSocketPath: "docker.sock"))
        }
    }

    @Test func parsesSSHGOutput() {
        let resolved = SSHConfigResolver.parse("user deploy\nhostname 203.0.113.7\nport 2222\n", fallbackHost: "prod")
        #expect(resolved == ResolvedSSHHost(hostname: "203.0.113.7", user: "deploy", port: 2222))
    }

    @Test func resolvesWithTheSystemSSH() async throws {
        let resolved = try await SSHConfigResolver.resolve(.init(host: "docker-core-test.invalid", user: "tester", port: 2022))
        #expect(resolved.user == "tester")
        #expect(resolved.port == 2022)
    }

    @Test func socketPathsFitTheUnixLimit() {
        let manager = SSHTunnelManager()
        #expect(manager.localSocketPath(for: UUID()).utf8.count < 104)
    }

    @Test func permissionDeniedSuggestsAuthorizingTheKey() throws {
        let hint = try #require(SSHTroubleshooting.hint(
            for: "root@142.93.173.233: Permission denied (publickey,password).",
            configuration: .init(host: "142.93.173.233", user: "root")
        ))
        #expect(hint.contains("ssh-copy-id root@142.93.173.233"))
    }

    @Test func failedStartIsThrownNotReportedAsTermination() async throws {
        // A stand-in for ssh that fails authentication the way OpenSSH does.
        let script = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "fake-ssh-\(UUID().uuidString).sh")
        try "#!/bin/sh\necho 'root@host: Permission denied (publickey,password).' >&2\nexit 255\n"
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }

        let manager = SSHTunnelManager(settings: .init(sshExecutable: script.path))
        let terminations = TerminationLog()
        do {
            _ = try await manager.openSocketTunnel(hostID: UUID(), configuration: .init(host: "host", user: "root")) { _ in
                terminations.record()
            }
            Issue.record("the tunnel should not open")
        } catch let SSHTunnelError.exited(status, diagnostics) {
            #expect(status == 255)
            #expect(diagnostics.contains("Permission denied"))
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(terminations.count == 0)
    }
}

private final class TerminationLog: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func record() { lock.withLock { value += 1 } }
    var count: Int { lock.withLock { value } }
}
