import DockerCore
import SwiftUI

/// Colors and type for the dark, dense developer look of the workspace.
enum Theme {
    // Surfaces, darkest to lightest.
    static let rail = Color(hex: 0x16181B)
    static let sidebar = Color(hex: 0x202327)
    static let content = Color(hex: 0x1C1F22)
    static let surface = Color(hex: 0x24282C)
    static let surfaceRaised = Color(hex: 0x2B3035)
    static let header = Color(hex: 0x23272B)
    static let border = Color.white.opacity(0.07)
    static let separator = Color.white.opacity(0.05)
    static let track = Color.white.opacity(0.08)

    static let textPrimary = Color(hex: 0xE3E6E9)
    static let textSecondary = Color(hex: 0x8D959D)
    static let textTertiary = Color(hex: 0x5D656C)

    static let accent = Color(hex: 0x3D90CE)
    static let success = Color(hex: 0x4CAF50)
    static let warning = Color(hex: 0xF5A623)
    static let caution = Color(hex: 0xF2C94C)
    static let danger = Color(hex: 0xE5534B)
    static let paused = Color(hex: 0x9B8AFB)
    static let neutral = Color(hex: 0x6E7781)

    static let monoSmall = Font.system(size: 11, design: .monospaced)
    static let cellTitle = Font.system(size: 12.5, weight: .medium)
    static let cellSubtitle = Font.system(size: 11)
    static let sectionTitle = Font.system(size: 11, weight: .semibold)

    /// Green below 60%, yellow below 85%, red above: the usage scale for metric bars.
    static func usageColor(_ fraction: Double) -> Color {
        switch fraction {
        case ..<0.6: success
        case ..<0.85: caution
        default: danger
        }
    }

    static func stateColor(_ state: ContainerState) -> Color {
        switch state {
        case .running: success
        case .paused: paused
        case .restarting: warning
        case .created: accent
        case .removing: warning
        case .exited: neutral
        case .dead: danger
        case .unknown: neutral
        }
    }

    static func healthColor(_ health: HealthStatus) -> Color {
        switch health {
        case .healthy: success
        case .unhealthy: danger
        case .starting: caution
        case .none: textSecondary
        }
    }

    static func badgeColor(_ color: HostBadgeColor) -> Color {
        switch color {
        case .blue: Color(hex: 0x3D90CE)
        case .teal: Color(hex: 0x1FA2A0)
        case .green: Color(hex: 0x3F9F5A)
        case .yellow: Color(hex: 0xC9A227)
        case .orange: Color(hex: 0xD9822B)
        case .red: Color(hex: 0xCE4B44)
        case .pink: Color(hex: 0xC2528F)
        case .purple: Color(hex: 0x8A63D2)
        case .indigo: Color(hex: 0x5B6BD6)
        case .gray: Color(hex: 0x6E7781)
        }
    }
}

extension Color {
    /// A color from a 24-bit RGB value such as `0x3D90CE`.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
