import DockerCore
import SwiftUI

// MARK: - Images

nonisolated struct ImageRow: Identifiable, Hashable, Sendable {
    let id: String
    let repository: String
    let tag: String
    let shortID: String
    let size: UInt64
    let created: Date
    let containerCount: Int
    let summary: ImageSummary
}

struct ImagesView: View {
    let session: HostSession
    @State private var filterText = ""
    @State private var sortOrder = [KeyPathComparator(\ImageRow.repository)]
    @State private var selection: Set<ImageRow.ID> = []
    @State private var pendingRemoval: [ImageRow]?

    var body: some View {
        let rows = visibleRows
        let selectedRows = rows.filter { selection.contains($0.id) }
        VStack(spacing: 0) {
            ResourceHeaderBar(title: "Images", count: rows.count, filterText: $filterText, prompt: "Filter by repository, tag or ID…") {
                if !selectedRows.isEmpty {
                    Button(role: .destructive) {
                        pendingRemoval = selectedRows
                    } label: {
                        Label("Remove \(selectedRows.count)", systemImage: "trash")
                    }
                    .controlSize(.small)
                    .disabled(!session.busyImageIDs.isEmpty)
                    .help("Remove the selected images (⌫)")
                }
                Text(ResourceFormatting.bytes(session.images.reduce(0) { $0 + $1.size }))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                RefreshButton(isRefreshing: false) { Task { await session.refreshResources() } }
            }
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Repository", value: \.repository) { row in
                    HStack(spacing: 6) {
                        if session.busyImageIDs.contains(row.id) {
                            ProgressView().controlSize(.mini)
                        }
                        Text(row.repository)
                            .font(Theme.cellTitle)
                            .foregroundStyle(row.repository == "<none>" ? Theme.textTertiary : Theme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .padding(.vertical, 3)
                    .help(row.summary.repoTags.isEmpty ? row.id : row.summary.repoTags.joined(separator: "\n"))
                }
                .width(min: 200, ideal: 320)
                TableColumn("Tag", value: \.tag) { row in
                    HStack(spacing: 4) {
                        PillBadge(text: row.tag, tint: row.tag == "<none>" ? Theme.textTertiary : Theme.accent)
                        if row.summary.repoTags.count > 1 {
                            Text("+\(row.summary.repoTags.count - 1)")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                .width(min: 80, ideal: 120)
                TableColumn("Image ID", value: \.shortID) { row in
                    Text(row.shortID).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                }
                .width(min: 100, ideal: 110)
                TableColumn("In use", value: \.containerCount) { row in
                    Text(row.containerCount > 0 ? "\(row.containerCount)" : "—")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(row.containerCount > 0 ? Theme.textPrimary : Theme.textTertiary)
                }
                .width(min: 50, ideal: 60)
                TableColumn("Size", value: \.size) { row in
                    Text(ResourceFormatting.bytes(row.size)).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.textPrimary)
                }
                .width(min: 70, ideal: 80)
                TableColumn("Created", value: \.created) { row in
                    Text(ResourceFormatting.age(from: row.created) + " ago").font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                .width(min: 80, ideal: 100)
            }
            .contextMenu(forSelectionType: ImageRow.ID.self) { ids in
                let targets = rows.filter { ids.contains($0.id) }
                if targets.count == 1, let row = targets.first {
                    Button("Copy ID", systemImage: "doc.on.doc") { copy(row.id) }
                    Divider()
                }
                if !targets.isEmpty {
                    Button(targets.count == 1 ? "Remove Image…" : "Remove \(targets.count) Images…", systemImage: "trash", role: .destructive) {
                        pendingRemoval = targets
                    }
                    .disabled(!session.busyImageIDs.isEmpty)
                }
                Divider()
                Button("Select Unused Images", systemImage: "checklist") {
                    selection = Set(rows.filter { $0.containerCount == 0 }.map(\.id))
                }
            }
            .onDeleteCommand {
                if !selectedRows.isEmpty, session.busyImageIDs.isEmpty {
                    pendingRemoval = selectedRows
                }
            }
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
        }
        .alert(removalTitle, isPresented: removalPresented, presenting: pendingRemoval) { targets in
            Button("Remove", role: .destructive) { remove(targets, force: false) }
            Button("Force Remove", role: .destructive) { remove(targets, force: true) }
            Button("Cancel", role: .cancel) {}
        } message: { targets in
            Text(removalMessage(targets))
        }
    }

    private var removalPresented: Binding<Bool> {
        Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } })
    }

    private var removalTitle: String {
        guard let targets = pendingRemoval else { return "" }
        if targets.count == 1, let row = targets.first {
            return "Remove image \(row.repository):\(row.tag)?"
        }
        return "Remove \(targets.count) images?"
    }

