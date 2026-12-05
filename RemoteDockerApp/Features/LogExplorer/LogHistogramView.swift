import Charts
import DockerCore
import SwiftUI

/// Severity groups of the histogram. Debug, trace and undetected levels share "Other" so the
/// chart keeps four distinguishable colors.
enum LogLevelGroup: String, CaseIterable, Identifiable {
    case error = "Error"
    case warning = "Warning"
    case info = "Info"
    case other = "Other"

    var id: Self { self }

    init(_ level: LogLevel) {
        switch level {
        case .fatal, .error: self = .error
        case .warning: self = .warning
        case .info: self = .info
        case .debug, .trace, .unknown: self = .other
        }
    }

    /// Checked for separation on the dark content surface (dataviz validator, CVD and normal vision).
    var color: Color {
        switch self {
        case .error: Color(hex: 0xE5534B)
        case .warning: Color(hex: 0xE3B341)
        case .info: Color(hex: 0x3D90CE)
        case .other: Color(hex: 0xB4BAC0)
        }
    }

    func count(in bucket: LogHistogram.Bucket) -> Int {
        LogLevel.allCases.filter { LogLevelGroup($0) == self }.reduce(0) { $0 + bucket.count($1) }
    }
}

/// Hit count, interval and the histogram, with drag-to-zoom.
struct LogHistogramSection: View {
    @Bindable var explorer: LogExplorerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(explorer.visible.count.formatted())
                    .font(.system(size: 15, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Theme.textPrimary)
                Text(explorer.visible.count == 1 ? "hit" : "hits")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                if let histogram = explorer.histogram {
                    Text("· per \(Self.describe(interval: histogram.interval))")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.textTertiary)
                }
                Spacer()
                if explorer.timeRange.isFixed {
                    Button {
                        explorer.resetZoom()
                    } label: {
                        Label("Reset zoom", systemImage: "arrow.uturn.backward")
                    }
                    .controlSize(.small)
                }
                legend
            }
            if let histogram = explorer.histogram {
                LogHistogramChart(histogram: histogram, domain: explorer.histogramDomain()) { start, end in
                    explorer.zoom(to: start, end)
                }
                .frame(height: 96)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(Theme.content)
    }

    private var legend: some View {
        HStack(spacing: 10) {
            ForEach(LogLevelGroup.allCases) { group in
                HStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2).fill(group.color).frame(width: 8, height: 8)
                    Text(group.rawValue)
                }
            }
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.textSecondary)
    }

    static func describe(interval: TimeInterval) -> String {
        switch interval {
        case ..<1: "\(Int((interval * 1000).rounded())) ms"
        case ..<60: "\(Int(interval)) s"
        case ..<3_600: "\(Int(interval / 60)) min"
        case ..<86_400: "\(Int(interval / 3_600)) h"
        default: "\(Int(interval / 86_400)) d"
        }
    }
}

/// Stacked bars of record counts by severity. Hover shows a bucket's counts; dragging across
/// the plot zooms into the selected span.
private struct LogHistogramChart: View {
    let histogram: LogHistogram
    let domain: ClosedRange<Date>
    let onZoom: (Date, Date) -> Void

    @State private var hoveredBucket: LogHistogram.Bucket?
    @State private var dragRange: ClosedRange<CGFloat>?

    private struct Segment: Identifiable {
        let id: String
        let start: Date
        let end: Date
        let low: Int
        let high: Int
        let group: LogLevelGroup
    }

    private var segments: [Segment] {
        // A gap of about 15% between neighbouring bars.
        let gap = histogram.interval * 0.15
        var result: [Segment] = []
        for bucket in histogram.buckets where bucket.total > 0 {
            var low = 0
            for group in LogLevelGroup.allCases {
                let count = group.count(in: bucket)
                guard count > 0 else { continue }
                result.append(Segment(
                    id: "\(bucket.start.timeIntervalSinceReferenceDate)-\(group.rawValue)",
                    start: bucket.start,
                    end: bucket.end.addingTimeInterval(-gap),
                    low: low,
                    high: low + count,
                    group: group
                ))
                low += count
            }
        }
        return result
    }

