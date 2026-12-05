import DockerCore
import Foundation

/// One line of the containers table: the list entry, its inspect details and live usage
/// flattened into sortable values.
nonisolated struct ContainerRow: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let image: String
    let state: ContainerState
    let health: HealthStatus
    let statusText: String
    /// Percent of one core, or -1 before the first sample (sorts below 0%).
    let cpuPercent: Double
    /// CPU use relative to the container's CPU limit, or to every host CPU when unlimited.
    let cpuFraction: Double?
    let memoryUsage: UInt64
    let memoryLimit: UInt64
    let hasUsage: Bool
    let ports: [PortMapping]
    let restartCount: Int
    /// Seconds since start for running containers, since creation otherwise.
    let age: TimeInterval
    let composeProject: String?
    let composeService: String?
    let isBusy: Bool
    let stateRank: Int
    private let searchText: String

    init(
        summary: ContainerSummary,
        details: ContainerDetails?,
        usage: ContainerResourceUsage?,
        isBusy: Bool,
        now: Date = Date()
    ) {
        id = summary.id
        name = summary.name
        image = summary.image
        state = summary.state
        // Docker keeps the last health result after a container stops; it is only meaningful while it runs.
        health = summary.state.isActive ? (details?.state.health?.status ?? summary.health) : .none
        statusText = summary.status
        ports = summary.uniquePorts
        restartCount = details?.restartCount ?? 0
        composeProject = summary.composeProject
        composeService = summary.composeService
        self.isBusy = isBusy

        let startedAt = summary.state == .running ? details?.state.startedAt : nil
        age = max(0, now.timeIntervalSince(startedAt ?? summary.created))

        if let usage {
            hasUsage = true
            cpuPercent = usage.cpuPercent
            let cores = details?.hostConfig.cpuLimitCores ?? Double(max(1, usage.onlineCPUs))
            cpuFraction = usage.cpuPercent / (cores * 100)
            memoryUsage = usage.memoryUsage
            memoryLimit = usage.memoryLimit
        } else {
            hasUsage = false
            cpuPercent = -1
            cpuFraction = nil
            memoryUsage = 0
            let configuredLimit = details?.hostConfig.memory ?? 0
            memoryLimit = configuredLimit > 0 ? UInt64(configuredLimit) : 0
        }

        stateRank = switch summary.state {
        case .running: 0
        case .restarting: 1
        case .paused: 2
        case .created: 3
        case .removing: 4
        case .exited: 5
        case .dead: 6
        case .unknown: 7
        }

        searchText = ([summary.name, summary.image, summary.shortID, summary.composeProject ?? "", summary.composeService ?? ""]
            + summary.uniquePorts.map(\.displayString))
            .joined(separator: " ")
            .lowercased()
    }

    var cpuLabel: String {
        hasUsage ? ResourceFormatting.percent(cpuPercent) : "—"
    }

    var memoryLabel: String {
        guard hasUsage else {
            return memoryLimit > 0 ? "— / \(ResourceFormatting.bytes(memoryLimit))" : "—"
        }
        return "\(ResourceFormatting.bytes(memoryUsage)) / \(ResourceFormatting.bytes(memoryLimit))"
    }

    var memoryFraction: Double? {
        guard hasUsage, memoryLimit > 0 else { return nil }
        return Double(memoryUsage) / Double(memoryLimit)
    }

    var ageLabel: String {
        ResourceFormatting.age(from: Date(timeIntervalSinceNow: -age))
    }

    /// Case-insensitive match on name, image, short ID, Compose project and service, and ports.
    func matches(_ query: String) -> Bool {
        let terms = query.lowercased().split(separator: " ")
        return terms.allSatisfy { searchText.contains($0) }
    }
}

/// The status filter of the containers table.
enum ContainerStatusFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case running = "Running"
    case exited = "Exited"

    var id: Self { self }

    func includes(_ state: ContainerState) -> Bool {
        switch self {
        case .all: true
        case .running: state.isActive || state == .paused
        case .exited: state.isStopped
        }
    }
}

extension HostSession {
    /// Table rows for the given containers, in list order.
    func rows(for containers: [ContainerSummary]? = nil) -> [ContainerRow] {
        let now = Date()
        return (containers ?? self.containers).map { summary in
            ContainerRow(
                summary: summary,
                details: details[summary.id],
                usage: usage[summary.id],
                isBusy: busyContainerIDs.contains(summary.id),
                now: now
            )
        }
    }
}
