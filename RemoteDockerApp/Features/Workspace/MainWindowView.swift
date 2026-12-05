import DockerCore
import SwiftUI

/// Host rail on the far left, then the sidebar, content and inspector of the selected host.
struct MainWindowView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        HStack(spacing: 0) {
            // The rail and its divider stop below the title bar, so the window buttons sit on
            // one even strip (sidebar colored) instead of straddling the rail edge.
            HStack(spacing: 0) {
                HostRailView()
                Rectangle().fill(Theme.border).frame(width: 1)
            }
            .background(Theme.sidebar.ignoresSafeArea())
            WorkspaceView(session: model.activeSession)
                .id(model.selectedHostID)
        }
        .background(Theme.content)
        .sheet(item: $model.hostEditor) { request in
            HostEditorSheet(request: request)
        }
        .onAppear { model.start() }
    }
}

/// The navigation split view for one host.
struct WorkspaceView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(session: session)
                .navigationSplitViewColumnWidth(min: 200, ideal: 232, max: 320)
        } detail: {
            DetailView(session: session)
                .inspector(isPresented: inspectorPresented) {
                    if let containerID = model.inspectedContainerID {
                        ContainerInspectorView(session: session, containerID: containerID)
                            .inspectorColumnWidth(min: 380, ideal: 500, max: 900)
                    }
                }
        }
        .navigationTitle(session.configuration.name)
        .navigationSubtitle(subtitle)
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(
            get: { model.inspectedContainerID != nil },
            set: { presented in
                if !presented { model.inspectedContainerID = nil }
            }
        )
    }

    private var subtitle: String {
        switch session.configuration.connection {
        case .local: "Local engine"
        case let .ssh(ssh): "ssh://\(ssh.destinationDescription)"
        }
    }
}

/// The selected section, or the connection state while the host is not connected.
private struct DetailView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession

    var body: some View {
        Group {
            switch session.state {
            case .connected:
                switch model.navigation {
                case .overview: DashboardView(session: session)
                case .containers: ContainersTableView(session: session)
                case .stacks: ComposeStacksView(session: session)
                case .logs: LogExplorerView(session: session)
                case .images: ImagesView(session: session)
                case .volumes: VolumesView(session: session)
                case .networks: NetworksView(session: session)
                }
            default:
                ConnectionStatusView(session: session)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.content)
        .overlay(alignment: .bottom) {
            ErrorBanner(session: session)
        }
    }
}

/// Connecting, failed and disconnected states.
struct ConnectionStatusView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession

    var body: some View {
        VStack(spacing: 14) {
            switch session.state {
            case let .connecting(message):
                ProgressView()
                    .controlSize(.large)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textSecondary)
            case let .failed(message):
                Image(systemName: "bolt.horizontal.circle")
                    .font(.system(size: 40, weight: .light))
                    .foregroundStyle(Theme.danger)
                Text("Cannot connect to \(session.configuration.name)")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                Text(message)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 560)
                buttons
            case .disconnected:
                Image(systemName: "powerplug")
                    .font(.system(size: 36, weight: .light))
                    .foregroundStyle(Theme.textTertiary)
                Text("\(session.configuration.name) is disconnected")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                buttons
            case .connected:
                EmptyView()
            }
        }
        .padding(32)
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            Button("Connect") {
                Task { await session.connect() }
            }
            .keyboardShortcut(.defaultAction)
            if !session.configuration.isLocal {
                Button("Edit Host…") {
                    model.hostEditor = .edit(session.configuration)
                }
            }
        }
        .padding(.top, 4)
    }
}

/// A dismissible banner for failed user actions, hidden after a few seconds.
private struct ErrorBanner: View {
    @Bindable var session: HostSession

    var body: some View {
        if let message = session.actionError {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.danger)
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    session.actionError = nil
                } label: {
                    Image(systemName: "xmark")
                        .foregroundStyle(Theme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }
            .padding(12)
            .frame(maxWidth: 640)
            .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.danger.opacity(0.5), lineWidth: 1))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
            .padding(16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: message) {
                try? await Task.sleep(for: .seconds(10))
                if session.actionError == message {
                    withAnimation { session.actionError = nil }
                }
            }
        }
    }
}
