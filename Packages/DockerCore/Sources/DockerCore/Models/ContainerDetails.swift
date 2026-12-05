import Foundation

/// The result of `GET /containers/{id}/json`, reduced to what the app presents.
public struct ContainerDetails: Decodable, Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let created: Date?
    public let path: String
    public let args: [String]
    public let imageID: String
    public let restartCount: Int
    public let platform: String
    public let state: StateInfo
    public let config: Config
    public let hostConfig: HostConfig
    public let mounts: [Mount]
    public let networks: [String: NetworkEndpoint]

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case created = "Created"
        case path = "Path"
        case args = "Args"
        case imageID = "Image"
        case restartCount = "RestartCount"
        case platform = "Platform"
        case state = "State"
        case config = "Config"
        case hostConfig = "HostConfig"
        case mounts = "Mounts"
        case networkSettings = "NetworkSettings"
    }

    private struct NetworkSettings: Decodable {
        let networks: [String: NetworkEndpoint]?
        enum CodingKeys: String, CodingKey { case networks = "Networks" }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        let rawName = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        name = rawName.hasPrefix("/") ? String(rawName.dropFirst()) : rawName
        created = DockerDate.parse(try container.decodeIfPresent(String.self, forKey: .created))
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        args = try container.decodeIfPresent([String].self, forKey: .args) ?? []
        imageID = try container.decodeIfPresent(String.self, forKey: .imageID) ?? ""
        restartCount = try container.decodeIfPresent(Int.self, forKey: .restartCount) ?? 0
        platform = try container.decodeIfPresent(String.self, forKey: .platform) ?? ""
        state = try container.decode(StateInfo.self, forKey: .state)
        config = try container.decode(Config.self, forKey: .config)
        hostConfig = try container.decode(HostConfig.self, forKey: .hostConfig)
        mounts = try container.decodeIfPresent([Mount].self, forKey: .mounts) ?? []
        networks = try container.decodeIfPresent(NetworkSettings.self, forKey: .networkSettings)?.networks ?? [:]
    }

    /// The command line the container's main process was started with.
    public var commandLine: String {
        ([path] + args).filter { !$0.isEmpty }.map(ShellQuoting.quote).joined(separator: " ")
    }

    public struct StateInfo: Decodable, Sendable, Hashable {
        public let status: ContainerState
        public let running: Bool
        public let paused: Bool
        public let restarting: Bool
        public let oomKilled: Bool
        public let pid: Int
        public let exitCode: Int
        public let error: String
        public let startedAt: Date?
        public let finishedAt: Date?
        public let health: Health?

        enum CodingKeys: String, CodingKey {
            case status = "Status"
            case running = "Running"
            case paused = "Paused"
            case restarting = "Restarting"
            case oomKilled = "OOMKilled"
            case pid = "Pid"
            case exitCode = "ExitCode"
            case error = "Error"
            case startedAt = "StartedAt"
            case finishedAt = "FinishedAt"
            case health = "Health"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decodeIfPresent(ContainerState.self, forKey: .status) ?? .unknown
            running = try container.decodeIfPresent(Bool.self, forKey: .running) ?? false
            paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
            restarting = try container.decodeIfPresent(Bool.self, forKey: .restarting) ?? false
            oomKilled = try container.decodeIfPresent(Bool.self, forKey: .oomKilled) ?? false
            pid = try container.decodeIfPresent(Int.self, forKey: .pid) ?? 0
            exitCode = try container.decodeIfPresent(Int.self, forKey: .exitCode) ?? 0
            error = try container.decodeIfPresent(String.self, forKey: .error) ?? ""
            startedAt = DockerDate.parse(try container.decodeIfPresent(String.self, forKey: .startedAt))
            finishedAt = DockerDate.parse(try container.decodeIfPresent(String.self, forKey: .finishedAt))
            health = try container.decodeIfPresent(Health.self, forKey: .health)
        }
    }

    public struct Health: Decodable, Sendable, Hashable {
        public let status: HealthStatus
        public let failingStreak: Int
        public let log: [HealthCheckResult]

        enum CodingKeys: String, CodingKey {
            case status = "Status"
            case failingStreak = "FailingStreak"
            case log = "Log"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            status = try container.decodeIfPresent(HealthStatus.self, forKey: .status) ?? .none
            failingStreak = try container.decodeIfPresent(Int.self, forKey: .failingStreak) ?? 0
            log = try container.decodeIfPresent([HealthCheckResult].self, forKey: .log) ?? []
        }
    }

    public struct HealthCheckResult: Decodable, Sendable, Hashable {
        public let start: Date?
        public let exitCode: Int
        public let output: String

        enum CodingKeys: String, CodingKey {
            case start = "Start"
            case exitCode = "ExitCode"
            case output = "Output"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            start = DockerDate.parse(try container.decodeIfPresent(String.self, forKey: .start))
            exitCode = try container.decodeIfPresent(Int.self, forKey: .exitCode) ?? 0
            output = try container.decodeIfPresent(String.self, forKey: .output) ?? ""
        }
    }

    public struct Config: Decodable, Sendable, Hashable {
        public let hostname: String
        public let user: String
        public let image: String
        public let workingDirectory: String
        public let environment: [String]
        public let command: [String]
        public let entrypoint: [String]
        public let labels: [String: String]
        public let tty: Bool

        enum CodingKeys: String, CodingKey {
            case hostname = "Hostname"
            case user = "User"
            case image = "Image"
            case workingDirectory = "WorkingDir"
            case environment = "Env"
            case command = "Cmd"
            case entrypoint = "Entrypoint"
            case labels = "Labels"
            case tty = "Tty"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hostname = try container.decodeIfPresent(String.self, forKey: .hostname) ?? ""
            user = try container.decodeIfPresent(String.self, forKey: .user) ?? ""
            image = try container.decodeIfPresent(String.self, forKey: .image) ?? ""
            workingDirectory = try container.decodeIfPresent(String.self, forKey: .workingDirectory) ?? ""
            environment = try container.decodeIfPresent([String].self, forKey: .environment) ?? []
            command = try Self.decodeStringList(container, forKey: .command)
            entrypoint = try Self.decodeStringList(container, forKey: .entrypoint)
            labels = try container.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
            tty = try container.decodeIfPresent(Bool.self, forKey: .tty) ?? false
        }

        /// `Cmd` and `Entrypoint` are arrays, but very old engines may report a bare string.
        private static func decodeStringList(
            _ container: KeyedDecodingContainer<CodingKeys>,
            forKey key: CodingKeys
        ) throws -> [String] {
            if let list = try? container.decodeIfPresent([String].self, forKey: key) {
                return list
            }
            if let single = try? container.decodeIfPresent(String.self, forKey: key) {
                return [single]
            }
            return []
        }

        /// Environment variables split into name and value at the first `=`.
        public var environmentPairs: [(name: String, value: String)] {
            environment.map { entry in
                guard let separator = entry.firstIndex(of: "=") else { return (entry, "") }
                return (String(entry[..<separator]), String(entry[entry.index(after: separator)...]))
            }
        }
    }

    public struct HostConfig: Decodable, Sendable, Hashable {
        /// Memory limit in bytes; 0 means unlimited.
        public let memory: Int64
        /// CPU quota in units of 1e-9 CPUs; 0 means unlimited.
        public let nanoCPUs: Int64
        public let cpuQuota: Int64
        public let cpuPeriod: Int64
        public let restartPolicy: RestartPolicy
        public let networkMode: String
        public let privileged: Bool

        enum CodingKeys: String, CodingKey {
            case memory = "Memory"
            case nanoCPUs = "NanoCpus"
            case cpuQuota = "CpuQuota"
            case cpuPeriod = "CpuPeriod"
            case restartPolicy = "RestartPolicy"
            case networkMode = "NetworkMode"
            case privileged = "Privileged"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            memory = try container.decodeIfPresent(Int64.self, forKey: .memory) ?? 0
            nanoCPUs = try container.decodeIfPresent(Int64.self, forKey: .nanoCPUs) ?? 0
            cpuQuota = try container.decodeIfPresent(Int64.self, forKey: .cpuQuota) ?? 0
            cpuPeriod = try container.decodeIfPresent(Int64.self, forKey: .cpuPeriod) ?? 0
            restartPolicy = try container.decodeIfPresent(RestartPolicy.self, forKey: .restartPolicy)
                ?? RestartPolicy(name: "no", maximumRetryCount: 0)
            networkMode = try container.decodeIfPresent(String.self, forKey: .networkMode) ?? ""
            privileged = try container.decodeIfPresent(Bool.self, forKey: .privileged) ?? false
        }

        /// The CPU limit in cores, from `--cpus` or a CFS quota, or nil when unlimited.
        public var cpuLimitCores: Double? {
            if nanoCPUs > 0 { return Double(nanoCPUs) / 1_000_000_000 }
            if cpuQuota > 0, cpuPeriod > 0 { return Double(cpuQuota) / Double(cpuPeriod) }
            return nil
        }
    }

    public struct RestartPolicy: Decodable, Sendable, Hashable {
        public let name: String
        public let maximumRetryCount: Int

        public init(name: String, maximumRetryCount: Int) {
            self.name = name
            self.maximumRetryCount = maximumRetryCount
        }

        enum CodingKeys: String, CodingKey {
            case name = "Name"
            case maximumRetryCount = "MaximumRetryCount"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decodeIfPresent(String.self, forKey: .name) ?? "no"
            maximumRetryCount = try container.decodeIfPresent(Int.self, forKey: .maximumRetryCount) ?? 0
        }

        public var displayString: String {
            switch name {
            case "", "no": "no"
            case "on-failure" where maximumRetryCount > 0: "on-failure:\(maximumRetryCount)"
            default: name
            }
        }
    }

    public struct Mount: Decodable, Sendable, Hashable {
        public let type: String
        public let name: String?
        public let source: String
        public let destination: String
        public let mode: String
        public let readWrite: Bool

        enum CodingKeys: String, CodingKey {
            case type = "Type"
            case name = "Name"
            case source = "Source"
            case destination = "Destination"
            case mode = "Mode"
            case readWrite = "RW"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
            name = try container.decodeIfPresent(String.self, forKey: .name)
            source = try container.decodeIfPresent(String.self, forKey: .source) ?? ""
            destination = try container.decodeIfPresent(String.self, forKey: .destination) ?? ""
            mode = try container.decodeIfPresent(String.self, forKey: .mode) ?? ""
            readWrite = try container.decodeIfPresent(Bool.self, forKey: .readWrite) ?? true
        }
    }

    public struct NetworkEndpoint: Decodable, Sendable, Hashable {
        public let ipAddress: String
        public let prefixLength: Int
        public let gateway: String
        public let macAddress: String
        public let globalIPv6Address: String
        public let aliases: [String]

        enum CodingKeys: String, CodingKey {
            case ipAddress = "IPAddress"
            case prefixLength = "IPPrefixLen"
            case gateway = "Gateway"
            case macAddress = "MacAddress"
            case globalIPv6Address = "GlobalIPv6Address"
            case aliases = "Aliases"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            ipAddress = try container.decodeIfPresent(String.self, forKey: .ipAddress) ?? ""
            prefixLength = try container.decodeIfPresent(Int.self, forKey: .prefixLength) ?? 0
            gateway = try container.decodeIfPresent(String.self, forKey: .gateway) ?? ""
            macAddress = try container.decodeIfPresent(String.self, forKey: .macAddress) ?? ""
            globalIPv6Address = try container.decodeIfPresent(String.self, forKey: .globalIPv6Address) ?? ""
            aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
        }

        /// `172.18.0.4/16`, or an empty string when the container has no address on this network.
        public var cidr: String {
            guard !ipAddress.isEmpty else { return "" }
            return prefixLength > 0 ? "\(ipAddress)/\(prefixLength)" : ipAddress
        }
    }
}

/// Quotes command arguments the way a POSIX shell would need them, for display only.
public enum ShellQuoting {
    public static func quote(_ argument: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=@%+,"))
        if !argument.isEmpty, argument.unicodeScalars.allSatisfy(safe.contains) {
            return argument
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
