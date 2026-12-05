import AppKit
import DockerCore
import Observation

/// One aggregate CPU and memory reading of a host, for the overview charts.
nonisolated struct UsageSample: Identifiable, Hashable, Sendable {
    let date: Date
    /// Sum of container CPU in percent of one core.
    let cpuPercent: Double
    let memoryBytes: UInt64

    var id: Date { date }
}

/// The live connection to one Docker host and everything the app knows about it.
///
/// A session polls the container list every few seconds and, while its host is selected,
/// keeps one stats stream open per running container. Remote sessions run through an SSH
/// tunnel and reuse the same Unix socket client as the local engine.
@Observable
final class HostSession: Identifiable {
    enum ConnectionState: Equatable {
        case disconnected
        case connecting(String)
        case connected
        case failed(String)

        var isConnected: Bool { self == .connected }

        var isConnecting: Bool {
            if case .connecting = self { return true }
            return false
        }
    }

    private(set) var configuration: DockerHostConfiguration
    private(set) var state: ConnectionState = .disconnected
    private(set) var systemInfo: SystemInfo?
    private(set) var containers: [ContainerSummary] = []
    private(set) var details: [String: ContainerDetails] = [:]
    private(set) var usage: [String: ContainerResourceUsage] = [:]
    private(set) var images: [ImageSummary] = []
    private(set) var volumes: [VolumeSummary] = []
    private(set) var networks: [NetworkSummary] = []
    private(set) var history: [UsageSample] = []
    private(set) var isRefreshing = false
    private(set) var lastRefresh: Date?
    /// Containers with a lifecycle action in flight.
    private(set) var busyContainerIDs: Set<String> = []
    /// Images being removed.
    private(set) var busyImageIDs: Set<String> = []
    /// The latest failed user action, shown as a dismissible banner.
    var actionError: String?
    /// Where `~/.ssh/config` sends this host, for display.
    private(set) var resolvedRemoteHost: ResolvedSSHHost?
    private(set) var isActive = false

    private(set) var api: DockerEngineAPI?
    private let tunnelManager: SSHTunnelManager
    private var pollTask: Task<Void, Never>?
    private var statsStreams: [String: (token: UUID, task: Task<Void, Never>)] = [:]
    private var statsRetryAfter: [String: Date] = [:]
    private var detailsFetchedAt: [String: Date] = [:]
    /// Increases on every connect and disconnect, so late results of a superseded attempt are dropped.
    private var generation = 0

    private static let activePollInterval: Duration = .seconds(3)
    private static let backgroundPollInterval: Duration = .seconds(15)
    private static let historyLength = 120
    private static let detailsMaxAge: TimeInterval = 60

    var id: UUID { configuration.id }

    init(configuration: DockerHostConfiguration, tunnelManager: SSHTunnelManager) {
        self.configuration = configuration
        self.tunnelManager = tunnelManager
    }

    // MARK: - Connection

    func connect() async {
        if state.isConnecting { return }
        generation += 1
        let attempt = generation
        await teardown()
        state = .connecting("Connecting…")

        do {
            let socketPath = try await openSocket(attempt: attempt)
            guard attempt == generation else { return }
            state = .connecting("Contacting the Docker Engine…")

            let api = DockerEngineAPI(socketPath: socketPath)
            do {
                try await api.ping()
            } catch {
                throw await explainUnreachableEngine(error)
            }
            let info = try await api.info()
            guard attempt == generation else {
                await api.client.shutdown()
                return
            }
            self.api = api
            systemInfo = info
            state = .connected
            await refreshContainers()
            await refreshResources()
            startPolling()
        } catch is CancellationError {
            return
        } catch {
            guard attempt == generation else { return }
            await teardown()
            state = .failed(failureMessage(for: error))
        }
    }

    func disconnect() async {
        generation += 1
        await teardown()
        state = .disconnected
        systemInfo = nil
        containers = []
        details = [:]
        usage = [:]
        images = []
        volumes = []
        networks = []
        history = []
        detailsFetchedAt = [:]
        lastRefresh = nil
    }

    func reconnect() async {
        await disconnect()
        await connect()
    }

    /// Applies edited settings, reconnecting when the connection itself changed.
    func update(configuration newValue: DockerHostConfiguration) async {
        let connectionChanged = newValue.connection != configuration.connection
        configuration = newValue
        if connectionChanged, state != .disconnected {
            await reconnect()
        }
    }

