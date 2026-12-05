import Foundation

/// Lifecycle state reported by the Docker Engine for a container.
public enum ContainerState: String, Sendable, Hashable, CaseIterable, Codable {
    case created
    case running
    case paused
    case restarting
    case removing
    case exited
    case dead
    case unknown

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ContainerState(rawValue: raw.lowercased()) ?? .unknown
    }

    public var displayName: String {
        switch self {
        case .created: "Created"
        case .running: "Running"
        case .paused: "Paused"
        case .restarting: "Restarting"
        case .removing: "Removing"
        case .exited: "Exited"
        case .dead: "Dead"
        case .unknown: "Unknown"
        }
    }

    /// Whether the container has a live process that produces resource statistics.
    public var isActive: Bool { self == .running || self == .restarting }

    /// Whether the container is stopped (never started, exited or dead).
    public var isStopped: Bool { self == .created || self == .exited || self == .dead }
}

/// Health-check status of a container, when the image or run configuration defines one.
public enum HealthStatus: String, Sendable, Hashable, Codable {
    case starting
    case healthy
    case unhealthy
    case none

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = HealthStatus(rawValue: raw.lowercased()) ?? .none
    }

    /// Parses the health suffix that older engines only expose inside the human-readable status,
    /// such as `Up 3 hours (healthy)` or `Up 5 seconds (health: starting)`.
    public init(statusText: String) {
        let lowered = statusText.lowercased()
        if lowered.contains("(unhealthy)") {
            self = .unhealthy
        } else if lowered.contains("(healthy)") {
            self = .healthy
        } else if lowered.contains("(health: starting)") {
            self = .starting
        } else {
            self = .none
        }
    }
}

/// A port binding as listed by `GET /containers/json`.
public struct PortMapping: Decodable, Sendable, Hashable {
    public let ip: String?
    public let privatePort: Int
    public let publicPort: Int?
    public let type: String

    public init(ip: String?, privatePort: Int, publicPort: Int?, type: String) {
        self.ip = ip
        self.privatePort = privatePort
        self.publicPort = publicPort
        self.type = type
    }

    enum CodingKeys: String, CodingKey {
        case ip = "IP"
        case privatePort = "PrivatePort"
        case publicPort = "PublicPort"
        case type = "Type"
    }

    /// `8080:80/tcp` for published ports, `80/tcp` for exposed-only ports.
    public var displayString: String {
        if let publicPort {
            return "\(publicPort):\(privatePort)/\(type)"
        }
        return "\(privatePort)/\(type)"
    }

    /// Whether the port is published on the host and can plausibly serve HTTP.
    public var isBrowsable: Bool { publicPort != nil && type == "tcp" }

    /// HTTPS for the conventional TLS ports, HTTP otherwise.
    public var preferredScheme: String {
        [443, 8443, 9443].contains(privatePort) || [443, 8443, 9443].contains(publicPort ?? 0) ? "https" : "http"
    }

    /// Whether the binding only listens on the host's loopback interface.
    public var isLoopbackOnly: Bool { ip == "127.0.0.1" || ip == "::1" }

    /// Collapses the duplicate IPv4 and IPv6 entries Docker reports for one published port
    /// and orders the result by public port, then private port.
    public static func deduplicated(_ ports: [PortMapping]) -> [PortMapping] {
        struct Key: Hashable { let privatePort: Int; let publicPort: Int?; let type: String }
        var seen: Set<Key> = []
        var result: [PortMapping] = []
        for port in ports {
            let key = Key(privatePort: port.privatePort, publicPort: port.publicPort, type: port.type)
            if seen.insert(key).inserted {
                result.append(port)
            }
        }
        return result.sorted {
            ($0.publicPort ?? Int.max, $0.privatePort, $0.type) < ($1.publicPort ?? Int.max, $1.privatePort, $1.type)
        }
    }
}

/// A mount as listed by `GET /containers/json`.
public struct ContainerMountSummary: Decodable, Sendable, Hashable {
    public let type: String
    public let name: String?
    public let source: String
    public let destination: String

    enum CodingKeys: String, CodingKey {
        case type = "Type"
        case name = "Name"
        case source = "Source"
        case destination = "Destination"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name)
        source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
        destination = try container.decodeIfPresent(String.self, forKey: .destination) ?? ""
    }
}

/// One entry of `GET /containers/json`.
public struct ContainerSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let names: [String]
    public let image: String
    public let imageID: String
    public let command: String
    public let created: Date
    public let ports: [PortMapping]
    public let labels: [String: String]
    public let state: ContainerState
    public let status: String
    public let health: HealthStatus
    public let mounts: [ContainerMountSummary]
    public let networkNames: [String]

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case names = "Names"
        case image = "Image"
        case imageID = "ImageID"
        case command = "Command"
        case created = "Created"
        case ports = "Ports"
        case labels = "Labels"
        case state = "State"
        case status = "Status"
        case health = "Health"
        case mounts = "Mounts"
        case networkSettings = "NetworkSettings"
    }

    private struct HealthSummary: Decodable {
        let status: HealthStatus
        enum CodingKeys: String, CodingKey { case status = "Status" }
    }

    private struct NetworkSettingsSummary: Decodable {
        let networks: [String: AnyDecodableValue]?
        enum CodingKeys: String, CodingKey { case networks = "Networks" }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        names = try container.decodeIfPresent([String].self, forKey: .names) ?? []
        image = try container.decodeIfPresent(String.self, forKey: .image) ?? ""
        imageID = try container.decodeIfPresent(String.self, forKey: .imageID) ?? ""
        command = try container.decodeIfPresent(String.self, forKey: .command) ?? ""
        let createdSeconds = try container.decodeIfPresent(Int64.self, forKey: .created) ?? 0
        created = Date(timeIntervalSince1970: TimeInterval(createdSeconds))
        ports = try container.decodeIfPresent([PortMapping].self, forKey: .ports) ?? []
        labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        state = try container.decodeIfPresent(ContainerState.self, forKey: .state) ?? .unknown
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        mounts = try container.decodeIfPresent([ContainerMountSummary].self, forKey: .mounts) ?? []
        let settings = try container.decodeIfPresent(NetworkSettingsSummary.self, forKey: .networkSettings)
        networkNames = settings?.networks.map { $0.keys.sorted() } ?? []
        // Engines with API 1.52+ report health in the list; older ones only in the status text.
        let reported = try container.decodeIfPresent(HealthSummary.self, forKey: .health)?.status ?? .none
        health = reported == .none ? HealthStatus(statusText: status) : reported
    }

    /// The primary container name without Docker's leading slash.
    public var name: String {
        let raw = names.first ?? String(id.prefix(12))
        return raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
    }

    public var shortID: String { String(id.prefix(12)) }

    public var composeProject: String? { labels[ComposeLabel.project] }
    public var composeService: String? { labels[ComposeLabel.service] }
    public var composeWorkingDirectory: String? { labels[ComposeLabel.workingDirectory] }

    /// Unique published and exposed ports in display order.
    public var uniquePorts: [PortMapping] { PortMapping.deduplicated(ports) }
}

/// Label keys Docker Compose attaches to the resources it creates.
public enum ComposeLabel {
    public static let project = "com.docker.compose.project"
    public static let service = "com.docker.compose.service"
    public static let workingDirectory = "com.docker.compose.project.working_dir"
    public static let configFiles = "com.docker.compose.project.config_files"
}

/// Decodes and discards any JSON value; used where only the keys of an object matter.
struct AnyDecodableValue: Decodable, Sendable, Hashable {
    init(from decoder: any Decoder) throws {}
}
