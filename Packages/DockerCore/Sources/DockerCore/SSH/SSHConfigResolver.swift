import Foundation

/// The effective connection settings OpenSSH will use for a host, after `~/.ssh/config`.
public struct ResolvedSSHHost: Sendable, Hashable {
    public let hostname: String
    public let user: String
    public let port: Int
}

/// Resolves host aliases with `ssh -G`, which prints the configuration without connecting.
public enum SSHConfigResolver {
    public static func resolve(
        _ configuration: SSHHostConfiguration,
        sshExecutable: String = SSHTunnelManager.Settings.defaultSSHExecutable
    ) async throws -> ResolvedSSHHost {
        try SSHArguments.validate(configuration)
        let output = try await ProcessRunner.run(
            executable: sshExecutable,
            arguments: ["-G"] + SSHArguments.destination(configuration)
        )
        guard output.status == 0 else {
            throw SSHTunnelError.exited(status: output.status, diagnostics: output.standardError)
        }
        return parse(output.standardOutput, fallbackHost: configuration.host)
    }

    static func parse(_ text: String, fallbackHost: String) -> ResolvedSSHHost {
        var values: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let key = parts[0].lowercased()
            if values[key] == nil {
                values[key] = String(parts[1])
            }
        }
        return ResolvedSSHHost(
            hostname: values["hostname"] ?? fallbackHost,
            user: values["user"] ?? NSUserName(),
            port: values["port"].flatMap(Int.init) ?? 22
        )
    }
}

/// Builds OpenSSH command lines from a host configuration.
enum SSHArguments {
    /// Options shared by every tunnel: never prompt (there is no terminal), fail fast when a
    /// forward cannot be set up, detect dead links, and stay independent of any multiplexing
    /// master the user's config may set up.
    static func tunnelOptions(connectTimeout: Int, hostKeyPolicy: String) -> [String] {
        [
            "-nNT",
            "-o", "BatchMode=yes",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=\(connectTimeout)",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "StrictHostKeyChecking=\(hostKeyPolicy)",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
        ]
    }

    /// `-p`/`-l` overrides and the destination, separated by `--` so a host can never be read as an option.
    static func destination(_ configuration: SSHHostConfiguration) -> [String] {
        var arguments: [String] = []
        if let port = configuration.port {
            arguments += ["-p", String(port)]
        }
        if let user = configuration.user, !user.isEmpty {
            arguments += ["-l", user]
        }
        if let identityFile = configuration.identityFile, !identityFile.isEmpty {
            arguments += ["-i", (identityFile as NSString).expandingTildeInPath]
        }
        arguments += ["--", configuration.host]
        return arguments
    }

    static func validate(_ configuration: SSHHostConfiguration) throws {
        let host = configuration.host
        guard !host.isEmpty, !host.hasPrefix("-"), !host.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw SSHTunnelError.invalidConfiguration("The SSH host “\(host)” is not a valid host name or alias.")
        }
        if let user = configuration.user, user.hasPrefix("-") || user.contains(where: \.isWhitespace) {
            throw SSHTunnelError.invalidConfiguration("The SSH user “\(user)” is not valid.")
        }
        if let port = configuration.port, !(1...65_535).contains(port) {
            throw SSHTunnelError.invalidConfiguration("The SSH port \(port) is out of range.")
        }
        if let identityFile = configuration.identityFile, !identityFile.isEmpty,
           !FileManager.default.isReadableFile(atPath: (identityFile as NSString).expandingTildeInPath) {
            throw SSHTunnelError.invalidConfiguration("The identity file \(identityFile) cannot be read.")
        }
        let socket = configuration.remoteSocketPath
        guard socket.hasPrefix("/"), !socket.contains(":"), !socket.contains(where: \.isWhitespace) else {
            throw SSHTunnelError.invalidConfiguration("The remote socket path must be an absolute path without spaces or colons.")
        }
    }
}

extension SSHHostConfiguration {
    /// Checks the fields before they reach an ssh command line.
    ///
    /// - Throws: ``SSHTunnelError/invalidConfiguration(_:)`` describing the first problem.
    public func validate() throws {
        try SSHArguments.validate(self)
    }
}
