import DockerCore
import SwiftUI

/// The far-left column of host badges, like a cluster hotbar.
struct HostRailView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            ForEach(model.hosts) { host in
                if let session = model.session(for: host.id) {
                    HostBadgeButton(host: host, session: session, isSelected: host.id == model.selectedHostID)
                }
            }

            Button {
                model.hostEditor = .add
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(Theme.textSecondary)
                    .frame(width: 38, height: 38)
                    .background(
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(Theme.textTertiary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Add an SSH host")

            Spacer()
        }
        .padding(.top, 14)
        .frame(width: 64)
        .frame(maxHeight: .infinity)
        // A color background extends under the title bar by default; keep the rail below it.
        .background(Theme.rail, ignoresSafeAreaEdges: [])
    }
}

private struct HostBadgeButton: View {
    @Environment(AppModel.self) private var model
    let host: DockerHostConfiguration
    let session: HostSession
    let isSelected: Bool
    @State private var isHovering = false

    var body: some View {
        Button {
            model.select(hostID: host.id)
        } label: {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Theme.badgeColor(host.badgeColor).gradient)
                    .frame(width: 38, height: 38)
                    .overlay(
                        Text(host.initials)
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11)
                            .strokeBorder(isSelected ? Color.white.opacity(0.85) : .clear, lineWidth: 2)
                            .padding(-3)
                    )
                    .opacity(isSelected || isHovering ? 1 : 0.78)

                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Theme.rail, lineWidth: 2))
                    .offset(x: 4, y: 4)
            }
            .frame(maxWidth: .infinity)
            .overlay(alignment: .leading) {
                Capsule()
                    .fill(Theme.accent)
                    .frame(width: 3, height: isSelected ? 26 : 0)
                    .animation(.easeOut(duration: 0.15), value: isSelected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("\(host.name) — \(statusText)")
        .contextMenu {
            if session.state.isConnected {
                Button("Reconnect") { Task { await session.reconnect() } }
                Button("Disconnect") { Task { await session.disconnect() } }
            } else {
                Button("Connect") {
                    model.select(hostID: host.id)
                    Task { await session.connect() }
                }
            }
            if !host.isLocal {
                Divider()
                Button("Edit…") { model.hostEditor = .edit(host) }
                Button("Remove", role: .destructive) { model.remove(hostID: host.id) }
            }
        }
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
        case .connected: "Connected"
        case .connecting: "Connecting"
        case .failed: "Connection failed"
        case .disconnected: "Disconnected"
        }
    }
}
