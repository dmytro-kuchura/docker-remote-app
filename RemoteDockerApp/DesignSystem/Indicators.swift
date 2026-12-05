import DockerCore
import SwiftUI

/// Colored dot, state name and optional health status.
struct StatusIndicatorView: View {
    let state: ContainerState
    var health: HealthStatus = .none
    var isBusy = false

    var body: some View {
        HStack(spacing: 6) {
            if isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 8, height: 8)
            } else {
                Circle()
                    .fill(Theme.stateColor(state))
                    .frame(width: 7, height: 7)
                    .shadow(color: state == .running ? Theme.success.opacity(0.6) : .clear, radius: 3)
            }
            Text(state.displayName)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textPrimary)
            if health != .none {
                Text(health.displayName)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(Theme.healthColor(health))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Theme.healthColor(health).opacity(0.14), in: Capsule())
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

extension HealthStatus {
    var displayName: String {
        switch self {
        case .healthy: "healthy"
        case .unhealthy: "unhealthy"
        case .starting: "starting"
        case .none: ""
        }
    }
}

/// A small rounded count next to a title, such as `12`.
struct CountBadge: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Theme.surfaceRaised, in: Capsule())
    }
}

/// A compact capsule label, optionally clickable.
struct PillBadge: View {
    let text: String
    var tint: Color = Theme.textSecondary
    var action: (() -> Void)?

    @State private var isHovering = false

    var body: some View {
        let label = Text(text)
            .font(Theme.monoSmall)
            .foregroundStyle(action == nil ? tint : (isHovering ? Color.white : tint))
            .underline(action != nil && isHovering)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(action == nil ? 0.1 : (isHovering ? 0.3 : 0.16)), in: Capsule())

        if let action {
            Button(action: action) { label }
                .buttonStyle(.plain)
                .onHover { isHovering = $0 }
                .pointerStyleLinkIfAvailable()
        } else {
            label
        }
    }
}

extension View {
    /// Shows the pointing-hand cursor over clickable text where the system supports it.
    @ViewBuilder
    func pointerStyleLinkIfAvailable() -> some View {
        if #available(macOS 15.0, *) {
            pointerStyle(.link)
        } else {
            self
        }
    }
}
