import AppKit
import DockerCore
import SwiftUI
import UniformTypeIdentifiers

/// Saves the logs of chosen containers over a chosen period to a `.log` file.
///
/// Reads straight from the Engine with no line limit, so the file holds the whole period even
/// when the explorer's buffer keeps only the newest records. Opened from the Log Explorer and
/// from a container's Logs tab in the inspector.
struct LogExportSheet: View {
    /// A query and filters the export can be narrowed by.
    struct Search {
        let query: LogQuery
        let filters: [LogFilter]
        /// Shown under the option, such as `level >= warn · NOT service: db`.
        let summary: String
    }

    @Environment(\.dismiss) private var dismiss
    let session: HostSession
    /// The containers the sheet opened with, restored by the selection button.
    private let initialContainerIDs: Set<String>
    private let initialSelectionTitle: String
    private let search: Search?
    @State private var model: LogExportModel
    @State private var containerFilter = ""

    init(
        session: HostSession,
        containerIDs: Set<String>,
        start: Date,
        end: Date,
        initialSelectionTitle: String,
        search: Search? = nil
    ) {
        self.session = session
        self.initialContainerIDs = containerIDs
        self.initialSelectionTitle = initialSelectionTitle
        self.search = search
        let model = LogExportModel(start: start, end: end, containerIDs: containerIDs)
        model.appliesSearch = search != nil
        _model = State(initialValue: model)
    }

    /// Starts from the explorer's containers, time range, query and filters.
    init(session: HostSession, explorer: LogExplorerModel) {
        let window = explorer.exportWindow()
        let search = explorer.searchSummary.map {
            Search(query: explorer.query, filters: explorer.filters.filter(\.isEnabled), summary: $0)
        }
        self.init(
            session: session,
            containerIDs: explorer.selectedContainerIDs,
            start: window.start,
            end: window.end,
            initialSelectionTitle: "Explorer Selection",
            search: search
        )
    }

    /// Starts from one container and the last hour.
    init(session: HostSession, containerID: String, now: Date = Date()) {
        self.init(
            session: session,
            containerIDs: [containerID],
            start: now.addingTimeInterval(-3_600),
            end: now,
            initialSelectionTitle: "This Container"
        )
    }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 0) {
            Text("Download Logs")
                .font(.system(size: 15, weight: .semibold))
                .padding(.bottom, 4)
            Text("Saves every line the containers wrote in the period to a .log file, merged in time order. The period is read from Docker in full, not only the lines loaded on screen.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 10)

            Form {
                Section("Period") {
                    DatePicker("From", selection: $model.start, displayedComponents: [.date, .hourAndMinute])
                    DatePicker("To", selection: $model.end, displayedComponents: [.date, .hourAndMinute])
                    LabeledContent("Last") {
                        HStack(spacing: 4) {
                            ForEach(LogExportModel.presets, id: \.title) { preset in
                                Button(preset.title) { model.selectLast(preset.seconds) }
                            }
                        }
                        .controlSize(.small)
                    }
                }
                Section {
                    containerList
                } header: {
                    HStack {
                        Text("Containers (\(model.containerIDs.count))")
                        Spacer()
                        Button(initialSelectionTitle) { model.containerIDs = initialContainerIDs }
                        Button("All") { model.containerIDs = Set(session.containers.map(\.id)) }
                        Button("None") { model.containerIDs = [] }
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                }
                Section("Format") {
                    Toggle("Timestamps", isOn: $model.format.includesTimestamps)
                    Toggle("Container names", isOn: $model.format.includesContainerNames)
                    Toggle("Mark stderr lines", isOn: $model.format.marksStderr)
                    Toggle("Keep terminal colors (ANSI codes)", isOn: $model.format.keepsANSI)
                    if let search {
                        Toggle(isOn: $model.appliesSearch) {
                            Text("Only lines matching the current search and filters")
                            Text(search.summary).font(.system(size: 11, design: .monospaced))
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .disabled(model.isExporting)

            footer
        }
        .padding(20)
        .frame(width: 560, height: 640)
        .onDisappear { model.cancel() }
    }

    // MARK: - Containers

    private var containers: [ContainerSummary] {
        let query = containerFilter.trimmingCharacters(in: .whitespaces)
        return session.containers
            .filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || ($0.composeProject ?? "").localizedCaseInsensitiveContains(query) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var containerList: some View {
        VStack(alignment: .leading, spacing: 6) {
            FilterField(text: $containerFilter, prompt: "Filter containers…")
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(containers) { container in
                        Toggle(isOn: binding(for: container.id)) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(container.state.isActive ? Theme.success : Theme.neutral)
                                    .frame(width: 6, height: 6)
                                Text(container.name)
                                    .lineLimit(1)
                                if let project = container.composeProject {
                                    Text(project)
                                        .foregroundStyle(Theme.textTertiary)
                                        .lineLimit(1)
                                }
                            }
                            .font(.system(size: 12))
                        }
                        .toggleStyle(.checkbox)
                    }
                }
            }
            .frame(height: 120)
        }
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding {
            model.containerIDs.contains(id)
        } set: { isOn in
            if isOn {
                model.containerIDs.insert(id)
            } else {
                model.containerIDs.remove(id)
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            status
                .font(.system(size: 11.5))
                .lineLimit(2)
            Spacer()
            switch model.phase {
            case .exporting:
                Button("Cancel") { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            case let .finished(url, _):
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            case .editing, .failed:
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Download…", action: chooseFileAndExport)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.validationMessage != nil || session.api == nil)
            }
        }
        .padding(.horizontal, 4)
        .padding(.top, 10)
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .editing:
            if let message = model.validationMessage {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Theme.warning)
            } else if session.api == nil {
                Label("Not connected to the Docker engine.", systemImage: "bolt.horizontal.circle")
                    .foregroundStyle(Theme.warning)
            } else {
                Text(" ")
            }
        case let .exporting(lines):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Writing… \(lines.formatted()) lines")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case let .finished(url, lines):
            Label("Saved \(lines.formatted()) lines to \(url.lastPathComponent)", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Theme.success)
                .help(url.path)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Theme.danger)
                .help(message)
        }
    }

    private func chooseFileAndExport() {
        model.reset()
        let names = session.containers.filter { model.containerIDs.contains($0.id) }.map(\.name)
        let panel = NSSavePanel()
        panel.title = "Download Logs"
        panel.allowedContentTypes = [.log]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.nameFieldStringValue = model.suggestedFileName(hostName: session.configuration.name, containerNames: names)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.run(session: session, query: search?.query, filters: search?.filters ?? [], to: url)
    }
}

extension LogExplorerModel {
    /// The query and enabled filters as one line, such as `level >= warn · NOT service: db`.
    var searchSummary: String? {
        var parts: [String] = []
        let text = query.text.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { parts.append(text) }
        for filter in filters where filter.isEnabled {
            parts.append("\(filter.negated ? "NOT " : "")\(filter.field): \(filter.value)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