    /// Selected sessions stream stats and poll quickly; others only poll slowly.
    func setActive(_ active: Bool) {
        guard active != isActive else { return }
        isActive = active
        if active {
            syncStatsStreams()
            if state.isConnected {
                Task { await refreshContainers() }
            }
        } else {
            stopAllStatsStreams()
        }
    }

    private func openSocket(attempt: Int) async throws -> String {
        switch configuration.connection {
        case let .local(explicitPath):
            if let explicitPath {
                return explicitPath
            }
            guard let located = DockerSocketLocator.locate() else {
                throw SessionError.noLocalEngine(DockerSocketLocator.candidatePaths())
            }
            return located

        case let .ssh(ssh):
            try ssh.validate()
            state = .connecting("Opening SSH tunnel to \(ssh.destinationDescription)…")
            resolvedRemoteHost = try? await SSHConfigResolver.resolve(ssh)
            return try await tunnelManager.openSocketTunnel(hostID: id, configuration: ssh) { [weak self] termination in
                Task { @MainActor in
                    self?.tunnelDidTerminate(termination, attempt: attempt)
                }
            }
        }
    }

    private func tunnelDidTerminate(_ termination: SSHTunnelTermination, attempt: Int) {
        guard attempt == generation, state.isConnected || state.isConnecting else { return }
        generation += 1
        Task {
            await teardown()
            let detail = SSHTunnelError.exited(status: termination.exitStatus, diagnostics: termination.diagnostics)
            state = .failed("The SSH tunnel closed. " + failureMessage(for: detail))
        }
    }

    /// Adds what ssh reported to an Engine failure behind a tunnel, such as a permission
    /// error on the remote socket.
    private func explainUnreachableEngine(_ error: any Error) async -> any Error {
        guard case let .ssh(ssh) = configuration.connection else { return error }
        try? await Task.sleep(for: .milliseconds(200))
        let diagnostics = await tunnelManager.diagnostics(hostID: id)
        var message = "The SSH tunnel is up, but the Docker Engine at \(ssh.remoteSocketPath) did not answer."
        if !diagnostics.isEmpty {
            message += "\n\(diagnostics)"
        }
        if diagnostics.localizedCaseInsensitiveContains("permission denied") {
            message += "\nMake sure the SSH user may use the Docker socket (for example, is in the docker group)."
        }
        return SessionError.remoteEngineUnreachable(message)
    }

    private func teardown() async {
        pollTask?.cancel()
        pollTask = nil
        stopAllStatsStreams()
        let api = self.api
        self.api = nil
        busyContainerIDs = []
        if let api {
            await api.client.shutdown()
        }
        if configuration.connection.isRemote {
            await tunnelManager.closeAll(hostID: id)
        }
    }