    var body: some View {
        Chart {
            ForEach(segments) { segment in
                RectangleMark(
                    xStart: .value("Start", segment.start),
                    xEnd: .value("End", segment.end),
                    yStart: .value("Records", segment.low),
                    yEnd: .value("Records", segment.high)
                )
                .foregroundStyle(segment.group.color)
                .opacity(hoveredBucket == nil || hoveredBucket?.start == segment.start ? 1 : 0.45)
            }
        }
        .chartXScale(domain: domain)
        .chartYScale(domain: 0...max(1, histogram.maximumTotal))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 8)) { _ in
                AxisGridLine().foregroundStyle(Theme.separator)
                AxisValueLabel().foregroundStyle(Theme.textTertiary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(Theme.separator)
                AxisValueLabel().foregroundStyle(Theme.textTertiary)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plotAnchor = proxy.plotFrame {
                    let plot = geometry[plotAnchor]
                    ZStack(alignment: .topLeading) {
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case let .active(location):
                                    hoveredBucket = bucket(at: location.x - plot.minX, proxy: proxy)
                                case .ended:
                                    hoveredBucket = nil
                                }
                            }
                            .gesture(dragGesture(plot: plot, proxy: proxy))
                        if let dragRange {
                            Rectangle()
                                .fill(Theme.accent.opacity(0.18))
                                .overlay(Rectangle().strokeBorder(Theme.accent.opacity(0.7), lineWidth: 1))
                                .frame(width: dragRange.upperBound - dragRange.lowerBound, height: plot.height)
                                .offset(x: dragRange.lowerBound, y: plot.minY)
                                .allowsHitTesting(false)
                        } else if let hoveredBucket {
                            tooltip(for: hoveredBucket)
                                .fixedSize()
                                .offset(x: tooltipX(for: hoveredBucket, plot: plot, proxy: proxy), y: plot.minY)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
        }
        .accessibilityLabel("Log records over time by severity")
    }

    private func bucket(at x: CGFloat, proxy: ChartProxy) -> LogHistogram.Bucket? {
        guard let date: Date = proxy.value(atX: x) else { return nil }
        return histogram.buckets.first { $0.start <= date && date < $0.end && $0.total > 0 }
    }

    private func dragGesture(plot: CGRect, proxy: ChartProxy) -> some Gesture {
        DragGesture(minimumDistance: 4)
            .onChanged { value in
                let start = min(max(value.startLocation.x, plot.minX), plot.maxX)
                let current = min(max(value.location.x, plot.minX), plot.maxX)
                dragRange = min(start, current)...max(start, current)
                hoveredBucket = nil
            }
            .onEnded { _ in
                defer { dragRange = nil }
                guard let range = dragRange, range.upperBound - range.lowerBound > 4,
                      let start: Date = proxy.value(atX: range.lowerBound - plot.minX),
                      let end: Date = proxy.value(atX: range.upperBound - plot.minX)
                else { return }
                onZoom(start, end)
            }
    }

    private func tooltipX(for bucket: LogHistogram.Bucket, plot: CGRect, proxy: ChartProxy) -> CGFloat {
        let x = (proxy.position(forX: bucket.end) ?? 0) + plot.minX + 8
        // Flip to the left of the bar near the right edge.
        return x + 170 > plot.maxX ? max(plot.minX, x - 190) : x
    }

    private func tooltip(for bucket: LogHistogram.Bucket) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(timeLabel(bucket))
                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            ForEach(LogLevelGroup.allCases) { group in
                let count = group.count(in: bucket)
                if count > 0 {
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(group.color).frame(width: 7, height: 7)
                        Text(group.rawValue)
                        Spacer(minLength: 12)
                        Text(count.formatted()).monospacedDigit()
                    }
                }
            }
            Text("Drag to zoom")
                .foregroundStyle(Theme.textTertiary)
        }
        .font(.system(size: 10.5))
        .foregroundStyle(Theme.textSecondary)
        .padding(8)
        .frame(minWidth: 140)
        .background(Theme.surfaceRaised, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.border, lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
    }

    private func timeLabel(_ bucket: LogHistogram.Bucket) -> String {
        let style: Date.FormatStyle = histogram.interval < 60
            ? .dateTime.hour().minute().second()
            : (histogram.interval < 86_400 ? .dateTime.month(.abbreviated).day().hour().minute() : .dateTime.month(.abbreviated).day())
        return "\(bucket.start.formatted(style)) – \(bucket.end.formatted(style))"
    }
}