    private func removalMessage(_ targets: [ImageRow]) -> String {
        let names = targets.map { $0.repository == "<none>" ? $0.shortID : "\($0.repository):\($0.tag)" }
        var lines = [names.prefix(8).joined(separator: "\n") + (names.count > 8 ? "\n…and \(names.count - 8) more" : "")]
        lines.append("Frees up to \(ResourceFormatting.bytes(targets.reduce(0) { $0 + $1.size })) (shared layers stay while other images use them).")
        let inUse = targets.filter { $0.containerCount > 0 }.count
        if inUse > 0 {
            lines.append("\(inUse) of them are used by containers: Remove fails for those; Force Remove untags them when only stopped containers use them.")
        }
        return lines.joined(separator: "\n\n")
    }

    private func remove(_ targets: [ImageRow], force: Bool) {
        let images = targets.map(\.summary)
        selection.subtract(targets.map(\.id))
        Task { await session.removeImages(images, force: force) }
    }

    private var visibleRows: [ImageRow] {
        let usage = Dictionary(grouping: session.containers, by: \.imageID).mapValues(\.count)
        let query = filterText.trimmingCharacters(in: .whitespaces).lowercased()
        return session.images.map { image in
            let reference = image.primaryReference
            return ImageRow(
                id: image.id,
                repository: reference.repository,
                tag: reference.tag,
                shortID: image.shortID,
                size: image.size,
                created: image.created,
                containerCount: usage[image.id] ?? image.containers ?? 0,
                summary: image
            )
        }
        .filter { query.isEmpty || "\($0.repository):\($0.tag) \($0.shortID) \($0.summary.repoTags.joined(separator: " "))".lowercased().contains(query) }
        .sorted(using: sortOrder)
    }
}

// MARK: - Volumes

nonisolated struct VolumeRow: Identifiable, Hashable, Sendable {
    let id: String
    let driver: String
    let mountpoint: String
    let stack: String
    let usedBy: [String]
    let created: Date
    let summary: VolumeSummary

    var usedByCount: Int { usedBy.count }
}

struct VolumesView: View {
    let session: HostSession
    @State private var filterText = ""
    @State private var sortOrder = [KeyPathComparator(\VolumeRow.id)]
    @State private var selection: Set<VolumeRow.ID> = []
    @State private var pendingRemoval: VolumeRow?

