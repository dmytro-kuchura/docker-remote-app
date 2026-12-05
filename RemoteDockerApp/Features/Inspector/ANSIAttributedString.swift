import DockerCore
import SwiftUI

/// Renders parsed terminal output as an `AttributedString` with a palette tuned for dark backgrounds.
enum ANSIAttributedString {
    static func make(from text: String) -> AttributedString {
        var result = AttributedString()
        for segment in ANSIParser.parse(text) {
            var part = AttributedString(segment.text)
            let style = segment.style
            var foreground = style.foreground.map(color)
            var background = style.background.map(color)
            if style.inverse {
                swap(&foreground, &background)
                foreground = foreground ?? Theme.content
                background = background ?? Theme.textPrimary
            }
            if let foreground {
                part.foregroundColor = style.dim ? foreground.opacity(0.6) : foreground
            } else if style.dim {
                part.foregroundColor = Theme.textSecondary
            }
            if let background {
                part.backgroundColor = background
            }
            if style.bold && style.italic {
                part.inlinePresentationIntent = [.stronglyEmphasized, .emphasized]
            } else if style.bold {
                part.inlinePresentationIntent = .stronglyEmphasized
            } else if style.italic {
                part.inlinePresentationIntent = .emphasized
            }
            if style.underline {
                part.underlineStyle = .single
            }
            if style.strikethrough {
                part.strikethroughStyle = .single
            }
            result += part
        }
        return result
    }

    /// Marks every case-insensitive occurrence of `query`.
    static func highlight(_ text: AttributedString, matching query: String) -> AttributedString {
        guard !query.isEmpty else { return text }
        var result = text
        var searchRange = result.startIndex..<result.endIndex
        while let match = result[searchRange].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) {
            result[match].backgroundColor = Theme.caution.opacity(0.85)
            result[match].foregroundColor = .black
            searchRange = match.upperBound..<result.endIndex
        }
        return result
    }

    private static let standard: [UInt32] = [0x3B4048, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xDCDFE4]
    private static let bright: [UInt32] = [0x6B7280, 0xFF7A85, 0xB5E890, 0xFFD787, 0x82C4FF, 0xE09BFF, 0x7FDBE6, 0xFFFFFF]

    static func color(_ ansi: ANSIColor) -> Color {
        switch ansi {
        case let .standard(index):
            return Color(hex: standard[Int(index % 8)])
        case let .bright(index):
            return Color(hex: bright[Int(index % 8)])
        case let .palette(index):
            return paletteColor(index)
        case let .rgb(red, green, blue):
            return Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
        }
    }

    /// The xterm 256-color palette: 16 system colors, a 6×6×6 cube and a 24-step gray ramp.
    private static func paletteColor(_ index: UInt8) -> Color {
        switch index {
        case 0..<8:
            return Color(hex: standard[Int(index)])
        case 8..<16:
            return Color(hex: bright[Int(index - 8)])
        case 16..<232:
            let levels: [Double] = [0, 95, 135, 175, 215, 255]
            let value = Int(index) - 16
            return Color(
                .sRGB,
                red: levels[value / 36] / 255,
                green: levels[(value % 36) / 6] / 255,
                blue: levels[value % 6] / 255
            )
        default:
            let gray = Double(8 + 10 * (Int(index) - 232)) / 255
            return Color(.sRGB, white: gray)
        }
    }
}
