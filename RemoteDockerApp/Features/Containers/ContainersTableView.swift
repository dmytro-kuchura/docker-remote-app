import DockerCore
import SwiftUI

/// The dense, sortable containers list with live CPU and memory bars.
struct ContainersTableView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession

    @SceneStorage("containers.statusFilter") private var statusFilter: ContainerStatusFilter = .all
    @State private var filterText = ""
    @State private var sortOrder = [KeyPathComparator(\ContainerRow.stateRank), KeyPathComparator(\ContainerRow.name)]
    @State private var selection: Set<ContainerRow.ID> = []
    @State private var pendingRemoval: Set<String>?

    var body: some View {
        let rows = visibleRows
        VStack(spacing: 0) {
            ResourceHeaderBar(
                title: "Containers",
                count: rows.count,
                filterText: $filterText,
                prompt: "Filter by name, image, or port…"
            ) {
                Picker("Status", selection: $statusFilter) {
                    ForEach(ContainerStatusFilter.allCases) { filter in
                        Text(filter.rawValue).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                RefreshButton(isRefreshing: session.isRefreshing) {
                    Task { await session.refreshContainers() }
                }
            }

            if rows.isEmpty {
                emptyState
            } else {
                table(rows)
            }
        }
        .containerRemovalAlert(session: session, pendingIDs: $pendingRemoval)
        .onChange(of: selection) { _, newValue in
            if newValue.count == 1, let id = newValue.first {
                model.inspect(containerID: id)
            }
        }
        .onChange(of: model.inspectedContainerID) { _, newValue in
            if newValue == nil {
                selection = []
            } else if let newValue, !selection.contains(newValue) {
                selection = [newValue]
            }
        }
    }

    private var visibleRows: [ContainerRow] {
        let query = filterText.trimmingCharacters(in: .whitespaces)
        return session.rows()
            .filter { statusFilter.includes($0.state) && (query.isEmpty || $0.matches(query)) }
            .sorted(using: sortOrder)
    }

    private func table(_ rows: [ContainerRow]) -> some View {
        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(Theme.cellTitle)
                        .foregroundStyle(Theme.textPrimary)
                    Text(row.image)
                        .font(Theme.cellSubtitle)
                        .foregroundStyle(Theme.textSecondary)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.vertical, 4)
                .help("\(row.name)\n\(row.image)\n\(row.statusText)")
            }
            .width(min: 180, ideal: 280)

            TableColumn("State", value: \.stateRank) { row in
                StatusIndicatorView(state: row.state, health: row.health, isBusy: row.isBusy)
                    .help(row.statusText)
            }
            .width(min: 110, ideal: 150)

            TableColumn("CPU", value: \.cpuPercent) { row in
                ResourceMetricBarView(label: row.cpuLabel, fraction: row.cpuFraction)
            }
            .width(min: 80, ideal: 110)

            TableColumn("Memory", value: \.memoryUsage) { row in
                ResourceMetricBarView(label: row.memoryLabel, fraction: row.memoryFraction)
            }
            .width(min: 120, ideal: 150)

            TableColumn("Ports") { row in
                PortPillsView(session: session, ports: row.ports)
            }
            .width(min: 110, ideal: 200)

            TableColumn("Restarts", value: \.restartCount) { row in
                Text("\(row.restartCount)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(row.restartCount > 0 ? Theme.warning : Theme.textSecondary)
            }
            .width(min: 56, ideal: 66)

            TableColumn("Age", value: \.age) { row in
                Text(row.ageLabel)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
            .width(min: 56, ideal: 76)

            TableColumn("") { row in
                Menu {
                    ContainerActionsMenu(session: session, containerIDs: [row.id]) { pendingRemoval = $0 }
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(Theme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Actions")
            }
            .width(28)
        }
        .contextMenu(forSelectionType: ContainerRow.ID.self) { ids in
            if !ids.isEmpty {
                ContainerActionsMenu(session: session, containerIDs: ids) { pendingRemoval = $0 }
            }
        } primaryAction: { ids in
            if let id = ids.first {
                model.inspect(containerID: id, tab: .details)
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.content)
        .alternatingRowBackgrounds(.disabled)
    }

    @ViewBuilder
    private var emptyState: some View {
        if session.containers.isEmpty {
            ContentUnavailableView(
                "No Containers",
                systemImage: "shippingbox",
                description: Text("This Docker host has no containers yet.")
            )
        } else {
            ContentUnavailableView.search(text: filterText)
        }
    }
}
