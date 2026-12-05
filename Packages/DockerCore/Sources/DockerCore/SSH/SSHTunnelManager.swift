import Foundation
import os

/// Errors raised while opening SSH tunnels.
public enum SSHTunnelError: Error, Sendable, Equatable, LocalizedError {
    case invalidConfiguration(String)
    case launchFailed(String)
    /// `ssh` exited; `diagnostics` holds its standard error.
    case exited(status: Int32, diagnostics: String)
    case timedOut(diagnostics: String)

    public var errorDescription: String? {
        switch self {
        case let .invalidConfiguration(message):
            return message
        case let .launchFailed(reason):
            return "Could not start ssh: \(reason)"
        case let .exited(status, diagnostics):
            let detail = SSHTunnelError.summarize(diagnostics)
            return detail.isEmpty ? "ssh exited with status \(status)." : detail
        case let .timedOut(diagnostics):
            let detail = SSHTunnelError.summarize(diagnostics)
            return "The SSH tunnel was not ready in time." + (detail.isEmpty ? "" : " \(detail)")
        }
    }

    /// The meaningful lines of ssh's stderr, without the banner noise.
    static func summarize(_ diagnostics: String) -> String {
        diagnostics
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("Warning: Permanently added") }
            .suffix(4)
            .joined(separator: "\n")
    }
}

/// Reported when a tunnel's ssh process exits without being closed by the app.
public struct SSHTunnelTermination: Sendable, Hashable {
    public let hostID: UUID
    public let exitStatus: Int32
    public let diagnostics: String
}

/// Process IDs and socket files of live tunnels, readable without the actor so the app can
/// clean up synchronously while it terminates.
final class SSHProcessRegistry: Sendable {
    private struct Entry: Sendable {
        let pid: Int32
        let socketPath: String?
    }

    private let entries = OSAllocatedUnfairLock(initialState: [UUID: Entry]())

    func add(token: UUID, pid: Int32, socketPath: String?) {
        entries.withLock { $0[token] = Entry(pid: pid, socketPath: socketPath) }
    }

    func remove(token: UUID) {
        _ = entries.withLock { $0.removeValue(forKey: token) }
    }

    func terminateAll() {
        let snapshot = entries.withLock { entries in
            defer { entries.removeAll() }
            return Array(entries.values)
        }
        for entry in snapshot {
            kill(entry.pid, SIGTERM)
            if let socketPath = entry.socketPath {
                unlink(socketPath)
            }
        }
    }
}