    // MARK: - Polling

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                let interval = self?.isActive == true ? Self.activePollInterval : Self.backgroundPollInterval
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled, self.state.isConnected else { return }
                tick += 1
                await self.refreshContainers()
                if tick.isMultiple(of: 5) || !self.isActive {
                    await self.refreshResources()
                }
            }
        }
    }

    /// Reloads the container list, inspects new or changed containers and syncs stats streams.
    func refreshContainers() async {
        guard let api, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            let list = try await api.containers()
            guard self.api != nil else { return }
            containers = list
            await refreshDetails(of: list, using: api)
            syncStatsStreams()
            recordHistorySample()
            lastRefresh = Date()
        } catch {
            handleRefreshError(error)
        }
    }

    /// Reloads host info, images, volumes and networks.
    func refreshResources() async {
        guard let api else { return }
        do {
            async let info = api.info()
            async let images = api.images()
            async let volumes = api.volumes()
            async let networks = api.networks()
            let (newInfo, newImages, newVolumes, newNetworks) = try await (info, images, volumes, networks)
            guard self.api != nil else { return }
            systemInfo = newInfo
            self.images = newImages
            self.volumes = newVolumes
            self.networks = newNetworks
        } catch {
            handleRefreshError(error)
        }
    }

    /// Re-inspects one container now, for the inspector.
    func reloadDetails(of containerID: String) async {
        guard let api else { return }
        do {
            details[containerID] = try await api.inspectContainer(id: containerID)
            detailsFetchedAt[containerID] = Date()
        } catch DockerClientError.engine(status: 404, _) {
            details[containerID] = nil
        } catch {
            handleRefreshError(error)
        }
    }

    private func refreshDetails(of list: [ContainerSummary], using api: DockerEngineAPI) async {
        let now = Date()
        let ids = Set(list.map(\.id))
        details = details.filter { ids.contains($0.key) }
        detailsFetchedAt = detailsFetchedAt.filter { ids.contains($0.key) }

        let stale = list.filter { container in
            guard let known = details[container.id], let fetched = detailsFetchedAt[container.id] else { return true }
            return known.state.status != container.state || now.timeIntervalSince(fetched) > Self.detailsMaxAge
        }.map(\.id)

        // Inspect in small batches so a host with many containers is not flooded.
        for batch in stride(from: 0, to: stale.count, by: 8).map({ Array(stale[$0..<min($0 + 8, stale.count)]) }) {
            let fetched = await withTaskGroup(of: (String, ContainerDetails?).self) { group in
                for id in batch {
                    group.addTask { (id, try? await api.inspectContainer(id: id)) }
                }
                var results: [String: ContainerDetails] = [:]
                for await (id, value) in group {
                    if let value { results[id] = value }
                }
                return results
            }
            for (id, value) in fetched {
                details[id] = value
                detailsFetchedAt[id] = now
            }
        }
    }

    private func handleRefreshError(_ error: any Error) {
        guard state.isConnected, !(error is CancellationError) else { return }
        switch error as? DockerClientError {
        case .socketUnavailable, .connectionClosed, .timedOut:
            generation += 1
            Task {
                await teardown()
                state = .failed("Lost the connection to the Docker Engine. \(Self.describe(error))")
            }
        default:
            break
        }
    }

    private func recordHistorySample() {
        let sample = UsageSample(
            date: Date(),
            cpuPercent: usage.values.reduce(0) { $0 + $1.cpuPercent },
            memoryBytes: usage.values.reduce(0) { $0 + $1.memoryUsage }
        )
        history.append(sample)
        if history.count > Self.historyLength {
            history.removeFirst(history.count - Self.historyLength)
        }
    }

    // MARK: - Live stats

    private func syncStatsStreams() {
        guard let api, isActive else {
            stopAllStatsStreams()
            return
        }
        let running = Set(containers.filter { $0.state == .running }.map(\.id))
        for (id, stream) in statsStreams where !running.contains(id) {
            stream.task.cancel()
            statsStreams[id] = nil
        }
        usage = usage.filter { running.contains($0.key) }
        statsRetryAfter = statsRetryAfter.filter { running.contains($0.key) }

        let hostMemory = systemInfo?.memoryTotal ?? 0
        for id in running where statsStreams[id] == nil {
            if let retry = statsRetryAfter[id], retry > Date() { continue }
            let token = UUID()
            let task = Task { [weak self] in
                do {
                    for try await stats in api.containerStats(id: id) {
                        guard let self else { return }
                        self.usage[id] = StatsCalculator.usage(from: stats, hostMemory: hostMemory)
                    }
                } catch {
                    // The stream ends when the container stops or the connection drops;
                    // the next refresh decides whether to reopen it.
                }
                self?.statsStreamEnded(id: id, token: token)
            }
            statsStreams[id] = (token, task)
        }
    }

    private func statsStreamEnded(id: String, token: UUID) {
        guard statsStreams[id]?.token == token else { return }
        statsStreams[id] = nil
        statsRetryAfter[id] = Date().addingTimeInterval(5)
    }

    private func stopAllStatsStreams() {
        for stream in statsStreams.values {
            stream.task.cancel()
        }
        statsStreams = [:]
        statsRetryAfter = [:]
        usage = [:]
    }

    // MARK: - Actions

    func perform(_ action: ContainerAction, on ids: [String]) async {
        await run(on: ids, verb: action.displayName.lowercased()) { api, id in
            try await api.perform(action, containerID: id)
        }
    }

    func removeContainers(_ ids: [String], force: Bool) async {
        await run(on: ids, verb: "remove") { api, id in
            try await api.removeContainer(id: id, force: force)
        }
    }

    private func run(
        on ids: [String],
        verb: String,
        _ operation: @escaping @Sendable (DockerEngineAPI, String) async throws -> Void
    ) async {
        guard let api, !ids.isEmpty else { return }
        let names = Dictionary(uniqueKeysWithValues: containers.map { ($0.id, $0.name) })
        busyContainerIDs.formUnion(ids)
        let failures = await withTaskGroup(of: String?.self) { group in
            for id in ids {
                group.addTask {
                    do {
                        try await operation(api, id)
                        return nil
                    } catch {
                        return "\(names[id] ?? String(id.prefix(12))): \(Self.describe(error))"
                    }
                }
            }
            var failures: [String] = []
            for await failure in group {
                if let failure { failures.append(failure) }
            }
            return failures
        }
        busyContainerIDs.subtract(ids)
        if !failures.isEmpty {
            actionError = "Could not \(verb) \(failures.count == 1 ? "container" : "\(failures.count) containers"):\n"
                + failures.sorted().joined(separator: "\n")
        }
        for id in ids {
            detailsFetchedAt[id] = nil
        }
        await refreshContainers()
    }

    /// Removes images one after another (they may share layers) and reports every failure at once.
    ///
    /// Without `force`, an image with several tags cannot be deleted by ID, so each of its tags
    /// is removed instead; the image goes with its last tag.
    func removeImages(_ images: [ImageSummary], force: Bool) async {
        guard let api, !images.isEmpty else { return }
        busyImageIDs.formUnion(images.map(\.id))
        var failures: [String] = []
        for image in images {
            let label = image.repoTags.first ?? image.shortID
            do {
                if !force, image.repoTags.count > 1 {
                    for tag in image.repoTags {
                        try await api.removeImage(id: tag)
                    }
                } else {
                    try await api.removeImage(id: image.id, force: force)
                }
            } catch DockerClientError.engine(status: 404, _) {
                // Already gone, for example removed together with a parent image.
            } catch {
                failures.append("\(label): \(Self.describe(error))")
            }
            busyImageIDs.remove(image.id)
        }
        busyImageIDs = []
        if !failures.isEmpty {
            let removed = images.count - failures.count
            actionError = "Removed \(removed) of \(images.count) images. Could not remove:\n" + failures.joined(separator: "\n")
        }
        await refreshResources()
    }

    func removeVolume(_ volume: VolumeSummary) async {
        await runResourceAction("remove volume \(volume.name)") { api in
            try await api.removeVolume(name: volume.name)
        }
    }

    func removeNetwork(_ network: NetworkSummary) async {
        await runResourceAction("remove network \(network.name)") { api in
            try await api.removeNetwork(id: network.id)
        }
    }

    private func runResourceAction(_ description: String, _ operation: (DockerEngineAPI) async throws -> Void) async {
        guard let api else { return }
        do {
            try await operation(api)
        } catch {
            actionError = "Could not \(description): \(Self.describe(error))"
        }
        await refreshResources()
    }

    /// Opens a published port in the browser. Remote ports are first forwarded over SSH to a
    /// local port, so they work even when the server only listens on its loopback interface.
    func openPort(_ port: PortMapping) async {
        guard let publicPort = port.publicPort else { return }
        switch configuration.connection {
        case .local:
            open(scheme: port.preferredScheme, port: publicPort)
        case let .ssh(ssh):
            let bindAddress = port.ip ?? ""
            let target = ["", "0.0.0.0", "::"].contains(bindAddress) ? "127.0.0.1" : bindAddress
            do {
                let localPort = try await tunnelManager.forwardPort(
                    hostID: id,
                    configuration: ssh,
                    remoteHost: target,
                    remotePort: publicPort
                )
                open(scheme: port.preferredScheme, port: localPort)
            } catch {
                actionError = "Could not forward port \(publicPort) from \(ssh.host): \(Self.describe(error))"
            }
        }
    }

    private func open(scheme: String, port: Int) {
        guard let url = URL(string: "\(scheme)://localhost:\(port)") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Errors

    /// The error text plus advice for common SSH failures, such as a key the server rejects.
    private func failureMessage(for error: any Error) -> String {
        let message = Self.describe(error)
        guard case let .ssh(ssh) = configuration.connection, let sshError = error as? SSHTunnelError else {
            return message
        }
        let diagnostics: String
        switch sshError {
        case let .exited(_, text), let .timedOut(text): diagnostics = text
        default: diagnostics = ""
        }
        guard let hint = SSHTroubleshooting.hint(for: diagnostics, configuration: ssh) else { return message }
        return message + "\n\n" + hint
    }

    enum SessionError: LocalizedError {
        case noLocalEngine([String])
        case remoteEngineUnreachable(String)

        var errorDescription: String? {
            switch self {
            case let .noLocalEngine(paths):
                "No Docker Engine socket was found. Start Docker Desktop, OrbStack, Colima or Rancher Desktop.\n"
                    + "Looked in: " + paths.joined(separator: ", ")
            case let .remoteEngineUnreachable(message):
                message
            }
        }
    }

    nonisolated static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
    }
}
