import DockerCore
import SwiftUI

/// The container picker and Kibana's field list (top values in the newest matching records).
struct LogExplorerSidebar: View {
    let session: HostSession
    @Bindable var explorer: LogExplorerModel
    @State private var containerFilter = ""
    @State private var expandedFields: Set<String> = []

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                containersSection
                fieldsSection
            }
            .padding(12)
        }
        .background(Theme.sidebar)
    }

    // MARK: - Containers

    private struct ContainerGroup: Identifiable {
        let name: String?
        let containers: [ContainerSummary]
        var id: String { name ?? "" }
    }

    private var groups: [ContainerGroup] {
        let query = containerFilter.trimmingCharacters(in: .whitespaces)
        let containers = session.containers
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || ($0.composeProject ?? "").localizedCaseInsensitiveContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let byProject = Dictionary(grouping: containers) { $0.composeProject }
        return byProject
            .map { ContainerGroup(name: $0.key, containers: $0.value) }
            .sorted { lhs, rhs in
                switch (lhs.name, rhs.name) {
                case let (left?, right?): left.localizedStandardCompare(right) == .orderedAscending
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): false
                }
            }
    }

    private var containersSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                sectionTitle("Containers", count: explorer.selectedContainerIDs.count)
                Spacer()
                Menu {
                    Button("Running Containers") {
                        explorer.setSelection(Set(session.containers.filter { $0.state.isActive }.map(\.id)))
                    }
                    Button("All Containers") {
                        explorer.setSelection(Set(session.containers.map(\.id)))
                    }
                    Button("None") { explorer.setSelection([]) }
                } label: {
                    Text("Select")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .font(.system(size: 11))
            }
            FilterField(text: $containerFilter, prompt: "Filter containers…")
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 2) {
                    if let name = group.name {
                        groupHeader(name, containers: group.containers)
                    } else if groups.count > 1 {
                        Text("Standalone")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Theme.textTertiary)
                            .padding(.top, 2)
                    }
                    ForEach(group.containers) { container in
                        containerRow(container, indented: group.name != nil)
                    }
                }
            }
            if session.containers.isEmpty {
                Text("This host has no containers.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    private func groupHeader(_ name: String, containers: [ContainerSummary]) -> some View {
        let ids = Set(containers.map(\.id))
        let selected = ids.intersection(explorer.selectedContainerIDs).count
        return Toggle(isOn: Binding(
            get: { selected == ids.count },
            set: { include in
                explorer.setSelection(include ? explorer.selectedContainerIDs.union(ids) : explorer.selectedContainerIDs.subtracting(ids))
            }
        )) {
            Label(name, systemImage: "square.stack.3d.up")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
        }
        .toggleStyle(.checkbox)
        .help("All containers of \(name)")
    }

    private func containerRow(_ container: ContainerSummary, indented: Bool) -> some View {
        Toggle(isOn: Binding(
            get: { explorer.selectedContainerIDs.contains(container.id) },
            set: { _ in explorer.toggle(containerID: container.id) }
        )) {
            HStack(spacing: 6) {
                Circle()
                    .fill(ContainerColor.color(for: container.name))
                    .frame(width: 7, height: 7)
                Text(container.composeService.map { indented ? $0 : container.name } ?? container.name)
                    .font(.system(size: 12))
                    .foregroundStyle(container.state.isActive ? Theme.textPrimary : Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                statusIcon(for: container)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.leading, indented ? 14 : 0)
        .help("\(container.name) · \(container.image) · \(container.state.displayName)")
    }

    @ViewBuilder
    private func statusIcon(for container: ContainerSummary) -> some View {
        switch explorer.statuses[container.id] {
        case let .failed(message)?:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(Theme.danger)
                .help(message)
        case .live?:
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 9))
                .foregroundStyle(Theme.success)
                .help("Following new output")
        default:
            if !container.state.isActive {
                Text(container.state.displayName.lowercased())
                    .font(.system(size: 10))
                    .foregroundStyle(Theme.textTertiary)
            }
        }
    }

    // MARK: - Fields

    private var fieldsSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle("Fields", count: explorer.fieldSummaries.count)
            if explorer.fieldSummaries.isEmpty {
                Text("Fields appear once lines match.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textTertiary)
            }
            ForEach(explorer.fieldSummaries) { summary in
                fieldRow(summary)
            }
            if !explorer.fieldSummaries.isEmpty {
                Text("Top values in the newest \(min(explorer.visible.count, LogExplorerModel.fieldSampleSize)) matching lines")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Theme.textTertiary)
                    .padding(.top, 4)
            }
        }
    }

    private func fieldRow(_ summary: LogFieldStatistics.FieldSummary) -> some View {
        let isExpanded = expandedFields.contains(summary.name)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                if isExpanded {
                    expandedFields.remove(summary.name)
                } else {
                    expandedFields.insert(summary.name)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: summary.isBuiltIn ? "tag" : "curlybraces")
                        .font(.system(size: 9.5))
                        .foregroundStyle(Theme.textTertiary)
                        .frame(width: 12)
                    Text(summary.name)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(summary.distinctCount)")
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .help("\(summary.distinctCount) distinct values")
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, 2)

            if isExpanded {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(summary.topValues) { value in
                        topValueRow(field: summary.name, value: value, sampleSize: summary.sampleSize)
                    }
                    if summary.presentCount < summary.sampleSize {
                        Text("Present in \(summary.presentCount) of \(summary.sampleSize)")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }
                .padding(.leading, 18)
                .padding(.bottom, 4)
            }
        }
    }

    private func topValueRow(field: String, value: LogFieldStatistics.ValueCount, sampleSize: Int) -> some View {
        let fraction = sampleSize > 0 ? Double(value.count) / Double(sampleSize) : 0
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(value.value.isEmpty ? "(empty)" : value.value)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(value.value)
                Spacer(minLength: 2)
                Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                Button {
                    explorer.addFilter(field: field, value: value.value, negated: false)
                } label: {
                    Image(systemName: "plus.magnifyingglass").font(.system(size: 10))
                }
                .buttonStyle(.borderless)
                .help("Filter for value")
                Button {
                    explorer.addFilter(field: field, value: value.value, negated: true)
                } label: {
                    Image(systemName: "minus.magnifyingglass").font(.system(size: 10))
                }
                .buttonStyle(.borderless)
                .help("Filter out value")
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    Capsule().fill(Theme.accent).frame(width: max(2, geometry.size.width * fraction))
                }
            }
            .frame(height: 3)
        }
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Text(title.uppercased())
                .font(Theme.sectionTitle)
                .tracking(0.6)
                .foregroundStyle(Theme.textSecondary)
            Text("\(count)")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(Theme.textTertiary)
        }
    }
}
