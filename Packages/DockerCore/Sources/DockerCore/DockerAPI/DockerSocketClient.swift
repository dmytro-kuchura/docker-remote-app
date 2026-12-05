import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOFoundationCompat
import NIOHTTP1
import NIOPosix

/// HTTP methods used by the Docker Engine API.
public enum DockerHTTPMethod: String, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
    case head = "HEAD"
}

/// One HTTP request to the Docker Engine.
public struct DockerRequest: Sendable {
    public var method: DockerHTTPMethod
    public var path: String
    public var query: [URLQueryItem]
    public var body: Data?
    public var contentType: String?
    /// For ``DockerSocketClient/send(_:)`` the deadline for the whole exchange; for
    /// ``DockerSocketClient/withStreamingResponse(_:_:)`` the deadline for the response head only.
    public var timeout: Duration

    public init(
        method: DockerHTTPMethod,
        path: String,
        query: [URLQueryItem] = [],
        body: Data? = nil,
        contentType: String? = nil,
        timeout: Duration = .seconds(30)
    ) {
        self.method = method
        self.path = path
        self.query = query
        self.body = body
        self.contentType = contentType
        self.timeout = timeout
    }

    public static func get(_ path: String, query: [URLQueryItem] = [], timeout: Duration = .seconds(30)) -> DockerRequest {
        DockerRequest(method: .get, path: path, query: query, timeout: timeout)
    }

    public static func post(_ path: String, query: [URLQueryItem] = [], timeout: Duration = .seconds(30)) -> DockerRequest {
        DockerRequest(method: .post, path: path, query: query, timeout: timeout)
    }

    public static func delete(_ path: String, query: [URLQueryItem] = [], timeout: Duration = .seconds(30)) -> DockerRequest {
        DockerRequest(method: .delete, path: path, query: query, timeout: timeout)
    }

    /// The request target: the path plus the percent-encoded query.
    public var uri: String {
        var components = URLComponents()
        components.path = path
        if !query.isEmpty {
            components.queryItems = query
            // URLComponents leaves `+` as is, which Go's query parser reads as a space.
            components.percentEncodedQuery = components.percentEncodedQuery?
                .replacingOccurrences(of: "+", with: "%2B")
        }
        return components.string ?? path
    }
}

/// Status line and headers of an Engine response.
public struct DockerResponseHead: Sendable, Hashable {
    public let status: Int
    public let reason: String
    /// Header values keyed by lowercased name; repeated headers are joined with `, `.
    public let headers: [String: String]

    public init(status: Int, reason: String, headers: [String: String]) {
        self.status = status
        self.reason = reason
        self.headers = headers
    }

    init(_ head: HTTPResponseHead) {
        var headers: [String: String] = [:]
        for (name, value) in head.headers {
            let key = name.lowercased()
            headers[key] = headers[key].map { "\($0), \(value)" } ?? value
        }
        self.init(status: Int(head.status.code), reason: head.status.reasonPhrase, headers: headers)
    }

    /// 2xx, plus 304, which the Engine returns when a container is already in the requested state.
    public var isSuccess: Bool { (200..<300).contains(status) || status == 304 }

    public subscript(header name: String) -> String? { headers[name.lowercased()] }
}

/// A complete, buffered Engine response.
public struct DockerResponse: Sendable {
    public let head: DockerResponseHead
    public let body: Data

    public init(head: DockerResponseHead, body: Data) {
        self.head = head
        self.body = body
    }

    /// Decodes the JSON body, reporting failures as ``DockerClientError/decoding(type:reason:)``.
    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        do {
            return try JSONDecoder().decode(T.self, from: body)
        } catch {
            throw DockerClientError.decoding(type: String(describing: T.self), reason: String(describing: error))
        }
    }

    /// The `message` of an Engine error body, or the raw body text.
    var engineMessage: String {
        DockerClientError.engineMessage(from: body, fallback: head.reason)
    }
}

/// Errors raised while talking to the Docker Engine.
public enum DockerClientError: Error, Sendable, Equatable, LocalizedError {
    /// The socket could not be connected (missing, refused or permission denied).
    case socketUnavailable(path: String, reason: String)
    /// The Engine closed the connection before the response was complete.
    case connectionClosed
    case timedOut(Duration)
    /// The Engine answered with an error status.
    case engine(status: Int, message: String)
    case decoding(type: String, reason: String)
    /// The client was shut down, for example because the host was disconnected.
    case clientShutDown

    public var errorDescription: String? {
        switch self {
        case let .socketUnavailable(path, reason):
            "Cannot connect to the Docker socket at \(path): \(reason)."
        case .connectionClosed:
            "The Docker Engine closed the connection unexpectedly."
        case let .timedOut(duration):
            "The Docker Engine did not respond within \(duration.components.seconds) seconds."
        case let .engine(status, message):
            "Docker Engine error \(status): \(message)"
        case let .decoding(type, reason):
            "Unexpected \(type) response from the Docker Engine: \(reason)"
        case .clientShutDown:
            "The connection to this Docker host was closed."
        }
    }

