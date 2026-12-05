import DockerCore
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOHTTP1
import NIOPosix

/// A minimal Docker Engine stand-in served over a Unix socket, for client tests.
///
/// Responses deliberately split JSON lines and log frames across chunk boundaries.
final class FakeDockerEngine: Sendable {
    let socketPath: String
    private let channel: any Channel
    private let state: NIOLockedValueBox<State>

    struct State {
        var openConnections = 0
        var closedConnections = 0
        var requests: [String] = []
    }

    var closedConnections: Int { state.withLockedValue { $0.closedConnections } }
    var openConnections: Int { state.withLockedValue { $0.openConnections } }
    var requests: [String] { state.withLockedValue { $0.requests } }

    static func start() async throws -> FakeDockerEngine {
        let socketPath = "/tmp/dc-test-\(UUID().uuidString.prefix(8)).sock"
        unlink(socketPath)
        let state = NIOLockedValueBox(State())
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.backlog, value: 16)
            .childChannelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.configureHTTPServerPipeline()
                    try channel.pipeline.syncOperations.addHandler(FakeEngineHandler(state: state))
                }
            }
            .bind(unixDomainSocketPath: socketPath)
            .get()
        return FakeDockerEngine(socketPath: socketPath, channel: channel, state: state)
    }

    private init(socketPath: String, channel: any Channel, state: NIOLockedValueBox<State>) {
        self.socketPath = socketPath
        self.channel = channel
        self.state = state
    }

    func stop() async {
        try? await channel.close()
        unlink(socketPath)
    }

    /// Polls until `condition` holds or a second has passed.
    func eventually(_ condition: @Sendable (FakeDockerEngine) -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition(self) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition(self)
    }

    static func statsFrame(total: UInt64, system: UInt64, previousTotal: UInt64, previousSystem: UInt64) -> String {
        """
        {"read":"2026-12-05T11:47:59.476615428Z","cpu_stats":{"cpu_usage":{"total_usage":\(total)},"system_cpu_usage":\(system),"online_cpus":4},"precpu_stats":{"cpu_usage":{"total_usage":\(previousTotal)},"system_cpu_usage":\(previousSystem),"online_cpus":4},"memory_stats":{"usage":1000,"limit":4000,"stats":{"inactive_file":200}}}
        """
    }

    static func logFrame(_ stream: UInt8, _ text: String) -> [UInt8] {
        let payload = Array(text.utf8)
        let size = UInt32(payload.count)
        return [stream, 0, 0, 0, UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)] + payload
    }
}

