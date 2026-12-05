import Foundation

/// The subset of `GET /info` the app uses for host capacity and the overview.
public struct SystemInfo: Decodable, Sendable, Hashable {
    public let id: String
    public let name: String
    public let cpuCount: Int
    public let memoryTotal: UInt64
    public let serverVersion: String
    public let operatingSystem: String
    public let osType: String
    public let architecture: String
    public let kernelVersion: String
    public let containers: Int
    public let containersRunning: Int
    public let containersPaused: Int
    public let containersStopped: Int
    public let images: Int
    public let storageDriver: String
    public let rootDirectory: String

    enum CodingKeys: String, CodingKey {
        case id = "ID"
        case name = "Name"
        case cpuCount = "NCPU"
        case memoryTotal = "MemTotal"
        case serverVersion = "ServerVersion"
        case operatingSystem = "OperatingSystem"
        case osType = "OSType"
        case architecture = "Architecture"
        case kernelVersion = "KernelVersion"
        case containers = "Containers"
        case containersRunning = "ContainersRunning"
        case containersPaused = "ContainersPaused"
        case containersStopped = "ContainersStopped"
        case images = "Images"
        case storageDriver = "Driver"
        case rootDirectory = "DockerRootDir"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        cpuCount = try container.decodeIfPresent(Int.self, forKey: .cpuCount) ?? 0
        memoryTotal = try container.decodeIfPresent(UInt64.self, forKey: .memoryTotal) ?? 0
        serverVersion = try container.decodeIfPresent(String.self, forKey: .serverVersion) ?? ""
        operatingSystem = try container.decodeIfPresent(String.self, forKey: .operatingSystem) ?? ""
        osType = try container.decodeIfPresent(String.self, forKey: .osType) ?? ""
        architecture = try container.decodeIfPresent(String.self, forKey: .architecture) ?? ""
        kernelVersion = try container.decodeIfPresent(String.self, forKey: .kernelVersion) ?? ""
        containers = try container.decodeIfPresent(Int.self, forKey: .containers) ?? 0
        containersRunning = try container.decodeIfPresent(Int.self, forKey: .containersRunning) ?? 0
        containersPaused = try container.decodeIfPresent(Int.self, forKey: .containersPaused) ?? 0
        containersStopped = try container.decodeIfPresent(Int.self, forKey: .containersStopped) ?? 0
        images = try container.decodeIfPresent(Int.self, forKey: .images) ?? 0
        storageDriver = try container.decodeIfPresent(String.self, forKey: .storageDriver) ?? ""
        rootDirectory = try container.decodeIfPresent(String.self, forKey: .rootDirectory) ?? ""
    }
}

/// One entry of `GET /images/json`.
public struct ImageSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let repoTags: [String]
    public let repoDigests: [String]
    public let created: Date
    public let size: UInt64
    /// Number of containers using the image, or nil when the engine did not compute it.
    public let containers: Int?
    public let labels: [String: String]

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case repoTags = "RepoTags"
        case repoDigests = "RepoDigests"
        case created = "Created"
        case size = "Size"
        case containers = "Containers"
        case labels = "Labels"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        repoTags = (try container.decodeIfPresent([String].self, forKey: .repoTags) ?? [])
            .filter { $0 != "<none>:<none>" }
        repoDigests = try container.decodeIfPresent([String].self, forKey: .repoDigests) ?? []
        created = Date(timeIntervalSince1970: TimeInterval(try container.decodeIfPresent(Int64.self, forKey: .created) ?? 0))
        size = UInt64(max(0, try container.decodeIfPresent(Int64.self, forKey: .size) ?? 0))
        let count = try container.decodeIfPresent(Int.self, forKey: .containers) ?? -1
        containers = count >= 0 ? count : nil
        labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
    }

    /// The image ID without its digest algorithm prefix, truncated like the CLI does.
    public var shortID: String {
        let digest = id.split(separator: ":").last.map(String.init) ?? id
        return String(digest.prefix(12))
    }

    /// The first tag split into repository and tag, or `<none>` for dangling images.
    public var primaryReference: (repository: String, tag: String) {
        guard let reference = repoTags.first else {
            let repository = repoDigests.first?.split(separator: "@").first.map(String.init) ?? "<none>"
            return (repository, "<none>")
        }
        // The tag follows the last colon that comes after the last slash (registries may have ports).
        let lastSlash = reference.lastIndex(of: "/") ?? reference.startIndex
        if let colon = reference[lastSlash...].lastIndex(of: ":") {
            return (String(reference[..<colon]), String(reference[reference.index(after: colon)...]))
        }
        return (reference, "latest")
    }
}

