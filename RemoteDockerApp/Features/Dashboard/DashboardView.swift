import Charts
import DockerCore
import SwiftUI

/// Host-wide CPU and memory, container states, usage history and top consumers.
struct DashboardView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession

    var body: some View {
        let summary = DashboardSummary(session: session)
        VStack(spacing: 0) {
            HStack {
                Text("Overview")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Spacer()
                if let refreshed = session.lastRefresh {
                    Text("Updated \(refreshed.formatted(date: .omitted, time: .standard))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
                RefreshButton(isRefreshing: session.isRefreshing) {
                    Task {
                        await session.refreshContainers()
                        await session.refreshResources()
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.header)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }

            ScrollView {
                VStack(spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        gaugeCard(
                            title: "CPU",
                            systemImage: "cpu",
                            fraction: summary.cpuFraction,
                            value: ResourceFormatting.percent(summary.cpuFraction * 100),
                            detail: "\(ResourceFormatting.percent(summary.cpuPercent)) of \(summary.cpuCount) cores"
                        )
                        gaugeCard(
                            title: "Memory",
                            systemImage: "memorychip",
                            fraction: summary.memoryFraction,
                            value: ResourceFormatting.percent(summary.memoryFraction * 100),
                            detail: "\(ResourceFormatting.bytes(summary.memoryUsed)) of \(ResourceFormatting.bytes(summary.memoryTotal))"
                        )
                        containersCard(summary)
                        resourcesCard
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    HStack(alignment: .top, spacing: 14) {
                        historyChart(
                            title: "CPU usage",
                            unit: "% of host",
                            values: session.history.map { ($0.date, summary.cpuCount > 0 ? $0.cpuPercent / Double(summary.cpuCount) : 0) },
                            maximum: 100,
                            color: Theme.accent
                        )
                        historyChart(
                            title: "Memory usage",
                            unit: "GiB",
                            values: session.history.map { ($0.date, Double($0.memoryBytes) / 1_073_741_824) },
                            maximum: Double(summary.memoryTotal) / 1_073_741_824,
                            color: Theme.paused
                        )
                    }

                    HStack(alignment: .top, spacing: 14) {
                        topList(title: "Top CPU", rows: summary.topCPU) { row in
                            ResourceMetricBarView(label: row.cpuLabel, fraction: row.cpuFraction)
                        }
                        topList(title: "Top memory", rows: summary.topMemory) { row in
                            ResourceMetricBarView(label: row.memoryLabel, fraction: row.memoryFraction)
                        }
                        hostCard
                    }
                }
                .padding(16)
            }
        }
    }

    // MARK: - Cards

    private func gaugeCard(title: String, systemImage: String, fraction: Double, value: String, detail: String) -> some View {
        SectionCard(title: title, systemImage: systemImage) {
            HStack(spacing: 14) {
                ZStack {
                    RingGauge(fraction: fraction, lineWidth: 7)
                    Text(value)
                        .font(.system(size: 13, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                }
                .frame(width: 72, height: 72)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Containers")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                    Text(detail)
                        .font(.system(size: 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                }
            }
        }
    }

    private func containersCard(_ summary: DashboardSummary) -> some View {
        SectionCard(title: "Containers", systemImage: "shippingbox") {
            HStack(spacing: 14) {
                Chart(summary.stateCounts, id: \.label) { item in
                    SectorMark(angle: .value("Count", item.count), innerRadius: .ratio(0.62), angularInset: 1.5)
                        .foregroundStyle(item.color)
                }
                .chartLegend(.hidden)
                .frame(width: 72, height: 72)
                .overlay {
                    Text("\(session.containers.count)")
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                }
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(summary.stateCounts, id: \.label) { item in
                        Button {
                            model.navigation = .containers
                        } label: {
                            HStack(spacing: 6) {
                                Circle().fill(item.color).frame(width: 7, height: 7)
                                Text(item.label)
                                    .foregroundStyle(Theme.textSecondary)
                                Spacer(minLength: 8)
                                Text("\(item.count)")
                                    .foregroundStyle(Theme.textPrimary)
                                    .monospacedDigit()
                            }
                            .font(.system(size: 12))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var resourcesCard: some View {
        SectionCard(title: "Resources", systemImage: "square.stack.3d.up") {
            VStack(alignment: .leading, spacing: 7) {
                resourceLine("Images", count: session.images.count, detail: ResourceFormatting.bytes(session.images.reduce(0) { $0 + $1.size }), item: .images)
                resourceLine("Volumes", count: session.volumes.count, detail: nil, item: .volumes)
                resourceLine("Networks", count: session.networks.count, detail: nil, item: .networks)
                resourceLine("Stacks", count: Set(session.containers.compactMap(\.composeProject)).count, detail: nil, item: .stacks)
            }
        }
    }

    private func resourceLine(_ title: String, count: Int, detail: String?, item: NavigationItem) -> some View {
        Button {
            model.navigation = item
        } label: {
            HStack {
                Text(title).foregroundStyle(Theme.textSecondary)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).foregroundStyle(Theme.textTertiary)
                }
                Text("\(count)").foregroundStyle(Theme.textPrimary).monospacedDigit()
            }
            .font(.system(size: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func historyChart(title: String, unit: String, values: [(Date, Double)], maximum: Double, color: Color) -> some View {
        SectionCard(title: title, systemImage: "chart.xyaxis.line") {
            if values.count < 2 {
                Text("Collecting samples…")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, minHeight: 140)
            } else {
                Chart {
                    ForEach(values, id: \.0) { date, value in
                        AreaMark(x: .value("Time", date), y: .value(unit, value))
                            .foregroundStyle(color.opacity(0.18))
                            .interpolationMethod(.monotone)
                        LineMark(x: .value("Time", date), y: .value(unit, value))
                            .foregroundStyle(color)
                            .lineStyle(StrokeStyle(lineWidth: 1.5))
                            .interpolationMethod(.monotone)
                    }
                }
                .chartYScale(domain: 0...max(maximum, values.map(\.1).max() ?? 0, 0.001))
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(Theme.separator)
                        AxisValueLabel().foregroundStyle(Theme.textTertiary)
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 5)) { _ in
                        AxisValueLabel(format: .dateTime.hour().minute()).foregroundStyle(Theme.textTertiary)
                    }
                }
                .frame(height: 140)
            }
        }
    }

    private func topList<Metric: View>(title: String, rows: [ContainerRow], @ViewBuilder metric: @escaping (ContainerRow) -> Metric) -> some View {
        SectionCard(title: title, systemImage: "list.number") {
            if rows.isEmpty {
                Text("No running containers")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
            } else {
                VStack(spacing: 8) {
                    ForEach(rows) { row in
                        Button {
                            model.navigation = .containers
                            model.inspect(containerID: row.id)
                        } label: {
                            HStack {
                                Text(row.name)
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 10)
                                metric(row).frame(width: 130)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var hostCard: some View {
        SectionCard(title: "Host", systemImage: "server.rack") {
            if let info = session.systemInfo {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    KeyValueRow(key: "Name", value: info.name)
                    KeyValueRow(key: "Docker", value: info.serverVersion)
                    KeyValueRow(key: "OS", value: info.operatingSystem)
                    KeyValueRow(key: "Kernel", value: info.kernelVersion)
                    KeyValueRow(key: "Arch", value: info.architecture)
                    KeyValueRow(key: "Storage", value: info.storageDriver)
                    if let resolved = session.resolvedRemoteHost {
                        KeyValueRow(key: "SSH", value: "\(resolved.user)@\(resolved.hostname):\(resolved.port)", monospaced: true)
                    }
                }
            }
        }
    }
}

/// Aggregates for the overview, computed from the session's live data.
private struct DashboardSummary {
    struct StateCount {
        let label: String
        let count: Int
        let color: Color
    }

    let cpuPercent: Double
    let cpuCount: Int
    let cpuFraction: Double
    let memoryUsed: UInt64
    let memoryTotal: UInt64
    let memoryFraction: Double
    let stateCounts: [StateCount]
    let topCPU: [ContainerRow]
    let topMemory: [ContainerRow]

    init(session: HostSession) {
        let usage = session.usage.values
        cpuPercent = usage.reduce(0) { $0 + $1.cpuPercent }
        cpuCount = max(1, session.systemInfo?.cpuCount ?? 1)
        cpuFraction = cpuPercent / Double(cpuCount * 100)
        memoryUsed = usage.reduce(0) { $0 + $1.memoryUsage }
        memoryTotal = session.systemInfo?.memoryTotal ?? 0
        memoryFraction = memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0

        let containers = session.containers
        let running = containers.filter { $0.state.isActive }.count
        let paused = containers.filter { $0.state == .paused }.count
        let stopped = containers.count - running - paused
        stateCounts = [
            StateCount(label: "Running", count: running, color: Theme.success),
            StateCount(label: "Paused", count: paused, color: Theme.paused),
            StateCount(label: "Stopped", count: stopped, color: Theme.neutral),
        ]

        let rows = session.rows(for: containers.filter { $0.state == .running })
        topCPU = Array(rows.filter(\.hasUsage).sorted { $0.cpuPercent > $1.cpuPercent }.prefix(5))
        topMemory = Array(rows.filter(\.hasUsage).sorted { $0.memoryUsage > $1.memoryUsage }.prefix(5))
    }
}