/// Runs OpenSSH processes that forward a remote Docker socket, or a remote TCP port, to this Mac.
///
/// A Docker socket tunnel is `ssh -nNT -L <local.sock>:<remote.sock> host`. It authenticates
/// with the user's own `~/.ssh/config`, keys and agent, and never prompts: hosts must be
/// reachable non-interactively. The local socket is created with mode 0600, because whoever
/// can open it controls the remote Docker Engine.
public actor SSHTunnelManager {
    public struct Settings: Sendable {
        public static let defaultSSHExecutable = "/usr/bin/ssh"

        public var sshExecutable: String
        /// Directory for local tunnel sockets. Unix socket paths are limited to 104 bytes.
        public var socketDirectory: String
        public var readinessTimeout: Duration
        public var connectTimeoutSeconds: Int
        /// OpenSSH `StrictHostKeyChecking` value. `accept-new` trusts a host on first contact
        /// and refuses changed keys; `yes` requires the key in `known_hosts` already.
        public var hostKeyPolicy: String

        public init(
            sshExecutable: String = defaultSSHExecutable,
            socketDirectory: String = "/tmp",
            readinessTimeout: Duration = .seconds(25),
            connectTimeoutSeconds: Int = 10,
            hostKeyPolicy: String = "accept-new"
        ) {
            self.sshExecutable = sshExecutable
            self.socketDirectory = socketDirectory
            self.readinessTimeout = readinessTimeout
            self.connectTimeoutSeconds = connectTimeoutSeconds
            self.hostKeyPolicy = hostKeyPolicy
        }
    }

    private final class Tunnel {
        let token = UUID()
        let hostID: UUID
        let process: Process
        let output: OutputCollector
        let socketPath: String?
        let localPort: Int?
        let onTermination: (@Sendable (SSHTunnelTermination) -> Void)?
        /// Set once the forward is listening. Exits before that are reported by the open call
        /// itself, not as a termination of an established tunnel.
        var isEstablished = false

        init(
            hostID: UUID,
            process: Process,
            output: OutputCollector,
            socketPath: String?,
            localPort: Int?,
            onTermination: (@Sendable (SSHTunnelTermination) -> Void)?
        ) {
            self.hostID = hostID
            self.process = process
            self.output = output
            self.socketPath = socketPath
            self.localPort = localPort
            self.onTermination = onTermination
        }
    }

    private struct PortForwardKey: Hashable {
        let hostID: UUID
        let remoteHost: String
        let remotePort: Int
    }

    public let settings: Settings
    private var socketTunnels: [UUID: Tunnel] = [:]
    private var portForwards: [PortForwardKey: Tunnel] = [:]
    /// The stderr of each host's most recent socket tunnel, kept after it exits.
    private var lastDiagnostics: [UUID: OutputCollector] = [:]
    private nonisolated let registry = SSHProcessRegistry()

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// `/tmp/docker-monitor-<host-id>.sock`.
    public nonisolated func localSocketPath(for hostID: UUID) -> String {
        "\(settings.socketDirectory)/docker-monitor-\(hostID.uuidString.lowercased()).sock"
    }

    // MARK: - Docker socket tunnels

    /// Starts forwarding `configuration.remoteSocketPath` to a local socket and returns its path
    /// once ssh is listening. An existing tunnel for the host is replaced.
    ///
    /// - Parameter onTermination: called if ssh exits later without ``closeSocketTunnel(hostID:)``.
    public func openSocketTunnel(
        hostID: UUID,
        configuration: SSHHostConfiguration,
        onTermination: @escaping @Sendable (SSHTunnelTermination) -> Void
    ) async throws -> String {
        try SSHArguments.validate(configuration)
        closeSocketTunnel(hostID: hostID)

        let socketPath = localSocketPath(for: hostID)
        // Remove a socket left behind by a crash, so its presence can signal readiness.
        unlink(socketPath)

        let arguments = SSHArguments.tunnelOptions(
            connectTimeout: settings.connectTimeoutSeconds,
            hostKeyPolicy: settings.hostKeyPolicy
        ) + [
            "-o", "StreamLocalBindUnlink=yes",
            "-o", "StreamLocalBindMask=0177",
            "-L", "\(socketPath):\(configuration.remoteSocketPath)",
        ] + SSHArguments.destination(configuration)

        let tunnel = try launch(
            hostID: hostID,
            arguments: arguments,
            socketPath: socketPath,
            localPort: nil,
            onTermination: onTermination
        )
        socketTunnels[hostID] = tunnel
        lastDiagnostics[hostID] = tunnel.output

        do {
            try await waitUntilReady(tunnel) { DockerSocketLocator.isSocket(socketPath) }
            tunnel.isEstablished = true
        } catch {
            if socketTunnels[hostID] === tunnel {
                socketTunnels[hostID] = nil
            }
            stop(tunnel)
            throw error
        }
        return socketPath
    }

    /// Stops the host's Docker socket tunnel, if any, without reporting a termination.
    public func closeSocketTunnel(hostID: UUID) {
        if let tunnel = socketTunnels.removeValue(forKey: hostID) {
            stop(tunnel)
        }
    }

    /// The recent stderr of the host's socket tunnel, useful when the Engine is unreachable
    /// through a running tunnel (for example, permission denied on the remote socket).
    public func diagnostics(hostID: UUID) -> String {
        SSHTunnelError.summarize(lastDiagnostics[hostID]?.text ?? "")
    }

    // MARK: - TCP port forwards

    /// Forwards `remoteHost:remotePort`, as seen from the SSH server, to a free loopback port and
    /// returns that port. Forwards are reused while their ssh process runs.
    public func forwardPort(
        hostID: UUID,
        configuration: SSHHostConfiguration,
        remoteHost: String = "127.0.0.1",
        remotePort: Int
    ) async throws -> Int {
        try SSHArguments.validate(configuration)
        let key = PortForwardKey(hostID: hostID, remoteHost: remoteHost, remotePort: remotePort)
        if let existing = portForwards[key], existing.process.isRunning, let port = existing.localPort {
            return port
        }
        guard (1...65_535).contains(remotePort), !remoteHost.contains(where: { $0.isWhitespace || $0 == "/" }) else {
            throw SSHTunnelError.invalidConfiguration("Cannot forward \(remoteHost):\(remotePort).")
        }

        let localPort = try SocketProbe.freeLoopbackPort()
        let target = remoteHost.contains(":") ? "[\(remoteHost)]" : remoteHost
        let arguments = SSHArguments.tunnelOptions(
            connectTimeout: settings.connectTimeoutSeconds,
            hostKeyPolicy: settings.hostKeyPolicy
        ) + [
            "-L", "127.0.0.1:\(localPort):\(target):\(remotePort)",
        ] + SSHArguments.destination(configuration)

        let tunnel = try launch(hostID: hostID, arguments: arguments, socketPath: nil, localPort: localPort, onTermination: nil)
        portForwards[key] = tunnel
        do {
            try await waitUntilReady(tunnel) { SocketProbe.acceptsConnections(onLoopbackPort: localPort) }
        } catch {
            if portForwards[key] === tunnel {
                portForwards[key] = nil
            }
            stop(tunnel)
            throw error
        }
        return localPort
    }

    // MARK: - Teardown

    /// Stops every tunnel and port forward that belongs to the host.
    public func closeAll(hostID: UUID) {
        closeSocketTunnel(hostID: hostID)
        for (key, tunnel) in portForwards where key.hostID == hostID {
            portForwards[key] = nil
            stop(tunnel)
        }
    }

    /// Stops every tunnel and port forward.
    public func closeAll() {
        for tunnel in socketTunnels.values {
            stop(tunnel)
        }
        for tunnel in portForwards.values {
            stop(tunnel)
        }
        socketTunnels.removeAll()
        portForwards.removeAll()
    }

    /// Sends SIGTERM to every ssh process and removes the local sockets, without suspending.
    /// Call it from `applicationWillTerminate`, where there is no time for async work.
    public nonisolated func terminateAllSynchronously() {
        registry.terminateAll()
    }

    // MARK: - Process management

    private func launch(
        hostID: UUID,
        arguments: [String],
        socketPath: String?,
        localPort: Int?,
        onTermination: (@Sendable (SSHTunnelTermination) -> Void)?
    ) throws -> Tunnel {
        guard FileManager.default.isExecutableFile(atPath: settings.sshExecutable) else {
            throw SSHTunnelError.launchFailed("\(settings.sshExecutable) is not an executable file.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: settings.sshExecutable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let errorPipe = Pipe()
        process.standardError = errorPipe
        let output = OutputCollector()
        output.attach(to: errorPipe)

        let tunnel = Tunnel(
            hostID: hostID,
            process: process,
            output: output,
            socketPath: socketPath,
            localPort: localPort,
            onTermination: onTermination
        )
        let token = tunnel.token
        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            Task { await self?.handleExit(token: token, status: status) }
        }

        do {
            try process.run()
        } catch {
            throw SSHTunnelError.launchFailed(error.localizedDescription)
        }
        registry.add(token: token, pid: process.processIdentifier, socketPath: socketPath)
        return tunnel
    }

    private func waitUntilReady(_ tunnel: Tunnel, isReady: @Sendable () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: settings.readinessTimeout)
        while clock.now < deadline {
            try Task.checkCancellation()
            if isReady() {
                return
            }
            if !tunnel.process.isRunning {
                // Give the stderr reader a moment to deliver ssh's last words.
                try await Task.sleep(for: .milliseconds(100))
                throw SSHTunnelError.exited(status: tunnel.process.terminationStatus, diagnostics: tunnel.output.text)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        throw SSHTunnelError.timedOut(diagnostics: tunnel.output.text)
    }

    private func stop(_ tunnel: Tunnel) {
        registry.remove(token: tunnel.token)
        if tunnel.process.isRunning {
            tunnel.process.terminate()
        }
        if let socketPath = tunnel.socketPath {
            unlink(socketPath)
        }
    }

    private func handleExit(token: UUID, status: Int32) {
        registry.remove(token: token)
        if let (hostID, tunnel) = socketTunnels.first(where: { $0.value.token == token }) {
            if let socketPath = tunnel.socketPath {
                unlink(socketPath)
            }
            // While the tunnel is still starting, openSocketTunnel sees the exit and throws.
            guard tunnel.isEstablished else { return }
            socketTunnels[hostID] = nil
            tunnel.onTermination?(SSHTunnelTermination(hostID: hostID, exitStatus: status, diagnostics: tunnel.output.text))
        }
        if let key = portForwards.first(where: { $0.value.token == token })?.key {
            portForwards[key] = nil
        }
    }
}
