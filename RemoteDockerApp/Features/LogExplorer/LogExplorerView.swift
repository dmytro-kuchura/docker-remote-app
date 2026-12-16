import DockerCore
import SwiftUI

/// Kibana Discover for container logs: pick containers, query, see the histogram and documents.
struct LogExplorerView: View {
    @Environment(AppModel.self) private var appModel
    let session: HostSession

    var body: some View {
        if let explorer = appModel.logExplorer(for: session.id) {
            LogExplorerContent(session: session, explorer: explorer)
        }
    }
}

private struct LogExplorerContent: View {
    let session: HostSession
    @Bindable var explorer: LogExplorerModel

    var body: some View {
        HStack(spacing: 0) {
            LogExplorerSidebar(session: session, explorer: explorer)
                .frame(width: 250)
            Rectangle().fill(Theme.border).frame(width: 1)
            VStack(spacing: 0) {
                LogQueryBar(session: session, explorer: explorer)
                if !explorer.filters.isEmpty {
                    LogFilterBar(explorer: explorer)
                }
                if explorer.selectedContainerIDs.isEmpty {
                    ContentUnavailableView(
                        "No Containers Selected",
                        systemImage: "shippingbox",
                        description: Text("Pick the containers to search in the list on the left.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    LogHistogramSection(explorer: explorer)
                    Rectangle().fill(Theme.border).frame(height: 1)
                    LogDocumentList(session: session, explorer: explorer)
                }
                LogExplorerStatusBar(explorer: explorer)
            }
        }
        .onAppear { explorer.applyDefaultSelection(from: session.containers) }
        .onChange(of: runningIDs) { explorer.applyDefaultSelection(from: session.containers) }
        .task(id: loadKey) {
            // Coalesces quick changes, such as ticking several containers in a row.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            explorer.load(session: session)
        }
        .task(id: explorer.queryText) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            explorer.applyQuery()
        }
        .onDisappear { explorer.stop() }
    }

    private var runningIDs: Set<String> {
        Set(session.containers.filter { $0.state.isActive }.map(\.id))
    }

    /// Everything that requires fetching the logs again.
    private var loadKey: LoadKey {
        LoadKey(
            containerIDs: explorer.selectedContainerIDs,
            // A restarted container starts a new stream.
            startTimes: explorer.selectedContainerIDs.map { session.details[$0]?.state.startedAt ?? .distantPast },
            range: explorer.timeRange,
            isLive: explorer.isLive,
            linesPerContainer: explorer.linesPerContainer,
            isConnected: session.api != nil,
            reloadToken: explorer.reloadToken
        )
    }

    private struct LoadKey: Hashable {
        let containerIDs: Set<String>
        let startTimes: [Date]
        let range: LogTimeRange
        let isLive: Bool
        let linesPerContainer: Int
        let isConnected: Bool
        let reloadToken: Int
    }
}

// MARK: - Query bar

private struct LogQueryBar: View {
    let session: HostSession
    @Bindable var explorer: LogExplorerModel
    @FocusState private var isFocused: Bool
    @State private var showsHelp = false
    @State private var showsExport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                queryField
                timeRangeMenu
                Toggle(isOn: $explorer.isLive) {
                    Label("Live", systemImage: explorer.isLive && !explorer.timeRange.isFixed ? "dot.radiowaves.left.and.right" : "pause.circle")
                }
                .toggleStyle(.button)
                .disabled(explorer.timeRange.isFixed)
                .help(explorer.timeRange.isFixed ? "A fixed time range cannot follow new output" : "Follow new output")
                Button {
                    explorer.applyQuery()
                    explorer.reloadToken += 1
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .help("Fetch the logs again")
                Button {
                    showsExport = true
                } label: {
                    Label("Download", systemImage: "square.and.arrow.down")
                }
                .help("Save the logs of a period to a .log file")
                .sheet(isPresented: $showsExport) {
                    LogExportSheet(session: session, explorer: explorer)
                }
            }
            if let error = explorer.queryError {
                Label(error.description, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.danger)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }

    private var queryField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            TextField("Search: error AND NOT container:db, level >= warn, \"timed out\", status:5*", text: $explorer.queryText)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .focused($isFocused)
                .onSubmit { explorer.applyQuery() }
                .onExitCommand { explorer.queryText = "" }
            if !explorer.queryText.isEmpty {
                Button {
                    explorer.queryText = ""
                    explorer.applyQuery()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear the query")
            }
            Button {
                showsHelp.toggle()
            } label: {
                Image(systemName: "questionmark.circle")
                    .foregroundStyle(Theme.textSecondary)
            }
            .buttonStyle(.plain)
            .help("Query syntax")
            .popover(isPresented: $showsHelp, arrowEdge: .bottom) {
                LogQueryHelp()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.content, in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6).strokeBorder(borderColor, lineWidth: 1)
        )
    }

    private var borderColor: Color {
        if explorer.queryError != nil { return Theme.danger.opacity(0.8) }
        return isFocused ? Theme.accent.opacity(0.8) : Theme.border
    }

