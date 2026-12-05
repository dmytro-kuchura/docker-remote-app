import Foundation
import NIOCore

/// The output stream a log line was written to.
public enum LogStreamKind: UInt8, Sendable, Hashable {
    case stdin = 0
    case stdout = 1
    case stderr = 2
}

/// One line of container output.
public struct DockerLogLine: Sendable, Hashable {
    public let stream: LogStreamKind
    /// The Engine's timestamp, present when logs were requested with `timestamps=true`.
    public let timestamp: Date?
    public let text: String

    public init(stream: LogStreamKind, timestamp: Date?, text: String) {
        self.stream = stream
        self.timestamp = timestamp
        self.text = text
    }
}

/// One frame of a multiplexed log stream.
public struct DockerLogFrame: Sendable, Hashable {
    public let stream: LogStreamKind
    public let payload: ByteBuffer
}

/// Splits the Engine's multiplexed stdout/stderr stream into frames.
///
/// Containers without a TTY send logs as frames with an 8-byte header:
/// `[stream, 0, 0, 0, size (UInt32, big endian)]` followed by `size` bytes of payload.
public struct DockerLogFrameDecoder: NIOSingleStepByteToMessageDecoder {
    public typealias InboundOut = DockerLogFrame

    public init() {}

    public mutating func decode(buffer: inout ByteBuffer) throws -> DockerLogFrame? {
        let start = buffer.readerIndex
        guard
            buffer.readableBytes >= 8,
            let streamByte = buffer.getInteger(at: start, as: UInt8.self),
            let size = buffer.getInteger(at: start + 4, endianness: .big, as: UInt32.self),
            buffer.readableBytes >= 8 + Int(size)
        else { return nil }

        buffer.moveReaderIndex(forwardBy: 8)
        guard let payload = buffer.readSlice(length: Int(size)) else { return nil }
        return DockerLogFrame(stream: LogStreamKind(rawValue: streamByte) ?? .stdout, payload: payload)
    }

    public mutating func decodeLast(buffer: inout ByteBuffer, seenEOF: Bool) throws -> DockerLogFrame? {
        try decode(buffer: &buffer)
    }
}

/// Reassembles lines from log payloads, which may split or join lines arbitrarily.
///
/// Partial lines are kept per stream, so interleaved stdout and stderr frames never mix.
public struct LogLineAssembler: Sendable {
    public let parsesTimestamps: Bool
    private var pending: [LogStreamKind: [UInt8]] = [:]

    public init(parsesTimestamps: Bool) {
        self.parsesTimestamps = parsesTimestamps
    }

    /// Appends output and returns every line it completes.
    public mutating func append(_ payload: ByteBuffer, stream: LogStreamKind) -> [DockerLogLine] {
        var lines: [DockerLogLine] = []
        var buffer = pending[stream] ?? []
        for byte in payload.readableBytesView {
            if byte == UInt8(ascii: "\n") {
                lines.append(makeLine(buffer, stream: stream))
                buffer.removeAll(keepingCapacity: true)
            } else {
                buffer.append(byte)
            }
        }
        pending[stream] = buffer
        return lines
    }

    /// Returns the unterminated text left at the end of the stream.
    public mutating func flush() -> [DockerLogLine] {
        let lines = [LogStreamKind.stdout, .stderr, .stdin].compactMap { stream -> DockerLogLine? in
            guard let buffer = pending[stream], !buffer.isEmpty else { return nil }
            return makeLine(buffer, stream: stream)
        }
        pending.removeAll()
        return lines
    }

    private func makeLine(_ bytes: [UInt8], stream: LogStreamKind) -> DockerLogLine {
        var text = String(decoding: bytes, as: UTF8.self)
        if text.hasSuffix("\r") {
            text.removeLast()
        }
        guard parsesTimestamps, let space = text.firstIndex(of: " ") else {
            return DockerLogLine(stream: stream, timestamp: nil, text: text)
        }
        // With `timestamps=true` each line starts with an RFC 3339 timestamp and a space.
        if let timestamp = DockerDate.parse(String(text[..<space])) {
            return DockerLogLine(stream: stream, timestamp: timestamp, text: String(text[text.index(after: space)...]))
        }
        return DockerLogLine(stream: stream, timestamp: nil, text: text)
    }
}