private final class FakeEngineHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let state: NIOLockedValueBox<FakeDockerEngine.State>
    private var requestHead: HTTPRequestHead?
    private var repeatingTask: RepeatedTask?
    private var tick: UInt64 = 1

    init(state: NIOLockedValueBox<FakeDockerEngine.State>) {
        self.state = state
    }

    func channelActive(context: ChannelHandlerContext) {
        state.withLockedValue { $0.openConnections += 1 }
        context.fireChannelActive()
    }

    func channelInactive(context: ChannelHandlerContext) {
        repeatingTask?.cancel()
        state.withLockedValue { $0.closedConnections += 1 }
        context.fireChannelInactive()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case let .head(head):
            requestHead = head
        case .body:
            break
        case .end:
            guard let head = requestHead else { return }
            state.withLockedValue { $0.requests.append("\(head.method.rawValue) \(head.uri)") }
            respond(to: head, context: context)
        }
    }

    private func respond(to head: HTTPRequestHead, context: ChannelHandlerContext) {
        let path = String(head.uri.split(separator: "?", maxSplits: 1).first ?? "")
        switch (head.method, path) {
        case (.GET, "/_ping"):
            sendWhole(context: context, status: .ok, contentType: "text/plain", body: Array("OK".utf8))
        case (.GET, "/containers/json"):
            let body = """
            [{"Id":"abc123def4567890","Names":["/web"],"Image":"nginx:1.27","ImageID":"sha256:1","Command":"nginx","Created":1700000000,"Ports":[{"IP":"0.0.0.0","PrivatePort":80,"PublicPort":8080,"Type":"tcp"},{"IP":"::","PrivatePort":80,"PublicPort":8080,"Type":"tcp"}],"Labels":null,"State":"running","Status":"Up 2 hours (healthy)"}]
            """
            sendWhole(context: context, status: .ok, contentType: "application/json", body: Array(body.utf8))
        case (.GET, "/containers/missing/json"):
            sendWhole(context: context, status: .notFound, contentType: "application/json",
                      body: Array(#"{"message":"No such container: missing"}"#.utf8))
        case (.GET, "/containers/abc/stats"):
            let first = FakeDockerEngine.statsFrame(total: 0, system: 0, previousTotal: 0, previousSystem: 0) + "\n"
            let second = FakeDockerEngine.statsFrame(total: 300, system: 2_000, previousTotal: 100, previousSystem: 1_000) + "\n"
            let joined = Array((first + second).utf8)
            // Split the second frame across two chunks.
            let cut = first.utf8.count + 25
            sendChunked(context: context, contentType: "application/json", chunks: [Array(joined[..<cut]), Array(joined[cut...])])
        case (.GET, "/containers/endless/stats"):
            startEndlessStats(context: context)
        case (.GET, "/containers/abc/logs"):
            let frames = FakeDockerEngine.logFrame(1, "hello\nwor")
                + FakeDockerEngine.logFrame(2, "oops\n")
                + FakeDockerEngine.logFrame(1, "ld\n\u{1B}[31mred\u{1B}[0m\n")
                + FakeDockerEngine.logFrame(1, "tail without newline")
            // Split in the middle of a frame header and in the middle of a payload.
            sendChunked(context: context, contentType: "application/vnd.docker.multiplexed-stream",
                        chunks: [Array(frames[..<3]), Array(frames[3..<20]), Array(frames[20...])])
        case (.GET, "/containers/tty/logs"):
            sendChunked(context: context, contentType: "application/vnd.docker.raw-stream",
                        chunks: [Array("line one\r\nline ".utf8), Array("two\n".utf8)])
        case (.DELETE, _) where path.hasPrefix("/images/"):
            sendWhole(context: context, status: .ok, contentType: "application/json", body: Array("[]".utf8))
        case (.GET, "/slow"):
            break
        case (.POST, "/containers/abc/start"):
            sendWhole(context: context, status: .noContent, contentType: nil, body: [])
        case (.POST, "/containers/abc/stop"):
            sendWhole(context: context, status: .notModified, contentType: nil, body: [])
        default:
            sendWhole(context: context, status: .notFound, contentType: "application/json",
                      body: Array(#"{"message":"page not found"}"#.utf8))
        }
    }

    private func sendWhole(context: ChannelHandlerContext, status: HTTPResponseStatus, contentType: String?, body: [UInt8]) {
        var headers = HTTPHeaders()
        if let contentType { headers.add(name: "Content-Type", value: contentType) }
        headers.add(name: "Content-Length", value: String(body.count))
        context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers))), promise: nil)
        if !body.isEmpty {
            context.write(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(bytes: body)))), promise: nil)
        }
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }

    private func sendChunked(context: ChannelHandlerContext, contentType: String, chunks: [[UInt8]]) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: contentType)
        headers.add(name: "Transfer-Encoding", value: "chunked")
        context.writeAndFlush(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))), promise: nil)
        for chunk in chunks {
            context.writeAndFlush(wrapOutboundOut(.body(.byteBuffer(ByteBuffer(bytes: chunk)))), promise: nil)
        }
        context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
    }

    private func startEndlessStats(context: ChannelHandlerContext) {
        var headers = HTTPHeaders()
        headers.add(name: "Content-Type", value: "application/json")
        headers.add(name: "Transfer-Encoding", value: "chunked")
        context.writeAndFlush(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: .ok, headers: headers))), promise: nil)
        let bound = NIOLoopBound((self, context), eventLoop: context.eventLoop)
        repeatingTask = context.eventLoop.scheduleRepeatedTask(initialDelay: .milliseconds(5), delay: .milliseconds(20)) { _ in
            let (handler, context) = bound.value
            let tick = handler.tick
            handler.tick += 1
            let frame = FakeDockerEngine.statsFrame(
                total: tick * 200, system: tick * 1_000, previousTotal: (tick - 1) * 200, previousSystem: (tick - 1) * 1_000
            ) + "\n"
            context.writeAndFlush(handler.wrapOutboundOut(.body(.byteBuffer(ByteBuffer(string: frame)))), promise: nil)
        }
    }
}
