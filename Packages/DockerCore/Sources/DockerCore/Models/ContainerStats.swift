import Foundation

/// One frame of `GET /containers/{id}/stats`.
///
/// Field names follow the Engine API's snake_case JSON. Values that are missing on the first
/// streamed frame (such as `precpu_stats.system_cpu_usage`) are optional.
public struct ContainerStats: Decodable, Sendable, Hashable {
    public let read: Date?
    public let cpuStats: CPUStats
    public let preCPUStats: CPUStats
    public let memoryStats: MemoryStats
    public let networks: [String: NetworkStats]
    public let blockIO: BlockIOStats
    public let pids: Int?

    enum CodingKeys: String, CodingKey {
        case read
        case cpuStats = "cpu_stats"
        case preCPUStats = "precpu_stats"
        case memoryStats = "memory_stats"
        case networks
        case blockIO = "blkio_stats"
        case pidsStats = "pids_stats"
    }

    private struct PidsStats: Decodable {
        let current: Int?
    }

    public init(
        read: Date? = nil,
        cpuStats: CPUStats,
        preCPUStats: CPUStats,
        memoryStats: MemoryStats,
        networks: [String: NetworkStats] = [:],
        blockIO: BlockIOStats = BlockIOStats(entries: []),
        pids: Int? = nil
    ) {
        self.read = read
        self.cpuStats = cpuStats
        self.preCPUStats = preCPUStats
        self.memoryStats = memoryStats
        self.networks = networks
        self.blockIO = blockIO
        self.pids = pids
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        read = DockerDate.parse(try container.decodeIfPresent(String.self, forKey: .read))
        cpuStats = try container.decodeIfPresent(CPUStats.self, forKey: .cpuStats) ?? .empty
        preCPUStats = try container.decodeIfPresent(CPUStats.self, forKey: .preCPUStats) ?? .empty
        memoryStats = try container.decodeIfPresent(MemoryStats.self, forKey: .memoryStats) ?? .empty
        networks = try container.decodeIfPresent([String: NetworkStats].self, forKey: .networks) ?? [:]
        blockIO = try container.decodeIfPresent(BlockIOStats.self, forKey: .blockIO) ?? BlockIOStats(entries: [])
        pids = try container.decodeIfPresent(PidsStats.self, forKey: .pidsStats)?.current
    }

    public struct CPUStats: Decodable, Sendable, Hashable {
        public let totalUsage: UInt64
        public let perCPUUsage: [UInt64]
        public let systemCPUUsage: UInt64?
        public let onlineCPUs: Int?

        public static let empty = CPUStats(totalUsage: 0, perCPUUsage: [], systemCPUUsage: nil, onlineCPUs: nil)

        public init(totalUsage: UInt64, perCPUUsage: [UInt64], systemCPUUsage: UInt64?, onlineCPUs: Int?) {
            self.totalUsage = totalUsage
            self.perCPUUsage = perCPUUsage
            self.systemCPUUsage = systemCPUUsage
            self.onlineCPUs = onlineCPUs
        }

        enum CodingKeys: String, CodingKey {
            case cpuUsage = "cpu_usage"
            case systemCPUUsage = "system_cpu_usage"
            case onlineCPUs = "online_cpus"
        }

        private struct CPUUsage: Decodable {
            let totalUsage: UInt64?
            let perCPUUsage: [UInt64]?
            enum CodingKeys: String, CodingKey {
                case totalUsage = "total_usage"
                case perCPUUsage = "percpu_usage"
            }
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let usage = try container.decodeIfPresent(CPUUsage.self, forKey: .cpuUsage)
            totalUsage = usage?.totalUsage ?? 0
            perCPUUsage = usage?.perCPUUsage ?? []
            systemCPUUsage = try container.decodeIfPresent(UInt64.self, forKey: .systemCPUUsage)
            onlineCPUs = try container.decodeIfPresent(Int.self, forKey: .onlineCPUs)
        }
    }

