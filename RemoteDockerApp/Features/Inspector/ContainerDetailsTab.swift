import DockerCore
import SwiftUI

/// Identity, live resources, command, networking, mounts, environment and labels of a container.
struct ContainerDetailsTab: View {
    let session: HostSession
    let summary: ContainerSummary
    @State private var revealsSecrets = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let details = session.details[summary.id] {
                    overview(details)
                    resources(details)
                    command(details)
                    networks(details)
                    if !summary.uniquePorts.isEmpty {
                        ports
                    }
                    mounts(details)
                    environment(details)
                    if let health = details.state.health, health.status != .none {
                        healthChecks(health)
                    }
                    labels(details)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, minHeight: 120)
                }
            }
            .padding(14)
        }
        .background(Theme.content)
    }

    // MARK: - Sections

    private func overview(_ details: ContainerDetails) -> some View {
        SectionCard(title: "Overview", systemImage: "info.circle") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                KeyValueRow(key: "ID", value: details.id, monospaced: true)
                KeyValueRow(key: "Image", value: details.config.image)
                KeyValueRow(key: "Image ID", value: details.imageID, monospaced: true)
                KeyValueRow(key: "Status", value: summary.status)
                KeyValueRow(key: "Created", value: format(details.created))
                KeyValueRow(key: "Started", value: format(details.state.startedAt))
                if !details.state.running, details.state.finishedAt != nil {
                    KeyValueRow(key: "Finished", value: format(details.state.finishedAt))
                    KeyValueRow(
                        key: "Exit code",
                        value: "\(details.state.exitCode)" + (details.state.oomKilled ? " (out of memory)" : ""),
                        valueColor: details.state.exitCode == 0 ? Theme.textPrimary : Theme.danger
                    )
                }
                if !details.state.error.isEmpty {
                    KeyValueRow(key: "Error", value: details.state.error, valueColor: Theme.danger)
                }
                KeyValueRow(key: "Restarts", value: "\(details.restartCount)")
                KeyValueRow(key: "Restart policy", value: details.hostConfig.restartPolicy.displayString)
                if let project = summary.composeProject {
                    KeyValueRow(key: "Compose", value: [project, summary.composeService].compactMap { $0 }.joined(separator: " / "))
                }
                KeyValueRow(key: "Platform", value: details.platform)
                if details.hostConfig.privileged {
                    KeyValueRow(key: "Privileged", value: "yes", valueColor: Theme.warning)
                }
            }
        }
    }

    private func resources(_ details: ContainerDetails) -> some View {
        let usage = session.usage[summary.id]
        let row = ContainerRow(summary: summary, details: details, usage: usage, isBusy: false)
        return SectionCard(title: "Resources", systemImage: "gauge.with.dots.needle.50percent") {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("CPU").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    ResourceMetricBarView(label: row.cpuLabel, fraction: row.cpuFraction, barHeight: 4)
                    Text(details.hostConfig.cpuLimitCores.map { "limit \(String(format: "%.2f", $0)) CPUs" } ?? "no limit")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Memory").font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                    ResourceMetricBarView(label: row.memoryLabel, fraction: row.memoryFraction, barHeight: 4)
                    Text(details.hostConfig.memory > 0 ? "limit \(ResourceFormatting.bytes(UInt64(details.hostConfig.memory)))" : "no limit (host memory)")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.textTertiary)
                }
            }
            if let usage {
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    KeyValueRow(key: "Network I/O", value: "↓ \(ResourceFormatting.bytes(usage.networkReceived))  ↑ \(ResourceFormatting.bytes(usage.networkTransmitted))")
                    KeyValueRow(key: "Block I/O", value: "read \(ResourceFormatting.bytes(usage.blockRead))  write \(ResourceFormatting.bytes(usage.blockWritten))")
                    KeyValueRow(key: "Processes", value: usage.pids.map(String.init) ?? "")
                }
                .padding(.top, 4)
            } else if summary.state == .running {
                Text("Waiting for the first stats sample…")
                    .font(.system(size: 11)).foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private func command(_ details: ContainerDetails) -> some View {
        SectionCard(title: "Command", systemImage: "terminal") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                KeyValueRow(key: "Command", value: details.commandLine, monospaced: true)
                KeyValueRow(key: "Entrypoint", value: details.config.entrypoint.map(ShellQuoting.quote).joined(separator: " "), monospaced: true)
                KeyValueRow(key: "Cmd", value: details.config.command.map(ShellQuoting.quote).joined(separator: " "), monospaced: true)
                KeyValueRow(key: "Working dir", value: details.config.workingDirectory, monospaced: true)
                KeyValueRow(key: "User", value: details.config.user)
                KeyValueRow(key: "Hostname", value: details.config.hostname)
                KeyValueRow(key: "TTY", value: details.config.tty ? "yes" : "no")
            }
        }
    }

    private func networks(_ details: ContainerDetails) -> some View {
        SectionCard(title: "Networks", systemImage: "network") {
            if details.networks.isEmpty {
                emptyLine("Network mode \(details.hostConfig.networkMode.isEmpty ? "none" : details.hostConfig.networkMode)")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(details.networks.keys.sorted(), id: \.self) { name in
                        let endpoint = details.networks[name]!
                        VStack(alignment: .leading, spacing: 5) {
                            Text(name)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Theme.textPrimary)
                            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                                KeyValueRow(key: "IP address", value: endpoint.cidr, monospaced: true)
                                KeyValueRow(key: "Gateway", value: endpoint.gateway, monospaced: true)
                                if !endpoint.globalIPv6Address.isEmpty {
                                    KeyValueRow(key: "IPv6", value: endpoint.globalIPv6Address, monospaced: true)
                                }
                                KeyValueRow(key: "MAC", value: endpoint.macAddress, monospaced: true)
                                if !endpoint.aliases.isEmpty {
                                    KeyValueRow(key: "Aliases", value: endpoint.aliases.joined(separator: ", "))
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var ports: some View {
        SectionCard(title: "Ports", systemImage: "point.3.connected.trianglepath.dotted") {
            PortPillsView(session: session, ports: summary.uniquePorts, limit: 50)
        }
    }

    private func mounts(_ details: ContainerDetails) -> some View {
        SectionCard(title: "Mounts", systemImage: "externaldrive") {
            if details.mounts.isEmpty {
                emptyLine("No mounts")
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(details.mounts, id: \.self) { mount in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            PillBadge(text: mount.type, tint: mount.type == "volume" ? Theme.accent : Theme.textSecondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(mount.destination)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(Theme.textPrimary)
                                Text("← " + (mount.name ?? mount.source))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Theme.textSecondary)
                                    .lineLimit(2)
                                    .truncationMode(.middle)
                            }
                            .textSelection(.enabled)
                            Spacer()
                            Text(mount.readWrite ? "rw" : "ro")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(mount.readWrite ? Theme.textSecondary : Theme.warning)
                        }
                    }
                }
            }
        }
    }

    private func environment(_ details: ContainerDetails) -> some View {
        let pairs = details.config.environmentPairs
        return SectionCard(title: "Environment (\(pairs.count))", systemImage: "list.bullet.rectangle") {
            if pairs.isEmpty {
                emptyLine("No environment variables")
            } else {
                Toggle("Reveal values that look like secrets", isOn: $revealsSecrets)
                    .toggleStyle(.checkbox)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                        let masked = !revealsSecrets && Self.looksSecret(pair.name) && !pair.value.isEmpty
                        KeyValueRow(
                            key: pair.name,
                            value: masked ? String(repeating: "•", count: 10) : pair.value,
                            monospaced: true,
                            valueColor: masked ? Theme.textTertiary : Theme.textPrimary
                        )
                    }
                }
            }
        }
    }

    private func healthChecks(_ health: ContainerDetails.Health) -> some View {
        SectionCard(title: "Health checks", systemImage: "heart.text.square") {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                KeyValueRow(key: "Status", value: health.status.displayName, valueColor: Theme.healthColor(health.status))
                KeyValueRow(key: "Failing streak", value: "\(health.failingStreak)")
            }
            ForEach(Array(health.log.suffix(3).enumerated()), id: \.offset) { _, check in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(format(check.start)) · exit \(check.exitCode)")
                        .font(.system(size: 10.5))
                        .foregroundStyle(check.exitCode == 0 ? Theme.textSecondary : Theme.danger)
                    Text(check.output.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
            }
        }
    }

    private func labels(_ details: ContainerDetails) -> some View {
        SectionCard(title: "Labels (\(details.config.labels.count))", systemImage: "tag") {
            if details.config.labels.isEmpty {
                emptyLine("No labels")
            } else {
                DisclosureGroup("Show labels") {
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                        ForEach(details.config.labels.keys.sorted(), id: \.self) { key in
                            KeyValueRow(key: key, value: details.config.labels[key] ?? "", monospaced: true)
                        }
                    }
                    .padding(.top, 6)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
            }
        }
    }

    // MARK: - Helpers

    private func emptyLine(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textTertiary)
    }

    private func format(_ date: Date?) -> String {
        guard let date else { return "" }
        let relative = ResourceFormatting.age(from: date)
        return "\(date.formatted(date: .abbreviated, time: .standard)) (\(relative) ago)"
    }

    /// Environment names that usually hold credentials.
    static func looksSecret(_ name: String) -> Bool {
        let upper = name.uppercased()
        return ["PASSWORD", "PASSWD", "SECRET", "TOKEN", "API_KEY", "APIKEY", "PRIVATE_KEY", "ACCESS_KEY", "CREDENTIAL", "AUTH"]
            .contains { upper.contains($0) }
    }
}
