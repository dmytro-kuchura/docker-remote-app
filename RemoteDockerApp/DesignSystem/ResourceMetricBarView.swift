import SwiftUI

/// A usage figure with a thin bar underneath, as in the CPU and Memory columns.
///
/// The bar is colored by usage (green, yellow, red) unless a fixed tint is given. A nil
/// fraction means there is no sample yet: the label is dimmed and the bar stays empty.
struct ResourceMetricBarView: View {
    let label: String
    let fraction: Double?
    var tint: Color?
    var barHeight: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .foregroundStyle(fraction == nil ? Theme.textTertiary : Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.tail)
            MetricBar(fraction: fraction ?? 0, color: tint ?? Theme.usageColor(fraction ?? 0))
                .frame(height: barHeight)
        }
        .frame(maxWidth: 160, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(fraction.map { "\(Int(($0 * 100).rounded())) percent" } ?? "no data")
    }
}

/// A rounded track with a filled portion in 0...1.
struct MetricBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { geometry in
            let clamped = min(1, max(0, fraction.isFinite ? fraction : 0))
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(color)
                    // Keep a visible sliver for tiny non-zero values.
                    .frame(width: clamped > 0 ? max(2, geometry.size.width * clamped) : 0)
            }
        }
        .animation(.easeOut(duration: 0.35), value: fraction)
    }
}

/// A circular gauge for the overview cards.
struct RingGauge: View {
    let fraction: Double
    var lineWidth: CGFloat = 8

    var body: some View {
        let clamped = min(1, max(0, fraction.isFinite ? fraction : 0))
        ZStack {
            Circle().stroke(Theme.track, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(Theme.usageColor(clamped), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .animation(.easeOut(duration: 0.4), value: clamped)
    }
}

#Preview("Metric bars") {
    VStack(alignment: .leading, spacing: 16) {
        ResourceMetricBarView(label: "1.45%", fraction: 0.0145)
        ResourceMetricBarView(label: "449Mi / 2.00Gi", fraction: 0.22)
        ResourceMetricBarView(label: "1.40Gi / 2.00Gi", fraction: 0.7)
        ResourceMetricBarView(label: "1.90Gi / 2.00Gi", fraction: 0.95)
        ResourceMetricBarView(label: "—", fraction: nil)
        RingGauge(fraction: 0.42).frame(width: 64, height: 64)
    }
    .padding(24)
    .frame(width: 240)
    .background(Theme.content)
    .preferredColorScheme(.dark)
}
