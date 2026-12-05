import Foundation

/// A terminal color from an SGR escape sequence.
public enum ANSIColor: Sendable, Hashable {
    /// One of the eight standard colors, 0 (black) through 7 (white).
    case standard(UInt8)
    /// One of the eight bright colors, 0 through 7.
    case bright(UInt8)
    /// An entry of the 256-color palette.
    case palette(UInt8)
    case rgb(UInt8, UInt8, UInt8)
}

/// Text attributes set by SGR (`ESC [ … m`) sequences.
public struct ANSIStyle: Sendable, Hashable {
    public var foreground: ANSIColor?
    public var background: ANSIColor?
    public var bold = false
    public var dim = false
    public var italic = false
    public var underline = false
    public var inverse = false
    public var strikethrough = false

    public init() {}

    public static let plain = ANSIStyle()
}

/// A run of text with one style.
public struct ANSISegment: Sendable, Hashable {
    public let text: String
    public let style: ANSIStyle

    public init(text: String, style: ANSIStyle) {
        self.text = text
        self.style = style
    }
}

/// Splits terminal output into styled segments, applying SGR color and weight codes and
/// dropping every other escape sequence (cursor movement, OSC titles and hyperlinks).
public enum ANSIParser {
    private static let escape: Unicode.Scalar = "\u{1B}"
    private static let bell: Unicode.Scalar = "\u{07}"

    /// Parses one line. Styles do not carry over between calls.
    public static func parse(_ text: String) -> [ANSISegment] {
        guard text.unicodeScalars.contains(escape) else {
            return text.isEmpty ? [] : [ANSISegment(text: text, style: .plain)]
        }

        var segments: [ANSISegment] = []
        var style = ANSIStyle.plain
        var current = String.UnicodeScalarView()
        let scalars = Array(text.unicodeScalars)
        var index = 0

        func flush() {
            guard !current.isEmpty else { return }
            segments.append(ANSISegment(text: String(current), style: style))
            current = String.UnicodeScalarView()
        }

        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar == escape else {
                current.append(scalar)
                index += 1
                continue
            }
            guard index + 1 < scalars.count else { break }
            let introducer = scalars[index + 1]

            switch introducer {
            case "[":
                // CSI: parameter bytes 0x30–0x3F, intermediates 0x20–0x2F, final byte 0x40–0x7E.
                var end = index + 2
                while end < scalars.count, !(0x40...0x7E).contains(scalars[end].value) {
                    end += 1
                }
                guard end < scalars.count else {
                    index = scalars.count
                    continue
                }
                if scalars[end] == "m" {
                    let parameters = String(String.UnicodeScalarView(scalars[(index + 2)..<end]))
                    flush()
                    applySGR(parameters, to: &style)
                }
                index = end + 1
            case "]":
                // OSC: runs until BEL or ESC \.
                var end = index + 2
                while end < scalars.count {
                    if scalars[end] == bell {
                        end += 1
                        break
                    }
                    if scalars[end] == escape, end + 1 < scalars.count, scalars[end + 1] == "\\" {
                        end += 2
                        break
                    }
                    end += 1
                }
                index = end
            default:
                // Two-character escape such as ESC 7 or ESC (B.
                index += introducer == "(" || introducer == ")" ? 3 : 2
            }
        }
        flush()
        return segments
    }

    /// The text without any escape sequences.
    public static func strip(_ text: String) -> String {
        parse(text).map(\.text).joined()
    }

    static func applySGR(_ parameters: String, to style: inout ANSIStyle) {
        let codes = parameters.isEmpty
            ? [0]
            : parameters.split(separator: ";", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
        var index = 0
        while index < codes.count {
            let code = codes[index]
            switch code {
            case 0: style = .plain
            case 1: style.bold = true
            case 2: style.dim = true
            case 3: style.italic = true
            case 4: style.underline = true
            case 7: style.inverse = true
            case 9: style.strikethrough = true
            case 21, 22:
                style.bold = false
                style.dim = false
            case 23: style.italic = false
            case 24: style.underline = false
            case 27: style.inverse = false
            case 29: style.strikethrough = false
            case 30...37: style.foreground = .standard(UInt8(code - 30))
            case 39: style.foreground = nil
            case 40...47: style.background = .standard(UInt8(code - 40))
            case 49: style.background = nil
            case 90...97: style.foreground = .bright(UInt8(code - 90))
            case 100...107: style.background = .bright(UInt8(code - 100))
            case 38, 48:
                let (color, consumed) = extendedColor(codes, from: index + 1)
                if let color {
                    if code == 38 { style.foreground = color } else { style.background = color }
                }
                index += consumed
            default:
                break
            }
            index += 1
        }
    }

    /// Reads `5;n` (palette) or `2;r;g;b` (true color) after a 38 or 48 code.
    private static func extendedColor(_ codes: [Int], from start: Int) -> (ANSIColor?, consumed: Int) {
        guard start < codes.count else { return (nil, 0) }
        switch codes[start] {
        case 5 where start + 1 < codes.count:
            return (.palette(UInt8(clamping: codes[start + 1])), 2)
        case 2 where start + 3 < codes.count:
            return (.rgb(
                UInt8(clamping: codes[start + 1]),
                UInt8(clamping: codes[start + 2]),
                UInt8(clamping: codes[start + 3])
            ), 4)
        default:
            return (nil, 1)
        }
    }
}