    static func engineMessage(from body: Data, fallback: String) -> String {
        struct EngineError: Decodable { let message: String }
        if let decoded = try? JSONDecoder().decode(EngineError.self, from: body) {
            return decoded.message
        }
        let text = String(decoding: body, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? fallback : text
    }
}

/// The body of a streaming Engine response, delivered chunk by chunk as the Engine writes it.
///
/// Chunked transfer encoding is already removed: each element is payload. Iterate it once.
public struct DockerResponseBody: AsyncSequence {
    public typealias Element = ByteBuffer

    final class Storage {
        var iterator: NIOAsyncChannelInboundStream<HTTPClientResponsePart>.AsyncIterator
        var isFinished = false

        init(iterator: NIOAsyncChannelInboundStream<HTTPClientResponsePart>.AsyncIterator) {
            self.iterator = iterator
        }
    }

    let storage: Storage

    public struct AsyncIterator: AsyncIteratorProtocol {
        let storage: Storage

        public mutating func next() async throws -> ByteBuffer? {
            while !storage.isFinished {
                guard let part = try await storage.iterator.next() else {
                    storage.isFinished = true
                    throw DockerClientError.connectionClosed
                }
                switch part {
                case let .body(buffer):
                    return buffer
                case .end:
                    storage.isFinished = true
                case .head:
                    continue
                }
            }
            return nil
        }
    }

    public func makeAsyncIterator() -> AsyncIterator {
        AsyncIterator(storage: storage)
    }

