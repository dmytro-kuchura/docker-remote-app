import AppKit
import DockerCore
import SwiftUI

/// The matching records: one row per line, expandable into a field table with filter buttons.
struct LogDocumentList: View {
    @Environment(AppModel.self) private var appModel
    let session: HostSession
    @Bindable var explorer: LogExplorerModel

    var body: some View {
        let records = explorer.displayedRecords
        let highlights = explorer.query.highlightTerms
        let showsDate = spansSeveralDays
        ScrollView([.vertical]) {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                Section {
                    ForEach(records) { record in
                        LogDocumentRow(
                            record: record,
                            highlights: highlights,
                            showsDate: showsDate,
                            isExpanded: explorer.expandedRecordIDs.contains(record.id),
                            onToggle: { toggle(record.id) },
                            onFilter: { field, value, negated in explorer.addFilter(field: field, value: value, negated: negated) },
                            onOpenContainer: { appModel.inspect(containerID: record.source.containerID, tab: .logs) }
                        )
                    }
                    if explorer.visible.count > records.count {
                        Button("Show \(min(LogExplorerModel.pageSize, explorer.visible.count - records.count).formatted()) more of \((explorer.visible.count - records.count).formatted())") {
                            explorer.displayLimit += LogExplorerModel.pageSize
                        }
                        .controlSize(.small)
                        .padding(12)
                        .frame(maxWidth: .infinity)
                    }
                } header: {
                    header
                }
            }
        }
        .background(Theme.content)
        .overlay {
            if records.isEmpty {
                emptyState
            }
        }
    }

    private var header: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: 22)
            Button {
                explorer.sortNewestFirst.toggle()
            } label: {
                HStack(spacing: 3) {
                    Text("Time")
                    Image(systemName: explorer.sortNewestFirst ? "chevron.down" : "chevron.up")
                        .font(.system(size: 8, weight: .bold))
                }
            }
            .buttonStyle(.plain)
            .help(explorer.sortNewestFirst ? "Newest first" : "Oldest first")
            .frame(width: LogDocumentRow.timeWidth(showsDate: spansSeveralDays), alignment: .leading)
            Text("Container").frame(width: LogDocumentRow.containerWidth, alignment: .leading)
            Text("Level").frame(width: LogDocumentRow.levelWidth, alignment: .leading)
            Text("Message")
            Spacer()
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Theme.textSecondary)
        .padding(.vertical, 5)
        .background(Theme.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if explorer.isLoading || (explorer.isStreaming && explorer.buffer.records.isEmpty) {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(explorer.isStreaming ? "Waiting for output…" : "Loading logs…")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textTertiary)
            }
        } else if explorer.buffer.records.isEmpty {
            ContentUnavailableView(
                "No Log Lines",
                systemImage: "text.alignleft",
                description: Text("The selected containers wrote nothing in this time range.")
            )
        } else {
            ContentUnavailableView(
                "No Matching Lines",
                systemImage: "magnifyingglass",
                description: Text("Change the query or remove filters to see \(explorer.buffer.records.count.formatted()) lines.")
            )
        }
    }

    private var spansSeveralDays: Bool {
        let domain = explorer.histogramDomain()
        return domain.upperBound.timeIntervalSince(domain.lowerBound) > 86_400
            || !Calendar.current.isDate(domain.lowerBound, inSameDayAs: domain.upperBound)
    }

    private func toggle(_ id: Int) {
        if explorer.expandedRecordIDs.contains(id) {
            explorer.expandedRecordIDs.remove(id)
        } else {
            explorer.expandedRecordIDs.insert(id)
        }
    }
}

private struct LogDocumentRow: View {
    let record: LogRecord
    let highlights: [String]
    let showsDate: Bool
    let isExpanded: Bool
    let onToggle: () -> Void
    let onFilter: (_ field: String, _ value: String, _ negated: Bool) -> Void
    let onOpenContainer: () -> Void

