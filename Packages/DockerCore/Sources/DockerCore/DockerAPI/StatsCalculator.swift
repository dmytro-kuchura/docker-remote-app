import Foundation

/// Turns raw stats frames into the figures `docker stats` shows.
public enum StatsCalculator {
    /// CPU usage in percent of one core, from the delta between `cpu_stats` and `precpu_stats`.
    ///
    /// Mirrors the Docker CLI: `(Δcontainer / Δsystem) × onlineCPUs × 100`. Returns 0 for the
    /// first frame of a stream, whose `precpu_stats` is empty.
    public static func cpuPercent(_ stats: ContainerStats) -> Double {
        let current = stats.cpuStats
        let previous = stats.preCPUStats
        guard
            let systemNow = current.systemCPUUsage,
            let systemBefore = previous.systemCPUUsage,
            systemNow > systemBefore,
            current.totalUsage > previous.totalUsage
        else { return 0 }

        let cpuDelta = Double(current.totalUsage - previous.totalUsage)
        let systemDelta = Double(systemNow - systemBefore)
        return cpuDelta / systemDelta * Double(onlineCPUs(stats)) * 100
    }

    /// CPUs visible to the container: `online_cpus`, else the per-CPU counters, else 1.
    public static func onlineCPUs(_ stats: ContainerStats) -> Int {
        if let online = stats.cpuStats.onlineCPUs, online > 0 {
            return online
        }
        return max(1, stats.cpuStats.perCPUUsage.count)
    }

    /// Memory in use excluding reclaimable page cache, like `docker stats`.
    ///
    /// cgroup v1 subtracts `total_inactive_file`, cgroup v2 subtracts `inactive_file`, and
    /// engines older than 19.03 subtract `cache`. The subtraction only applies when the
    /// counter is smaller than the usage.
    public static func memoryUsage(_ stats: ContainerStats) -> UInt64 {
        let memory = stats.memoryStats
        guard let usage = memory.usage else { return 0 }
        for key in ["total_inactive_file", "inactive_file", "cache"] {
            if let reclaimable = memory.stats[key] {
                return reclaimable < usage ? usage - reclaimable : usage
            }
        }
        return usage
    }

    /// Computes every figure the app displays from one stats frame.
    public static func usage(from stats: ContainerStats, hostMemory: UInt64 = 0) -> ContainerResourceUsage {
        let limit = stats.memoryStats.limit.flatMap { $0 > 0 ? $0 : nil } ?? hostMemory
        let blockRead = stats.blockIO.entries
            .filter { $0.op.lowercased() == "read" }
            .reduce(UInt64(0)) { $0 + $1.value }
        let blockWritten = stats.blockIO.entries
            .filter { $0.op.lowercased() == "write" }
            .reduce(UInt64(0)) { $0 + $1.value }
        return ContainerResourceUsage(
            cpuPercent: cpuPercent(stats),
            onlineCPUs: onlineCPUs(stats),
            memoryUsage: memoryUsage(stats),
            memoryLimit: limit,
            networkReceived: stats.networks.values.reduce(0) { $0 + $1.receivedBytes },
            networkTransmitted: stats.networks.values.reduce(0) { $0 + $1.transmittedBytes },
            blockRead: blockRead,
            blockWritten: blockWritten,
            pids: stats.pids,
            timestamp: stats.read ?? Date()
        )
    }
}