    /// Reads the remaining body into memory.
    public func collect() async throws -> ByteBuffer {
        var collected = ByteBuffer()
        for try await chunk in self {
            var chunk = chunk
            collected.writeBuffer(&chunk)
        }
        return collected
    }
}

/// An HTTP/1.1 client for the Docker Engine API over a Unix domain socket, built on SwiftNIO.
///
/// Every request uses its own connection, so long-lived streams (stats, logs) never block
/// short requests. The actor tracks open connections so ``shutdown()`` can close them all,
/// which ends every stream in flight.
public actor DockerSocketClient {
    public nonisolated let socketPath: String
    private nonisolated let eventLoopGroup: any EventLoopGroup
    private var openChannels: [ObjectIdentifier: any Channel] = [:]
    private var isShutDown = false

    public init(socketPath: String, eventLoopGroup: any EventLoopGroup = MultiThreadedEventLoopGroup.singleton) {
        self.socketPath = socketPath
        self.eventLoopGroup = eventLoopGroup
    }

    /// Sends a request and buffers the whole response.
    ///
    /// - Throws: ``DockerClientError/engine(status:message:)`` for error statuses.
    public nonisolated func send(_ request: DockerRequest) async throws -> DockerResponse {
        try await perform(request, deadlineCoversBody: true) { head, body in
            let data = Data(buffer: try await body.collect())
            let response = DockerResponse(head: head, body: data)
            guard head.isSuccess else {
                throw DockerClientError.engine(status: head.status, message: response.engineMessage)
            }
            return response
        }
    }

    /// Sends a request and hands the response body to `handler` as it streams in.
    ///
    /// The connection stays open until `handler` returns or the calling task is cancelled.
    /// Error statuses are thrown before `handler` runs.
    public nonisolated func withStreamingResponse<Result: Sendable>(
        _ request: DockerRequest,
        _ handler: (DockerResponseHead, DockerResponseBody) async throws -> Result
    ) async throws -> Result {
        try await perform(request, deadlineCoversBody: false) { head, body in
            guard head.isSuccess else {
                let data = Data(buffer: (try? await body.collect()) ?? ByteBuffer())
                throw DockerClientError.engine(
                    status: head.status,
                    message: DockerClientError.engineMessage(from: data, fallback: head.reason)
                )
            }
            return try await handler(head, body)
        }
    }

    /// Closes every open connection and rejects further requests.
    public func shutdown() {
        isShutDown = true
        for channel in openChannels.values {
            channel.close(promise: nil)
        }
        openChannels.removeAll()
    }

    // MARK: - Connection handling

    private func ensureOpen() throws {
        guard !isShutDown else { throw DockerClientError.clientShutDown }
    }

    private func register(_ channel: any Channel) throws {
        guard !isShutDown else { throw DockerClientError.clientShutDown }
        openChannels[ObjectIdentifier(channel)] = channel
    }

    private func unregister(_ channel: any Channel) {
        openChannels[ObjectIdentifier(channel)] = nil
    }

    private nonisolated func perform<Result: Sendable>(
        _ request: DockerRequest,
        deadlineCoversBody: Bool,
        _ handler: (DockerResponseHead, DockerResponseBody) async throws -> Result
    ) async throws -> Result {
        try Task.checkCancellation()
        try await ensureOpen()
        let asyncChannel = try await connect()
        let channel = asyncChannel.channel
        do {
            try await register(channel)
        } catch {
            // Every NIOAsyncChannel must be finished through executeThenClose.
            try? await asyncChannel.executeThenClose { _, _ in }
            throw error
        }

        // The deadline closes the connection, which ends any read in progress.
        let timedOut = NIOLockedValueBox(false)
        let deadline = channel.eventLoop.scheduleTask(in: TimeAmount(request.timeout)) {
            timedOut.withLockedValue { $0 = true }
            channel.close(promise: nil)
        }

        do {
            let result = try await withTaskCancellationHandler {
                try await asyncChannel.executeThenClose { inbound, outbound in
                    try await Self.write(request, to: outbound)
                    var iterator = inbound.makeAsyncIterator()
                    let head = try await Self.readHead(from: &iterator)
                    if !deadlineCoversBody {
                        deadline.cancel()
                    }
                    let body = DockerResponseBody(storage: DockerResponseBody.Storage(iterator: iterator))
                    return try await handler(head, body)
                }
            } onCancel: {
                channel.close(promise: nil)
            }
            deadline.cancel()
            await unregister(channel)
            return result
        } catch {
            deadline.cancel()
            await unregister(channel)
            if timedOut.withLockedValue({ $0 }) {
                throw DockerClientError.timedOut(request.timeout)
            }
            if Task.isCancelled {
                throw CancellationError()
            }
            if await isShutDown {
                throw DockerClientError.clientShutDown
            }
            throw Self.normalize(error)
        }
    }

    private nonisolated func connect() async throws -> NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart> {
        do {
            return try await ClientBootstrap(group: eventLoopGroup)
                .connectTimeout(.seconds(10))
                .connect(unixDomainSocketPath: socketPath) { channel in
                    channel.eventLoop.makeCompletedFuture {
                        try channel.pipeline.syncOperations.addHTTPClientHandlers()
                        return try NIOAsyncChannel<HTTPClientResponsePart, HTTPClientRequestPart>(
                            wrappingChannelSynchronously: channel
                        )
                    }
                }
        } catch {
            throw DockerClientError.socketUnavailable(path: socketPath, reason: Self.describe(error))
        }
    }

    private static func write(
        _ request: DockerRequest,
        to outbound: NIOAsyncChannelOutboundWriter<HTTPClientRequestPart>
    ) async throws {
        var headers = HTTPHeaders()
        headers.add(name: "Host", value: "docker")
        headers.add(name: "User-Agent", value: "RemoteDockerApp")
        headers.add(name: "Accept", value: "application/json")
        headers.add(name: "Connection", value: "close")

        var bodyBuffer: ByteBuffer?
        if let body = request.body {
            bodyBuffer = ByteBuffer(data: body)
            headers.add(name: "Content-Type", value: request.contentType ?? "application/json")
            headers.add(name: "Content-Length", value: String(body.count))
        } else if request.method != .get, request.method != .head {
            headers.add(name: "Content-Length", value: "0")
        }

        let head = HTTPRequestHead(
            version: .http1_1,
            method: HTTPMethod(rawValue: request.method.rawValue),
            uri: request.uri,
            headers: headers
        )
        try await outbound.write(.head(head))
        if let bodyBuffer {
            try await outbound.write(.body(.byteBuffer(bodyBuffer)))
        }
        try await outbound.write(.end(nil))
    }

    private static func readHead(
        from iterator: inout NIOAsyncChannelInboundStream<HTTPClientResponsePart>.AsyncIterator
    ) async throws -> DockerResponseHead {
        while let part = try await iterator.next() {
            switch part {
            case let .head(head) where head.status.code >= 200:
                return DockerResponseHead(head)
            case .head:
                // Informational (1xx) responses precede the real one.
                continue
            case .body, .end:
                throw DockerClientError.connectionClosed
            }
        }
        throw DockerClientError.connectionClosed
    }

    private static func normalize(_ error: any Error) -> any Error {
        if error is DockerClientError || error is CancellationError {
            return error
        }
        if let channelError = error as? ChannelError {
            switch channelError {
            case .ioOnClosedChannel, .alreadyClosed, .eof, .outputClosed, .inputClosed:
                return DockerClientError.connectionClosed
            default:
                return error
            }
        }
        if let parserError = error as? HTTPParserError, parserError == .invalidEOFState {
            // The connection closed in the middle of a response.
            return DockerClientError.connectionClosed
        }
        if let ioError = error as? IOError, [ECONNRESET, EPIPE, ENOTCONN].contains(ioError.errnoCode) {
            return DockerClientError.connectionClosed
        }
        return error
    }

    private static func describe(_ error: any Error) -> String {
        if let ioError = error as? IOError {
            return String(cString: strerror(ioError.errnoCode)).lowercased()
        }
        if let channelError = error as? ChannelError, case .connectTimeout = channelError {
            return "connection timed out"
        }
        return String(describing: error)
    }
}

extension TimeAmount {
    init(_ duration: Duration) {
        let (seconds, attoseconds) = duration.components
        self = .nanoseconds(seconds * 1_000_000_000 + attoseconds / 1_000_000_000)
    }
}
