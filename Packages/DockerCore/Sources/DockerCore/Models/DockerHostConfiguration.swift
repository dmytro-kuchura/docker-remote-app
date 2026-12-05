import Foundation

/// How to reach a remote Docker Engine over SSH.
public struct SSHHostConfiguration: Codable, Sendable, Hashable {
    /// A host alias from `~/.ssh/config`, a hostname or an IP address.
    public var host: String
    /// Login user; nil defers to `~/.ssh/config` and the local user name.
    public var user: String?
    /// SSH port; nil defers to `~/.ssh/config` and the default of 22.
    public var port: Int?
    /// Path of the Docker Engine socket on the remote machine.
    public var remoteSocketPath: String
    /// A private key to offer in addition to the agent and `~/.ssh/config` identities.
    public var identityFile: String?

    public static let defaultRemoteSocketPath = "/var/run/docker.sock"

    public init(
        host: String,
        user: String? = nil,
        port: Int? = nil,
        remoteSocketPath: String = defaultRemoteSocketPath,
        identityFile: String? = nil
    ) {
        self.host = host
        self.user = user
        self.port = port
        self.remoteSocketPath = remoteSocketPath
        self.identityFile = identityFile
    }

    /// `user@host:port` with the parts that are set, for display.
    public var destinationDescription: String {
        var description = host
        if let user, !user.isEmpty { description = "\(user)@\(description)" }
        if let port { description += ":\(port)" }
        return description
    }
}

/// Where a Docker Engine lives.
public enum DockerConnection: Codable, Sendable, Hashable {
    /// The engine on this Mac; a nil path means the socket is discovered automatically.
    case local(socketPath: String?)
    case ssh(SSHHostConfiguration)

    public var isRemote: Bool {
        if case .ssh = self { return true }
        return false
    }
}

/// The accent color of a host's badge in the host rail.
public enum HostBadgeColor: String, Codable, Sendable, Hashable, CaseIterable {
    case blue, teal, green, yellow, orange, red, pink, purple, indigo, gray
}

/// A Docker environment the user can switch to.
public struct DockerHostConfiguration: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var name: String
    public var connection: DockerConnection
    public var badgeColor: HostBadgeColor

    public init(id: UUID = UUID(), name: String, connection: DockerConnection, badgeColor: HostBadgeColor) {
        self.id = id
        self.name = name
        self.connection = connection
        self.badgeColor = badgeColor
    }

    /// The fixed identity of the built-in local environment.
    public static let localID = UUID(uuidString: "00000000-0000-0000-0000-00000000D0C4")!

    public static let local = DockerHostConfiguration(
        id: localID,
        name: "Local Docker",
        connection: .local(socketPath: nil),
        badgeColor: .blue
    )

    public var isLocal: Bool { id == Self.localID }

    /// One or two letters for the host badge: `LC` for the local engine, otherwise the
    /// initials of the first two words of the name (`Prod EU` → `PE`, `staging` → `ST`).
    public var initials: String {
        if isLocal { return "LC" }
        let words = name
            .split { !$0.isLetter && !$0.isNumber }
            .filter { !$0.isEmpty }
        let letters: String
        switch words.count {
        case 0: letters = "?"
        case 1: letters = String(words[0].prefix(2))
        default: letters = String(words[0].prefix(1)) + String(words[1].prefix(1))
        }
        return letters.uppercased()
    }
}