/// One entry of `GET /volumes`.
public struct VolumeSummary: Decodable, Sendable, Hashable, Identifiable {
    public let name: String
    public let driver: String
    public let mountpoint: String
    public let scope: String
    public let createdAt: Date?
    public let labels: [String: String]

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case driver = "Driver"
        case mountpoint = "Mountpoint"
        case scope = "Scope"
        case createdAt = "CreatedAt"
        case labels = "Labels"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        driver = try container.decodeIfPresent(String.self, forKey: .driver) ?? ""
        mountpoint = try container.decodeIfPresent(String.self, forKey: .mountpoint) ?? ""
        scope = try container.decodeIfPresent(String.self, forKey: .scope) ?? ""
        createdAt = DockerDate.parse(try container.decodeIfPresent(String.self, forKey: .createdAt))
        labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
    }

    public var composeProject: String? { labels[ComposeLabel.project] }
}

struct VolumeListResponse: Decodable, Sendable {
    let volumes: [VolumeSummary]

    enum CodingKeys: String, CodingKey { case volumes = "Volumes" }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        volumes = try container.decodeIfPresent([VolumeSummary].self, forKey: .volumes) ?? []
    }
}

/// One entry of `GET /networks`.
public struct NetworkSummary: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let driver: String
    public let scope: String
    public let created: Date?
    public let isInternal: Bool
    public let isAttachable: Bool
    public let enableIPv6: Bool
    public let subnets: [Subnet]
    public let labels: [String: String]

    public struct Subnet: Decodable, Sendable, Hashable {
        public let subnet: String?
        public let gateway: String?
        enum CodingKeys: String, CodingKey {
            case subnet = "Subnet"
            case gateway = "Gateway"
        }
    }

    private struct IPAM: Decodable {
        let config: [Subnet]?
        enum CodingKeys: String, CodingKey { case config = "Config" }
    }

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case driver = "Driver"
        case scope = "Scope"
        case created = "Created"
        case isInternal = "Internal"
        case isAttachable = "Attachable"
        case enableIPv6 = "EnableIPv6"
        case ipam = "IPAM"
        case labels = "Labels"
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        driver = try container.decodeIfPresent(String.self, forKey: .driver) ?? ""
        scope = try container.decodeIfPresent(String.self, forKey: .scope) ?? ""
        created = DockerDate.parse(try container.decodeIfPresent(String.self, forKey: .created))
        isInternal = try container.decodeIfPresent(Bool.self, forKey: .isInternal) ?? false
        isAttachable = try container.decodeIfPresent(Bool.self, forKey: .isAttachable) ?? false
        enableIPv6 = try container.decodeIfPresent(Bool.self, forKey: .enableIPv6) ?? false
        subnets = try container.decodeIfPresent(IPAM.self, forKey: .ipam)?.config ?? []
        labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
    }

    public var shortID: String { String(id.prefix(12)) }

    /// The networks every engine creates; they cannot be removed.
    public var isPredefined: Bool { ["bridge", "host", "none"].contains(name) }
}

/// Parses the RFC 3339 timestamps the Engine API emits, which carry nanosecond precision
/// that `ISO8601DateFormatter` rejects. Docker's zero time (`0001-01-01T00:00:00Z`) maps to nil.
public enum DockerDate {
    public static func parse(_ string: String?) -> Date? {
        guard let string, !string.isEmpty, !string.hasPrefix("0001-01-01") else { return nil }
        let normalized = trimFractionalSeconds(string)
        return fractionalFormatter.date(from: normalized) ?? wholeSecondFormatter.date(from: normalized)
    }

    // ISO8601DateFormatter is documented as thread-safe once configured; these are never mutated.
    nonisolated(unsafe) private static let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    nonisolated(unsafe) private static let wholeSecondFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// Cuts the fractional seconds down to milliseconds: `...:05.123456789Z` becomes `...:05.123Z`.
    static func trimFractionalSeconds(_ string: String) -> String {
        guard let dot = string.firstIndex(of: ".") else { return string }
        let fractionStart = string.index(after: dot)
        let fractionEnd = string[fractionStart...].firstIndex { !$0.isNumber } ?? string.endIndex
        let digits = string[fractionStart..<fractionEnd]
        guard digits.count > 3 else { return string }
        return String(string[..<fractionStart]) + digits.prefix(3) + string[fractionEnd...]
    }
}
