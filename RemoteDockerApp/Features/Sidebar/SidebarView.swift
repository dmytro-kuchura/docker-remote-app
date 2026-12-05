import DockerCore
import SwiftUI

/// Environment header and the collapsible navigation sections.
struct SidebarView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession
    @SceneStorage("sidebar.workloadsExpanded") private var workloadsExpanded = true
    @SceneStorage("sidebar.resourcesExpanded") private var resourcesExpanded = true

    var body: some View {
        VStack(spacing: 0) {
            SidebarHeader(session: session)
            List(selection: selection) {
                row(.overview, count: nil)
                Section("Workloads", isExpanded: $workloadsExpanded) {
                    row(.containers, count: session.state.isConnected ? session.containers.count : nil)
                    row(.stacks, count: session.state.isConnected ? composeProjectCount : nil)
                    row(.logs, count: nil)
                }
                Section("Resources", isExpanded: $resourcesExpanded) {
                    row(.images, count: session.state.isConnected ? session.images.count : nil)
                    row(.volumes, count: session.state.isConnected ? session.volumes.count : nil)
                    row(.networks, count: session.state.isConnected ? session.networks.count : nil)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
        .background(Theme.sidebar)
    }

    private var selection: Binding<NavigationItem?> {
        Binding(
            get: { model.navigation },
            set: { item in
                if let item { model.navigation = item }
            }
        )
    }

    private var composeProjectCount: Int {
        Set(session.containers.compactMap(\.composeProject)).count
    }

    private func row(_ item: NavigationItem, count: Int?) -> some View {
        HStack {
            Label(item.title, systemImage: item.systemImage)
            Spacer()
            if let count {
                Text("\(count)")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
            }
        }
        .tag(item)
    }
}

private struct SidebarHeader: View {
    let session: HostSession

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6)
                .fill(Theme.badgeColor(session.configuration.badgeColor).gradient)
                .frame(width: 26, height: 26)
                .overlay(
                    Text(session.configuration.initials)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                )
            VStack(alignment: .leading, spacing: 2) {
                Text(session.configuration.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Circle().fill(statusColor).frame(width: 6, height: 6)
                    Text(statusText)
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textSecondary)
                        .lineLimit(1)
                }
                if let capacity {
                    Text(capacity)
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(Theme.textTertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
        .help(helpText)
    }

    private var statusColor: Color {
        switch session.state {
        case .connected: Theme.success
        case .connecting: Theme.caution
        case .failed: Theme.danger
        case .disconnected: Theme.neutral
        }
    }

    private var statusText: String {
        switch session.state {
        case .connected:
            return session.systemInfo.map { "Docker \($0.serverVersion)" } ?? "Connected"
        case .connecting: return "Connecting…"
        case .failed: return "Connection failed"
        case .disconnected: return "Disconnected"
        }
    }

    private var capacity: String? {
        guard session.state.isConnected, let info = session.systemInfo else { return nil }
        return "\(info.cpuCount) CPUs · \(ResourceFormatting.bytes(info.memoryTotal)) · \(info.architecture)"
    }

    private var helpText: String {
        var lines = [session.configuration.name]
        if let resolved = session.resolvedRemoteHost {
            lines.append("\(resolved.user)@\(resolved.hostname):\(resolved.port)")
        }
        if let info = session.systemInfo {
            lines.append("\(info.operatingSystem) · \(info.architecture) · kernel \(info.kernelVersion)")
        }
        return lines.joined(separator: "\n")
    }
}