    static let containerWidth: CGFloat = 150
    static let levelWidth: CGFloat = 56
    static func timeWidth(showsDate: Bool) -> CGFloat { showsDate ? 150 : 96 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            summary
            if isExpanded {
                LogRecordDetails(record: record, onFilter: onFilter, onOpenContainer: onOpenContainer)
                    .padding(.leading, 22)
                    .padding(.trailing, 12)
                    .padding(.bottom, 10)
            }
        }
        .background(isExpanded ? Theme.surface : .clear)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.separator).frame(height: 1)
        }
    }

    private var summary: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 22)
            Text(record.timestamp.formatted(showsDate ? Self.dateTimeFormat : Self.timeFormat))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: Self.timeWidth(showsDate: showsDate), alignment: .leading)
            HStack(spacing: 5) {
                Circle().fill(ContainerColor.color(for: record.source.containerName)).frame(width: 7, height: 7)
                Text(record.source.containerName)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 11))
            .foregroundStyle(Theme.textPrimary)
            .frame(width: Self.containerWidth - 8, alignment: .leading)
            .padding(.trailing, 8)
            .help(record.source.containerName)
            LogLevelBadge(level: record.level, stream: record.stream)
                .frame(width: Self.levelWidth, alignment: .leading)
            Text(messageText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .lineLimit(isExpanded ? nil : 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
    }

    private var messageText: AttributedString {
        var text = ANSIAttributedString.make(from: record.displayText)
        for term in highlights {
            text = ANSIAttributedString.highlight(text, matching: term)
        }
        return text
    }

    private static let timeFormat = Date.FormatStyle()
        .hour(.twoDigits(amPM: .omitted))
        .minute(.twoDigits)
        .second(.twoDigits)
        .secondFraction(.fractional(3))

    private static let dateTimeFormat = Date.FormatStyle()
        .month(.abbreviated)
        .day(.twoDigits)
        .hour(.twoDigits(amPM: .omitted))
        .minute(.twoDigits)
        .second(.twoDigits)
        .secondFraction(.fractional(3))
}

/// Severity as a small colored label; stderr lines without a level are marked as such.
struct LogLevelBadge: View {
    let level: LogLevel
    let stream: LogStreamKind

    var body: some View {
        if level == .unknown {
            Text(stream == .stderr ? "stderr" : "—")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
        } else {
            Text(level.name.uppercased())
                .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                .foregroundStyle(color)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 3))
        }
    }

    private var color: Color {
        switch level {
        case .fatal, .error: LogLevelGroup.error.color
        case .warning: LogLevelGroup.warning.color
        case .info: LogLevelGroup.info.color
        case .debug, .trace, .unknown: LogLevelGroup.other.color
        }
    }
}

/// The expanded view of a record: its full text and every field, with filter buttons.
private struct LogRecordDetails: View {
    let record: LogRecord
    let onFilter: (_ field: String, _ value: String, _ negated: Bool) -> Void
    let onOpenContainer: () -> Void

    private var rows: [(field: String, value: String)] {
        var rows: [(field: String, value: String)] = [("@timestamp", record.timestamp.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true)))]
        for field in [LogField.container, .containerID, .image, .project, .service, .stream, .level] {
            if let value = record.value(for: field.rawValue) {
                rows.append((field.rawValue, value))
            }
        }
        for key in record.fields.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            rows.append((LogField.queryName(forParsed: key), record.fields[key] ?? ""))
        }
        return rows
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button("Copy Line", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(record.message, forType: .string)
                }
                Button("Container Logs", systemImage: "text.alignleft", action: onOpenContainer)
                    .help("Open the live logs of \(record.source.containerName) in the inspector")
            }
            .controlSize(.small)
            .buttonStyle(.borderless)

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
                ForEach(rows, id: \.field) { row in
                    GridRow(alignment: .firstTextBaseline) {
                        HStack(spacing: 2) {
                            filterButton("plus.magnifyingglass", help: "Filter for value") {
                                onFilter(row.field, row.value, false)
                            }
                            filterButton("minus.magnifyingglass", help: "Filter out value") {
                                onFilter(row.field, row.value, true)
                            }
                        }
                        .opacity(row.field == "@timestamp" ? 0 : 1)
                        .disabled(row.field == "@timestamp")
                        Text(row.field)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(Theme.textSecondary)
                        Text(row.value)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(Theme.textPrimary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    private func filterButton(_ systemImage: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textSecondary)
                .frame(width: 18, height: 16)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

/// A stable identity color per container name, so a container keeps its color across reloads
/// and selections (never assigned by position).
enum ContainerColor {
    private static let palette: [UInt32] = [
        0x3D90CE, 0x1FA2A0, 0x3F9F5A, 0xC9A227, 0xD9822B, 0xC2528F, 0x8A63D2, 0x5B6BD6,
    ]

    static func color(for name: String) -> Color {
        // FNV-1a: String.hashValue changes between launches.
        var hash: UInt32 = 2_166_136_261
        for byte in name.utf8 {
            hash = (hash ^ UInt32(byte)) &* 16_777_619
        }
        return Color(hex: palette[Int(hash % UInt32(palette.count))])
    }
}
