import DockerCore
import SwiftUI

/// Live, colored container output with search, timestamps and auto-scroll.
struct ContainerLogsTab: View {
    let session: HostSession
    let containerID: String
    @State private var model = ContainerLogsModel()
    @State private var showsExport = false

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            logView
            statusBar
        }
        .task(id: streamKey) {
            await startStreaming()
        }
        .onDisappear { model.stop() }
    }

    /// Restarts the stream when the container is restarted or the connection is replaced.
    private var streamKey: String {
        let details = session.details[containerID]
        return "\(containerID)|\(details?.state.startedAt?.timeIntervalSince1970 ?? 0)|\(session.api != nil)"
    }

    private func startStreaming() async {
        guard let api = session.api else { return }
        if session.details[containerID] == nil {
            await session.reloadDetails(of: containerID)
        }
        let tty = session.details[containerID]?.config.tty ?? false
        model.start(api: api, containerID: containerID, tty: tty)
    }

    private var toolbar: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            FilterField(text: $model.query, prompt: "Search logs…")
            Toggle(isOn: $model.showsTimestamps) {
                Image(systemName: "clock")
            }
            .toggleStyle(.button)
            .help("Show timestamps")
            Toggle(isOn: $model.autoScroll) {
                Image(systemName: "arrow.down.to.line")
            }
            .toggleStyle(.button)
            .help("Follow new output")
            Button {
                model.clear()
            } label: {
                Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .help("Clear")
            Button {
                Task { await startStreaming() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Reload the last \(model.tail) lines")
            Button {
                showsExport = true
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .buttonStyle(.borderless)
            .help("Save the logs of a period to a .log file")
            .sheet(isPresented: $showsExport) {
                LogExportSheet(session: session, containerID: containerID)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Theme.header)
    }

    private var logView: some View {
        let lines = model.visibleLines
        let query = model.query.trimmingCharacters(in: .whitespaces)
        return ScrollViewReader { proxy in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        LogLineView(line: line, query: query, showsTimestamp: model.showsTimestamps)
                    }
                    Color.clear
                        .frame(height: 1)
                        .id(Self.bottomID)
                }
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(hex: 0x15171A))
            .overlay {
                if lines.isEmpty {
                    Text(emptyMessage(query: query))
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            .onChange(of: model.lines.last?.id) {
                if model.autoScroll {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
            .onChange(of: model.autoScroll) { _, follow in
                if follow {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
        }
    }

    private var statusBar: some View {
        HStack(spacing: 6) {
            switch model.status {
            case .streaming:
                Circle().fill(Theme.success).frame(width: 6, height: 6)
                Text("Streaming")
            case .ended:
                Circle().fill(Theme.neutral).frame(width: 6, height: 6)
                Text("Stream ended — the container is not running")
            case let .failed(message):
                Circle().fill(Theme.danger).frame(width: 6, height: 6)
                Text(message).lineLimit(1).truncationMode(.tail).help(message)
            case .idle:
                Text("Waiting for the connection")
            }
            Spacer()
            if !model.query.isEmpty {
                Text("\(model.visibleLines.count) of \(model.lines.count) lines")
            } else {
                Text("\(model.lines.count) lines")
            }
            if model.droppedLineCount > 0 {
                Text("· \(model.droppedLineCount) older lines dropped")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Theme.header)
    }

    private func emptyMessage(query: String) -> String {
        if !query.isEmpty { return "No lines match “\(query)”" }
        return model.status == .streaming ? "Waiting for output…" : "No output"
    }

    private static let bottomID = "logs-bottom"
}

private struct LogLineView: View {
    let line: ContainerLogsModel.Line
    let query: String
    let showsTimestamp: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Rectangle()
                .fill(line.stream == .stderr ? Theme.danger.opacity(0.7) : .clear)
                .frame(width: 2)
            if showsTimestamp {
                Text(line.timestamp.map { Self.timestampFormat.format($0) } ?? "")
                    .foregroundStyle(Theme.textTertiary)
                    .frame(width: 92, alignment: .leading)
            }
            Text(query.isEmpty ? line.attributed : ANSIAttributedString.highlight(line.attributed, matching: query))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(.system(size: 11.5, design: .monospaced))
        .padding(.trailing, 12)
        .padding(.vertical, 0.5)
    }

    private static let timestampFormat = Date.FormatStyle()
        .hour(.twoDigits(amPM: .omitted))
        .minute(.twoDigits)
        .second(.twoDigits)
        .secondFraction(.fractional(3))
}
