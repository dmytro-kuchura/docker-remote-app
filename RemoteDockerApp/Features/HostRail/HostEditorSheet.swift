import AppKit
import DockerCore
import SwiftUI

/// Adds or edits an SSH host.
struct HostEditorSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    let request: HostEditorRequest

    @State private var name = ""
    @State private var host = ""
    @State private var user = ""
    @State private var port = ""
    @State private var identityFile = ""
    @State private var remoteSocketPath = SSHHostConfiguration.defaultRemoteSocketPath
    @State private var badgeColor: HostBadgeColor = .teal
    @State private var resolved: ResolvedSSHHost?
    @State private var didLoad = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isEditing ? "Edit SSH Host" : "Add SSH Host")
                .font(.system(size: 15, weight: .semibold))
                .padding(.bottom, 4)
            Text("The app runs your system ssh with your ~/.ssh/config, keys and agent, and forwards the remote Docker socket to this Mac. Hosts must accept key-based login without prompts.")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 14)

            Form {
                TextField("Name", text: $name, prompt: Text("Production EU"))
                TextField("SSH host", text: $host, prompt: Text("alias from ~/.ssh/config, hostname or IP"))
                HStack {
                    TextField("User", text: $user, prompt: Text("from ssh config"))
                    TextField("Port", text: $port, prompt: Text("22"))
                        .frame(width: 120)
                }
                HStack {
                    TextField("Identity file", text: $identityFile, prompt: Text("optional, e.g. ~/.ssh/id_ed25519"))
                    Button("Choose…", action: chooseIdentityFile)
                }
                TextField("Remote Docker socket", text: $remoteSocketPath)
                LabeledContent("Badge") {
                    HStack(spacing: 6) {
                        ForEach(HostBadgeColor.allCases, id: \.self) { color in
                            Button {
                                badgeColor = color
                            } label: {
                                Circle()
                                    .fill(Theme.badgeColor(color))
                                    .frame(width: 18, height: 18)
                                    .overlay(Circle().strokeBorder(.white, lineWidth: badgeColor == color ? 2 : 0))
                            }
                            .buttonStyle(.plain)
                            .help(color.rawValue.capitalized)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)

            Group {
                if let validationMessage {
                    Label(validationMessage, systemImage: "exclamationmark.circle")
                        .foregroundStyle(Theme.warning)
                } else if let resolved {
                    Label("Connects as \(resolved.user)@\(resolved.hostname):\(resolved.port)", systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    Text(" ")
                }
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 4)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(isEditing ? "Save" : "Add and Connect", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(validationMessage != nil)
            }
            .padding(.top, 16)
        }
        .padding(20)
        .frame(width: 520)
        .onAppear(perform: load)
        .task(id: resolutionKey) {
            // Show where ~/.ssh/config sends this host; ssh -G does not connect.
            resolved = nil
            guard let configuration = configuration, (try? configuration.validate()) != nil else { return }
            try? await Task.sleep(for: .milliseconds(350))
            resolved = try? await SSHConfigResolver.resolve(configuration)
        }
    }

    private var isEditing: Bool {
        if case .edit = request { return true }
        return false
    }

    private var resolutionKey: String { [host, user, port, identityFile].joined(separator: "|") }

    private var configuration: SSHHostConfiguration? {
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        guard !trimmedHost.isEmpty else { return nil }
        let trimmedPort = port.trimmingCharacters(in: .whitespaces)
        return SSHHostConfiguration(
            host: trimmedHost,
            user: user.trimmingCharacters(in: .whitespaces).nilIfEmpty,
            port: trimmedPort.isEmpty ? nil : Int(trimmedPort) ?? -1,
            remoteSocketPath: remoteSocketPath.trimmingCharacters(in: .whitespaces),
            identityFile: identityFile.trimmingCharacters(in: .whitespaces).nilIfEmpty
        )
    }

    private var validationMessage: String? {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return "Enter a name." }
        guard let configuration else { return "Enter the SSH host." }
        do {
            try configuration.validate()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        guard case let .edit(existing) = request else { return }
        name = existing.name
        badgeColor = existing.badgeColor
        if case let .ssh(ssh) = existing.connection {
            host = ssh.host
            user = ssh.user ?? ""
            port = ssh.port.map(String.init) ?? ""
            identityFile = ssh.identityFile ?? ""
            remoteSocketPath = ssh.remoteSocketPath
        }
    }

    private func save() {
        guard validationMessage == nil, let configuration else { return }
        let id: UUID
        if case let .edit(existing) = request {
            id = existing.id
        } else {
            id = UUID()
        }
        model.save(host: DockerHostConfiguration(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces),
            connection: .ssh(configuration),
            badgeColor: badgeColor
        ))
        dismiss()
    }

    private func chooseIdentityFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".ssh")
        panel.message = "Choose a private key"
        if panel.runModal() == .OK, let url = panel.url {
            let home = NSHomeDirectory()
            let path = url.path(percentEncoded: false)
            identityFile = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
