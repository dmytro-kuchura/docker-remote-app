import DockerCore
import SwiftUI

/// Containers grouped by their `com.docker.compose.project` label.
struct ComposeStacksView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession
    @State private var filterText = ""
    @State private var collapsed: Set<String> = []
    @State private var pendingRemoval: Set<String>?

    var body: some View {
        let stacks = visibleStacks
        VStack(spacing: 0) {
            ResourceHeaderBar(title: "Compose Stacks", count: stacks.count, filterText: $filterText, prompt: "Filter by stack, service or image…") {
                RefreshButton(isRefreshing: session.isRefreshing) {
                    Task { await session.refreshContainers() }
                }
            }
            if stacks.isEmpty {
                if filterText.isEmpty {
                    ContentUnavailableView(
                        "No Compose Stacks",
                        systemImage: "square.stack.3d.up",
                        description: Text("Containers started with Docker Compose appear here, grouped by project.")
                    )
                } else {
                    ContentUnavailableView.search(text: filterText)
                }
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(stacks) { stack in
                            stackCard(stack)
                        }
                    }
                    .padding(14)
                }
            }
        }
        .containerRemovalAlert(session: session, pendingIDs: $pendingRemoval)
    }

    private var visibleStacks: [ComposeStack] {
        let rows = session.rows()
        let grouped = Dictionary(grouping: rows.filter { $0.composeProject != nil }) { $0.composeProject! }
        let query = filterText.trimmingCharacters(in: .whitespaces).lowercased()
        return grouped
            .map { name, rows in
                let workingDirectory = session.containers.first { $0.composeProject == name }?.composeWorkingDirectory
                return ComposeStack(name: name, workingDirectory: workingDirectory, rows: rows.sorted { ($0.composeService ?? $0.name) < ($1.composeService ?? $1.name) })
            }
            .filter { stack in
                query.isEmpty || stack.name.lowercased().contains(query) || stack.rows.contains { $0.matches(query) }
            }
            .sorted { $0.name < $1.name }
    }

    private func stackCard(_ stack: ComposeStack) -> some View {
        let isCollapsed = collapsed.contains(stack.name)
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if isCollapsed { collapsed.remove(stack.name) } else { collapsed.insert(stack.name) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .rotationEffect(.degrees(isCollapsed ? 0 : 90))
                            .foregroundStyle(Theme.textSecondary)
                        Image(systemName: "square.stack.3d.up.fill")
                            .foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stack.name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            if let directory = stack.workingDirectory {
                                Text(directory)
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundStyle(Theme.textTertiary)
                                    .lineLimit(1)
                                    .truncationMode(.head)
                            }
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                Text("\(stack.runningCount)/\(stack.rows.count) running")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(stack.runningCount == stack.rows.count ? Theme.success : Theme.warning)
                ResourceMetricBarView(label: ResourceFormatting.percent(stack.cpuPercent), fraction: nil, tint: Theme.accent)
                    .frame(width: 70)
                Text(ResourceFormatting.bytes(stack.memoryUsage))
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                    .frame(width: 64, alignment: .trailing)

                Menu {
                    let ids = Set(stack.rows.map(\.id))
                    Button("Start All", systemImage: "play.fill") { run(.start, ids) }
                    Button("Stop All", systemImage: "stop.fill") { run(.stop, ids) }
                    Button("Restart All", systemImage: "arrow.clockwise") { run(.restart, ids) }
                    Divider()
                    Button("Explore Stack Logs", systemImage: "text.magnifyingglass") { model.exploreLogs(containerIDs: ids) }
                    Divider()
                    Button("Remove All Containers…", systemImage: "trash", role: .destructive) { pendingRemoval = ids }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Theme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if !isCollapsed {
                Rectangle().fill(Theme.border).frame(height: 1)
                ForEach(stack.rows) { row in
                    serviceRow(row)
                    if row.id != stack.rows.last?.id {
                        Rectangle().fill(Theme.separator).frame(height: 1).padding(.leading, 34)
                    }
                }
            }
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
    }

    private func serviceRow(_ row: ContainerRow) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.composeService ?? row.name)
                    .font(Theme.cellTitle)
                    .foregroundStyle(Theme.textPrimary)
                Text(row.image)
                    .font(Theme.cellSubtitle)
                    .foregroundStyle(Theme.textSecondary)
            }
            .lineLimit(1)
            .truncationMode(.middle)
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            StatusIndicatorView(state: row.state, health: row.health, isBusy: row.isBusy)
                .frame(width: 150, alignment: .leading)
            ResourceMetricBarView(label: row.cpuLabel, fraction: row.cpuFraction)
                .frame(width: 90)
            ResourceMetricBarView(label: row.memoryLabel, fraction: row.memoryFraction)
                .frame(width: 130)
            PortPillsView(session: session, ports: row.ports, limit: 2)
                .frame(width: 170, alignment: .leading)
            Text(row.ageLabel)
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 60, alignment: .trailing)
        }
        .padding(.leading, 34)
        .padding(.trailing, 12)
        .padding(.vertical, 7)
        .background(model.inspectedContainerID == row.id ? Theme.accent.opacity(0.14) : .clear)
        .contentShape(Rectangle())
        .onTapGesture {
            model.inspect(containerID: row.id)
        }
        .contextMenu {
            ContainerActionsMenu(session: session, containerIDs: [row.id]) { pendingRemoval = $0 }
        }
    }

    private func run(_ action: ContainerAction, _ ids: Set<String>) {
        Task { await session.perform(action, on: Array(ids)) }
    }
}

private struct ComposeStack: Identifiable {
    let name: String
    let workingDirectory: String?
    let rows: [ContainerRow]

    var id: String { name }
    var runningCount: Int { rows.filter { $0.state == .running }.count }
    var cpuPercent: Double { rows.filter(\.hasUsage).reduce(0) { $0 + $1.cpuPercent } }
    var memoryUsage: UInt64 { rows.filter(\.hasUsage).reduce(0) { $0 + $1.memoryUsage } }
}