    var body: some View {
        let rows = visibleRows
        VStack(spacing: 0) {
            ResourceHeaderBar(title: "Volumes", count: rows.count, filterText: $filterText, prompt: "Filter by name, stack or container…") {
                RefreshButton(isRefreshing: false) { Task { await session.refreshResources() } }
            }
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.id) { row in
                    Text(row.id)
                        .font(Theme.cellTitle)
                        .foregroundStyle(Theme.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.vertical, 3)
                        .help(row.id)
                }
                .width(min: 200, ideal: 300)
                TableColumn("Stack", value: \.stack) { row in
                    Text(row.stack.isEmpty ? "—" : row.stack)
                        .font(.system(size: 12))
                        .foregroundStyle(row.stack.isEmpty ? Theme.textTertiary : Theme.textSecondary)
                }
                .width(min: 80, ideal: 120)
                TableColumn("Used by", value: \.usedByCount) { row in
                    Text(row.usedBy.isEmpty ? "unused" : row.usedBy.joined(separator: ", "))
                        .font(.system(size: 12))
                        .foregroundStyle(row.usedBy.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                        .lineLimit(1)
                        .help(row.usedBy.joined(separator: "\n"))
                }
                .width(min: 100, ideal: 180)
                TableColumn("Driver", value: \.driver) { row in
                    Text(row.driver).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                .width(min: 50, ideal: 60)
                TableColumn("Mountpoint", value: \.mountpoint) { row in
                    Text(row.mountpoint)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(row.mountpoint)
                }
                .width(min: 120, ideal: 240)
                TableColumn("Created", value: \.created) { row in
                    Text(row.summary.createdAt.map { ResourceFormatting.age(from: $0) + " ago" } ?? "—")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                .width(min: 80, ideal: 90)
            }
            .contextMenu(forSelectionType: VolumeRow.ID.self) { ids in
                if ids.count == 1, let row = rows.first(where: { $0.id == ids.first }) {
                    Button("Copy Mountpoint", systemImage: "doc.on.doc") { copy(row.mountpoint) }
                    Divider()
                    Button("Remove Volume…", systemImage: "trash", role: .destructive) { pendingRemoval = row }
                        .disabled(!row.usedBy.isEmpty)
                }
            }
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
        }
        .alert("Remove volume \(pendingRemoval?.id ?? "")?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { row in
            Button("Remove", role: .destructive) { Task { await session.removeVolume(row.summary) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("All data stored in the volume is deleted permanently.")
        }
    }

    private var visibleRows: [VolumeRow] {
        var users: [String: [String]] = [:]
        for container in session.containers {
            for mount in container.mounts where mount.type == "volume" {
                if let name = mount.name { users[name, default: []].append(container.name) }
            }
        }
        let query = filterText.trimmingCharacters(in: .whitespaces).lowercased()
        return session.volumes.map { volume in
            VolumeRow(
                id: volume.name,
                driver: volume.driver,
                mountpoint: volume.mountpoint,
                stack: volume.composeProject ?? "",
                usedBy: (users[volume.name] ?? []).sorted(),
                created: volume.createdAt ?? .distantPast,
                summary: volume
            )
        }
        .filter { query.isEmpty || "\($0.id) \($0.stack) \($0.usedBy.joined(separator: " "))".lowercased().contains(query) }
        .sorted(using: sortOrder)
    }
}

// MARK: - Networks

nonisolated struct NetworkRow: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let driver: String
    let scope: String
    let subnet: String
    let gateway: String
    let containerCount: Int
    let flags: String
    let summary: NetworkSummary
}

struct NetworksView: View {
    let session: HostSession
    @State private var filterText = ""
    @State private var sortOrder = [KeyPathComparator(\NetworkRow.name)]
    @State private var selection: Set<NetworkRow.ID> = []
    @State private var pendingRemoval: NetworkRow?

    var body: some View {
        let rows = visibleRows
        VStack(spacing: 0) {
            ResourceHeaderBar(title: "Networks", count: rows.count, filterText: $filterText, prompt: "Filter by name, driver or subnet…") {
                RefreshButton(isRefreshing: false) { Task { await session.refreshResources() } }
            }
            Table(rows, selection: $selection, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.name) { row in
                    HStack(spacing: 6) {
                        Text(row.name)
                            .font(Theme.cellTitle)
                            .foregroundStyle(Theme.textPrimary)
                        if row.summary.isPredefined {
                            PillBadge(text: "default")
                        }
                    }
                    .lineLimit(1)
                    .padding(.vertical, 3)
                }
                .width(min: 180, ideal: 260)
                TableColumn("Driver", value: \.driver) { row in
                    Text(row.driver).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                .width(min: 60, ideal: 80)
                TableColumn("Subnet", value: \.subnet) { row in
                    Text(row.subnet.isEmpty ? "—" : row.subnet).font(Theme.monoSmall).foregroundStyle(Theme.textPrimary)
                }
                .width(min: 110, ideal: 150)
                TableColumn("Gateway", value: \.gateway) { row in
                    Text(row.gateway.isEmpty ? "—" : row.gateway).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary)
                }
                .width(min: 90, ideal: 120)
                TableColumn("Containers", value: \.containerCount) { row in
                    Text("\(row.containerCount)")
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(row.containerCount > 0 ? Theme.textPrimary : Theme.textTertiary)
                }
                .width(min: 60, ideal: 80)
                TableColumn("Scope", value: \.scope) { row in
                    Text(row.scope).font(.system(size: 12)).foregroundStyle(Theme.textSecondary)
                }
                .width(min: 50, ideal: 60)
                TableColumn("Flags", value: \.flags) { row in
                    Text(row.flags).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
                }
                .width(min: 60, ideal: 110)
            }
            .contextMenu(forSelectionType: NetworkRow.ID.self) { ids in
                if ids.count == 1, let row = rows.first(where: { $0.id == ids.first }) {
                    Button("Copy ID", systemImage: "doc.on.doc") { copy(row.id) }
                    Divider()
                    Button("Remove Network…", systemImage: "trash", role: .destructive) { pendingRemoval = row }
                        .disabled(row.summary.isPredefined || row.containerCount > 0)
                }
            }
            .scrollContentBackground(.hidden)
            .alternatingRowBackgrounds(.disabled)
        }
        .alert("Remove network \(pendingRemoval?.name ?? "")?", isPresented: Binding(get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }), presenting: pendingRemoval) { row in
            Button("Remove", role: .destructive) { Task { await session.removeNetwork(row.summary) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Containers can no longer join this network.")
        }
    }

    private var visibleRows: [NetworkRow] {
        var counts: [String: Int] = [:]
        for container in session.containers {
            for name in container.networkNames { counts[name, default: 0] += 1 }
        }
        let query = filterText.trimmingCharacters(in: .whitespaces).lowercased()
        return session.networks.map { network in
            let flags = [network.isInternal ? "internal" : nil, network.isAttachable ? "attachable" : nil, network.enableIPv6 ? "IPv6" : nil]
                .compactMap { $0 }
                .joined(separator: ", ")
            return NetworkRow(
                id: network.id,
                name: network.name,
                driver: network.driver,
                scope: network.scope,
                subnet: network.subnets.compactMap(\.subnet).joined(separator: ", "),
                gateway: network.subnets.compactMap(\.gateway).joined(separator: ", "),
                containerCount: counts[network.name] ?? 0,
                flags: flags,
                summary: network
            )
        }
        .filter { query.isEmpty || "\($0.name) \($0.driver) \($0.subnet)".lowercased().contains(query) }
        .sorted(using: sortOrder)
    }
}

private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