    public struct MemoryStats: Decodable, Sendable, Hashable {
        public let usage: UInt64?
        public let limit: UInt64?
        /// Raw cgroup counters (`inactive_file`, `total_inactive_file`, `cache`, ...).
        public let stats: [String: UInt64]

        public static let empty = MemoryStats(usage: nil, limit: nil, stats: [:])

        public init(usage: UInt64?, limit: UInt64?, stats: [String: UInt64]) {
            self.usage = usage
            self.limit = limit
            self.stats = stats
        }

        enum CodingKeys: String, CodingKey {
            case usage
            case limit
            case stats
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            usage = try container.decodeIfPresent(UInt64.self, forKey: .usage)
            limit = try container.decodeIfPresent(UInt64.self, forKey: .limit)
            stats = try container.decodeIfPresent([String: UInt64].self, forKey: .stats) ?? [:]
        }
    }

    public struct NetworkStats: Decodable, Sendable, Hashable {
        public let receivedBytes: UInt64
        public let transmittedBytes: UInt64

        public init(receivedBytes: UInt64, transmittedBytes: UInt64) {
            self.receivedBytes = receivedBytes
            self.transmittedBytes = transmittedBytes
        }

        enum CodingKeys: String, CodingKey {
            case receivedBytes = "rx_bytes"
            case transmittedBytes = "tx_bytes"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            receivedBytes = try container.decodeIfPresent(UInt64.self, forKey: .receivedBytes) ?? 0
            transmittedBytes = try container.decodeIfPresent(UInt64.self, forKey: .transmittedBytes) ?? 0
        }
    }

    public struct BlockIOStats: Decodable, Sendable, Hashable {
        public let entries: [Entry]

        public init(entries: [Entry]) {
            self.entries = entries
        }

        public struct Entry: Decodable, Sendable, Hashable {
            public let op: String
            public let value: UInt64
        }

        enum CodingKeys: String, CodingKey {
            case entries = "io_service_bytes_recursive"
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            entries = try container.decodeIfPresent([Entry].self, forKey: .entries) ?? []
        }
    }
}

/// Resource usage derived from a stats frame, computed the same way the `docker stats` CLI does.
public struct ContainerResourceUsage: Sendable, Hashable {
    /// CPU usage where 100% equals one fully used core.
    public var cpuPercent: Double
    /// Number of CPUs visible to the container.
    public var onlineCPUs: Int
    /// Memory in use, excluding reclaimable page cache.
    public var memoryUsage: UInt64
    /// Memory limit: the container's limit, or the host's total memory when unlimited.
    public var memoryLimit: UInt64
    public var networkReceived: UInt64
    public var networkTransmitted: UInt64
    public var blockRead: UInt64
    public var blockWritten: UInt64
    public var pids: Int?
    public var timestamp: Date

    public init(
        cpuPercent: Double,
        onlineCPUs: Int,
        memoryUsage: UInt64,
        memoryLimit: UInt64,
        networkReceived: UInt64 = 0,
        networkTransmitted: UInt64 = 0,
        blockRead: UInt64 = 0,
        blockWritten: UInt64 = 0,
        pids: Int? = nil,
        timestamp: Date = Date()
    ) {
        self.cpuPercent = cpuPercent
        self.onlineCPUs = onlineCPUs
        self.memoryUsage = memoryUsage
        self.memoryLimit = memoryLimit
        self.networkReceived = networkReceived
        self.networkTransmitted = networkTransmitted
        self.blockRead = blockRead
        self.blockWritten = blockWritten
        self.pids = pids
        self.timestamp = timestamp
    }

    /// Memory usage as a fraction of the limit, in 0...1.
    public var memoryFraction: Double {
        guard memoryLimit > 0 else { return 0 }
        return min(1, Double(memoryUsage) / Double(memoryLimit))
    }
}
