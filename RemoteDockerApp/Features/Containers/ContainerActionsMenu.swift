import DockerCore
import SwiftUI

/// Lifecycle, inspect and remove commands for one or more containers.
///
/// Used both as the row context menu and as the row's trailing `…` menu.
struct ContainerActionsMenu: View {
    @Environment(AppModel.self) private var model
    let session: HostSession
    let containerIDs: Set<String>
    let onRemove: (Set<String>) -> Void

    private var states: [ContainerState] {
        session.containers.filter { containerIDs.contains($0.id) }.map(\.state)
    }

    var body: some View {
        let states = self.states
        let canStart = states.contains { $0.isStopped }
        let canStop = states.contains { $0.isActive || $0 == .paused }
        let canPause = states.contains { $0 == .running }
        let canResume = states.contains { $0 == .paused }

        Button("Start", systemImage: "play.fill") { run(.start) }
            .disabled(!canStart)
        Button("Stop", systemImage: "stop.fill") { run(.stop) }
            .disabled(!canStop)
        Button("Restart", systemImage: "arrow.clockwise") { run(.restart) }
            .disabled(states.isEmpty)
        if canResume {
            Button("Resume", systemImage: "playpause.fill") { run(.unpause) }
        } else {
            Button("Pause", systemImage: "pause.fill") { run(.pause) }
                .disabled(!canPause)
        }

        Divider()

        if containerIDs.count == 1, let id = containerIDs.first {
            Button("Inspect", systemImage: "info.circle") {
                model.inspect(containerID: id, tab: .details)
            }
            Button("View Logs", systemImage: "text.alignleft") {
                model.inspect(containerID: id, tab: .logs)
            }
            Button("Copy ID", systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(id, forType: .string)
            }
            Divider()
        }

        Button(containerIDs.count > 1 ? "Explore Logs of \(containerIDs.count) Containers" : "Explore Logs", systemImage: "text.magnifyingglass") {
            model.exploreLogs(containerIDs: containerIDs)
        }
        .disabled(states.isEmpty)

        Divider()

        Button(containerIDs.count > 1 ? "Remove \(containerIDs.count) Containers…" : "Remove…", systemImage: "trash", role: .destructive) {
            onRemove(containerIDs)
        }
        .disabled(states.isEmpty)
    }

    private func run(_ action: ContainerAction) {
        let ids = Array(containerIDs)
        Task { await session.perform(action, on: ids) }
    }
}

/// Confirms container removal, force-removing running containers when the user agrees.
struct ContainerRemovalAlert: ViewModifier {
    let session: HostSession
    @Binding var pendingIDs: Set<String>?

    func body(content: Content) -> some View {
        content.alert(
            title,
            isPresented: Binding(get: { pendingIDs != nil }, set: { if !$0 { pendingIDs = nil } }),
            presenting: pendingIDs
        ) { ids in
            Button("Remove", role: .destructive) {
                let running = session.containers.contains { ids.contains($0.id) && !$0.state.isStopped }
                Task { await session.removeContainers(Array(ids), force: running) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { ids in
            let names = session.containers.filter { ids.contains($0.id) }.map(\.name).sorted()
            let running = session.containers.contains { ids.contains($0.id) && !$0.state.isStopped }
            Text(names.prefix(8).joined(separator: ", ") + (names.count > 8 ? " and \(names.count - 8) more" : "")
                + (running ? "\n\nRunning containers will be stopped and removed." : "")
                + "\nAnonymous volumes are kept.")
        }
    }

    private var title: String {
        let count = pendingIDs?.count ?? 0
        return count == 1 ? "Remove this container?" : "Remove \(count) containers?"
    }
}

extension View {
    func containerRemovalAlert(session: HostSession, pendingIDs: Binding<Set<String>?>) -> some View {
        modifier(ContainerRemovalAlert(session: session, pendingIDs: pendingIDs))
    }
}
