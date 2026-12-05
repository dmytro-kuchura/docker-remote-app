import DockerCore
import Observation
import SwiftUI

/// Sections of the workspace sidebar.
enum NavigationItem: String, Hashable, CaseIterable, Identifiable {
    case overview, containers, stacks, logs, images, volumes, networks

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .containers: "Containers"
        case .stacks: "Compose Stacks"
        case .logs: "Log Explorer"
        case .images: "Images"
        case .volumes: "Volumes"
        case .networks: "Networks"
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "gauge.with.dots.needle.33percent"
        case .containers: "shippingbox"
        case .stacks: "square.stack.3d.up"
        case .logs: "text.magnifyingglass"
        case .images: "opticaldisc"
        case .volumes: "externaldrive"
        case .networks: "network"
        }
    }
}

/// Tabs of the container inspector.
enum InspectorTab: String, Hashable, CaseIterable, Identifiable {
    case details = "Details"
    case logs = "Logs"

    var id: Self { self }
}

/// What the host editor sheet is editing.
enum HostEditorRequest: Identifiable {
    case add
    case edit(DockerHostConfiguration)

    var id: String {
        switch self {
        case .add: "add"
        case let .edit(host): host.id.uuidString
        }
    }
}

/// App-wide state: the saved hosts, one session per host, and what the window shows.
@Observable
final class AppModel {
    private(set) var hosts: [DockerHostConfiguration]
    private(set) var sessions: [UUID: HostSession] = [:]
    /// The log explorer of each host, kept while the user switches sections.
    private(set) var logExplorers: [UUID: LogExplorerModel] = [:]
    private(set) var selectedHostID: UUID = DockerHostConfiguration.localID
    /// The selected sidebar section, remembered across launches.
    var navigation: NavigationItem = AppModel.savedNavigation {
        didSet { UserDefaults.standard.set(navigation.rawValue, forKey: Self.navigationKey) }
    }
    var inspectedContainerID: String?
    var inspectorTab: InspectorTab = .details
    var hostEditor: HostEditorRequest?
    /// Set when saved hosts cannot be read or written.
    var storageError: String?

    private static let navigationKey = "workspace.navigation"

    private static var savedNavigation: NavigationItem {
        UserDefaults.standard.string(forKey: navigationKey).flatMap(NavigationItem.init(rawValue:)) ?? .containers
    }

    let tunnelManager = SSHTunnelManager()
    private let store: HostConfigurationStore?
    private var hasStarted = false

    init() {
        let store = try? HostConfigurationStore.applicationSupport(
            directoryName: Bundle.main.bundleIdentifier ?? "RemoteDockerApp"
        )
        self.store = store
        var saved: [DockerHostConfiguration] = []
        if let store {
            do {
                saved = try store.load()
            } catch {
                storageError = "Saved hosts could not be loaded: \(error.localizedDescription)"
            }
        } else {
            storageError = "The Application Support folder is not available; hosts will not be saved."
        }
        hosts = [.local] + saved
        for host in hosts {
            sessions[host.id] = HostSession(configuration: host, tunnelManager: tunnelManager)
            logExplorers[host.id] = LogExplorerModel()
        }
    }

    var activeSession: HostSession {
        sessions[selectedHostID] ?? sessions[DockerHostConfiguration.localID]!
    }

    func session(for hostID: UUID) -> HostSession? {
        sessions[hostID]
    }

    /// Connects to the local engine on first launch.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        select(hostID: DockerHostConfiguration.localID)
    }

    func select(hostID: UUID) {
        guard sessions[hostID] != nil else { return }
        if hostID != selectedHostID {
            inspectedContainerID = nil
        }
        selectedHostID = hostID
        for (id, session) in sessions {
            session.setActive(id == hostID)
        }
        let session = activeSession
        if session.state == .disconnected {
            Task { await session.connect() }
        }
    }

    // MARK: - Hosts

    /// Adds a new host or applies edits to an existing one, then selects it.
    func save(host: DockerHostConfiguration) {
        if let index = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[index] = host
            if let session = sessions[host.id] {
                Task { await session.update(configuration: host) }
            }
        } else {
            hosts.append(host)
            sessions[host.id] = HostSession(configuration: host, tunnelManager: tunnelManager)
            logExplorers[host.id] = LogExplorerModel()
        }
        persist()
        select(hostID: host.id)
    }

    func remove(hostID: UUID) {
        guard hostID != DockerHostConfiguration.localID else { return }
        logExplorers.removeValue(forKey: hostID)?.stop()
        if let session = sessions.removeValue(forKey: hostID) {
            Task { await session.disconnect() }
        }
        hosts.removeAll { $0.id == hostID }
        persist()
        if selectedHostID == hostID {
            select(hostID: DockerHostConfiguration.localID)
        }
    }

    private func persist() {
        guard let store else { return }
        do {
            try store.save(hosts)
            storageError = nil
        } catch {
            storageError = "Hosts could not be saved: \(error.localizedDescription)"
        }
    }

    // MARK: - Inspector

    func inspect(containerID: String, tab: InspectorTab? = nil) {
        inspectedContainerID = containerID
        if let tab {
            inspectorTab = tab
        }
    }

    // MARK: - Log explorer

    func logExplorer(for hostID: UUID) -> LogExplorerModel? {
        logExplorers[hostID]
    }

    /// Opens the log explorer of the selected host on the given containers.
    func exploreLogs(containerIDs: Set<String>) {
        guard !containerIDs.isEmpty, let explorer = logExplorers[selectedHostID] else { return }
        explorer.setSelection(containerIDs)
        navigation = .logs
    }

    /// Ends every SSH process synchronously; called while the app terminates.
    func terminateTunnels() {
        tunnelManager.terminateAllSynchronously()
    }
}