    private var timeRangeMenu: some View {
        Menu {
            Section("Time range") {
                ForEach(LogTimeRange.presets, id: \.title) { preset in
                    Button {
                        explorer.selectPreset(preset.range)
                    } label: {
                        if explorer.timeRange == preset.range {
                            Label(preset.title, systemImage: "checkmark")
                        } else {
                            Text(preset.title)
                        }
                    }
                }
            }
            Section("Lines per container") {
                Picker("Lines per container", selection: $explorer.linesPerContainer) {
                    ForEach(LogExplorerModel.linesPerContainerChoices, id: \.self) { count in
                        Text(count.formatted()).tag(count)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        } label: {
            Label(explorer.timeRange.title, systemImage: "calendar")
        }
        .fixedSize()
        .help("Time range and how many lines to read from each container")
    }
}

private struct LogQueryHelp: View {
    private let rows: [(String, String)] = [
        ("timeout", "Text anywhere in the line, any case"),
        ("\"connection reset\"", "An exact phrase"),
        ("conn*reset   /5\\d\\d/", "Wildcards and regular expressions"),
        ("level:error", "A field value (exact; * wildcards)"),
        ("level:(error OR fatal)", "Several values of one field"),
        ("level >= warn", "Severity range (also numbers: ms > 500)"),
        ("user_id:*", "The field exists"),
        ("a AND b, a OR b, NOT a, -a", "Combine; terms side by side are ANDed"),
        ("container, service, project, image, stream, level, message", "Built-in fields"),
        ("fields.level", "A parsed field a built-in one hides"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Query syntax")
                .font(.system(size: 13, weight: .semibold))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(rows, id: \.0) { example, meaning in
                    GridRow {
                        Text(example)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(Theme.accent)
                        Text(meaning)
                            .font(.system(size: 11.5))
                            .foregroundStyle(Theme.textSecondary)
                    }
                }
            }
            Text("JSON lines and key=value pairs become fields. Keywords AND, OR, NOT must be uppercase.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.textTertiary)
        }
        .padding(14)
        .frame(width: 520)
    }
}

// MARK: - Filters

private struct LogFilterBar: View {
    @Bindable var explorer: LogExplorerModel

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(explorer.filters) { filter in
                    pill(filter)
                }
                Button("Clear all") { explorer.filters = [] }
                    .buttonStyle(.borderless)
                    .font(.system(size: 11))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.never)
        .background(Theme.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }

    private func pill(_ filter: LogFilter) -> some View {
        let tint = filter.negated ? Theme.danger : Theme.success
        return Menu {
            Button(filter.isEnabled ? "Disable" : "Enable") { update(filter) { $0.isEnabled.toggle() } }
            Button(filter.negated ? "Include Results" : "Exclude Results") { update(filter) { $0.negated.toggle() } }
            Divider()
            Button("Remove", role: .destructive) { explorer.removeFilter(filter) }
        } label: {
            HStack(spacing: 4) {
                if filter.negated {
                    Text("NOT").font(.system(size: 10, weight: .bold))
                }
                Text("\(filter.field): ").font(.system(size: 11, weight: .medium))
                    + Text(filter.value).font(.system(size: 11, design: .monospaced))
            }
            .lineLimit(1)
            .strikethrough(!filter.isEnabled)
            .foregroundStyle(filter.isEnabled ? Theme.textPrimary : Theme.textTertiary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(filter.isEnabled ? 0.16 : 0.05), in: Capsule())
            .overlay(Capsule().strokeBorder(tint.opacity(filter.isEnabled ? 0.6 : 0.2), lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("\(filter.negated ? "Excludes" : "Keeps") records where \(filter.field) is \(filter.value)")
    }

    private func update(_ filter: LogFilter, _ change: (inout LogFilter) -> Void) {
        guard let index = explorer.filters.firstIndex(where: { $0.id == filter.id }) else { return }
        change(&explorer.filters[index])
    }
}

// MARK: - Status bar

private struct LogExplorerStatusBar: View {
    let explorer: LogExplorerModel

    var body: some View {
        HStack(spacing: 8) {
            if explorer.isStreaming {
                Circle().fill(Theme.success).frame(width: 6, height: 6)
                Text("Live")
            } else if explorer.isLoading {
                ProgressView().controlSize(.mini)
                Text("Loading…")
            } else {
                Circle().fill(Theme.neutral).frame(width: 6, height: 6)
                Text(explorer.loadedAt.map { "Loaded \($0.formatted(date: .omitted, time: .standard))" } ?? "Idle")
            }
            let failures = explorer.failures
            if !failures.isEmpty {
                Label("\(failures.count) failed", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(Theme.danger)
                    .help(failures.map { "\($0.name): \($0.message)" }.joined(separator: "\n"))
            }
            Spacer()
            Text("\(explorer.visible.count.formatted()) of \(explorer.buffer.records.count.formatted()) records")
            Text("· \(explorer.sources.count) containers")
            if explorer.buffer.droppedCount > 0 {
                Text("· \(explorer.buffer.droppedCount.formatted()) older dropped")
                    .help("Only the newest \(LogExplorerModel.capacity.formatted()) records are kept")
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Theme.header)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }
}
