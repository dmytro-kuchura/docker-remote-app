import DockerCore
import SwiftUI

/// The slide-over drawer for one container: header, quick actions, and Details / Logs tabs.
struct ContainerInspectorView: View {
    @Environment(AppModel.self) private var model
    let session: HostSession
    let containerID: String
    @State private var pendingRemoval: Set<String>?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            if let summary = session.containers.first(where: { $0.id == containerID }) {
                header(summary)
                Picker("Tab", selection: $model.inspectorTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
                .background(Theme.header)
                Rectangle().fill(Theme.border).frame(height: 1)

                switch model.inspectorTab {
                case .details:
                    ContainerDetailsTab(session: session, summary: summary)
                case .logs:
                    ContainerLogsTab(session: session, containerID: containerID)
                        .id(containerID)
                }
            } else {
                ContentUnavailableView(
                    "Container Not Found",
                    systemImage: "shippingbox",
                    description: Text("It may have been removed.")
                )
            }
        }
        .background(Theme.content)
        .task(id: containerID) {
            await session.reloadDetails(of: containerID)
        }
        .containerRemovalAlert(session: session, pendingIDs: $pendingRemoval)
    }

    private func header(_ summary: ContainerSummary) -> some View {
        let busy = session.busyContainerIDs.contains(summary.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(summary.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Theme.textPrimary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(summary.image)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textSecondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button {
                    model.inspectedContainerID = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless)
                .keyboardShortcut(.cancelAction)
                .help("Close inspector")
            }
            HStack(spacing: 6) {
                StatusIndicatorView(
                    state: summary.state,
                    health: session.details[summary.id]?.state.health?.status ?? summary.health,
                    isBusy: busy
                )
                Spacer()
                actionButton("play.fill", "Start", enabled: summary.state.isStopped && !busy) { run(.start) }
                actionButton("stop.fill", "Stop", enabled: !summary.state.isStopped && !busy) { run(.stop) }
                actionButton("arrow.clockwise", "Restart", enabled: !busy) { run(.restart) }
                if summary.state == .paused {
                    actionButton("playpause.fill", "Resume", enabled: !busy) { run(.unpause) }
                } else {
                    actionButton("pause.fill", "Pause", enabled: summary.state == .running && !busy) { run(.pause) }
                }
                actionButton("trash", "Remove", enabled: !busy, tint: Theme.danger) {
                    pendingRemoval = [summary.id]
                }
            }
        }
        .padding(14)
        .background(Theme.header)
    }

    private func actionButton(
        _ systemImage: String,
        _ title: String,
        enabled: Bool,
        tint: Color = Theme.textSecondary,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(enabled ? tint : Theme.textTertiary)
                .frame(width: 26, height: 22)
                .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 5))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(title)
    }

    private func run(_ action: ContainerAction) {
        Task { await session.perform(action, on: [containerID]) }
    }
}
