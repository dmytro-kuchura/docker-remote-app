import DockerCore
import SwiftUI

/// Port mappings as pills; published TCP ports open in the browser.
struct PortPillsView: View {
    let session: HostSession
    let ports: [PortMapping]
    var limit = 3

    var body: some View {
        // Show as many pills as fit, then a "+N" count, instead of truncating pill text.
        // The clear base keeps a frame applied by the caller even when there are no ports.
        ZStack(alignment: .leading) {
            Color.clear.frame(height: 1)
            if !ports.isEmpty {
                ViewThatFits(in: .horizontal) {
                    ForEach(Array(stride(from: min(limit, ports.count), through: 1, by: -1)), id: \.self) { visible in
                        pills(visible: visible)
                    }
                    overflowCount(hidden: ports.count)
                }
            }
        }
    }

    private func pills(visible: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(Array(ports.prefix(visible)), id: \.self) { port in
                pill(port).fixedSize()
            }
            if ports.count > visible {
                overflowCount(hidden: ports.count - visible)
            }
        }
    }

    @ViewBuilder
    private func pill(_ port: PortMapping) -> some View {
        if port.isBrowsable {
            PillBadge(text: port.displayString, tint: Theme.accent) {
                Task { await session.openPort(port) }
            }
            .help(helpText(for: port))
        } else {
            PillBadge(text: port.displayString)
                .help(port.publicPort == nil ? "Exposed, not published" : "Published \(port.type.uppercased()) port")
        }
    }

    private func overflowCount(hidden: Int) -> some View {
        Text("+\(hidden)")
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize()
            .help(ports.suffix(hidden).map(\.displayString).joined(separator: "\n"))
    }

    private func helpText(for port: PortMapping) -> String {
        guard let publicPort = port.publicPort else { return "" }
        switch session.configuration.connection {
        case .local:
            return "Open \(port.preferredScheme)://localhost:\(publicPort)"
        case let .ssh(ssh):
            return "Forward port \(publicPort) from \(ssh.host) over SSH and open it"
        }
    }
}
