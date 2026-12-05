import SwiftUI

/// The bar above every resource list: title, item count, filter field and trailing controls.
struct ResourceHeaderBar<Trailing: View>: View {
    let title: String
    let count: Int
    @Binding var filterText: String
    var prompt = "Filter…"
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.textPrimary)
                CountBadge(count: count)
            }
            Spacer(minLength: 12)
            FilterField(text: $filterText, prompt: prompt)
                .frame(minWidth: 180, idealWidth: 280, maxWidth: 320)
            trailing
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Theme.header)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.border).frame(height: 1)
        }
    }
}

extension ResourceHeaderBar where Trailing == EmptyView {
    init(title: String, count: Int, filterText: Binding<String>, prompt: String = "Filter…") {
        self.init(title: title, count: count, filterText: filterText, prompt: prompt) { EmptyView() }
    }
}

/// A dark rounded search field with a clear button.
struct FilterField: View {
    @Binding var text: String
    var prompt: String
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textPrimary)
                .focused($isFocused)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear filter")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Theme.content, in: RoundedRectangle(cornerRadius: 6))
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isFocused ? Theme.accent.opacity(0.8) : Theme.border, lineWidth: 1)
        )
    }
}

/// A refresh button that spins while work is in progress.
struct RefreshButton: View {
    let isRefreshing: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 12, weight: .medium))
                .rotationEffect(.degrees(isRefreshing ? 360 : 0))
                .animation(isRefreshing ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default, value: isRefreshing)
                .frame(width: 26, height: 22)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(Theme.textSecondary)
        .help("Refresh")
    }
}

/// A titled panel used by the overview and inspector sections.
struct SectionCard<Content: View>: View {
    let title: String
    var systemImage: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10.5, weight: .semibold))
                }
                Text(title.uppercased())
                    .font(Theme.sectionTitle)
                    .tracking(0.6)
            }
            .foregroundStyle(Theme.textSecondary)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border, lineWidth: 1))
    }
}

/// A label and value on one line, for detail grids.
struct KeyValueRow: View {
    let key: String
    let value: String
    var monospaced = false
    var valueColor: Color = Theme.textPrimary

    var body: some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(key)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .gridColumnAlignment(.leading)
            Text(value.isEmpty ? "—" : value)
                .font(monospaced ? .system(size: 11.5, design: .monospaced) : .system(size: 12))
                .foregroundStyle(value.isEmpty ? Theme.textTertiary : valueColor)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
