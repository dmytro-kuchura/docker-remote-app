import Foundation

/// Saves the user's remote hosts as JSON in Application Support.
///
/// The built-in local environment is never written; it is always available.
public struct HostConfigurationStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// `~/Library/Application Support/<directoryName>/hosts.json`.
    public static func applicationSupport(directoryName: String) throws -> HostConfigurationStore {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return HostConfigurationStore(fileURL: base.appending(path: directoryName).appending(path: "hosts.json"))
    }

    private struct Document: Codable {
        var version: Int
        var hosts: [DockerHostConfiguration]
    }

    /// Returns the saved hosts, or an empty list when nothing has been saved yet.
    public func load() throws -> [DockerHostConfiguration] {
        guard FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) else { return [] }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode(Document.self, from: data).hosts.filter { !$0.isLocal }
    }

    /// Writes the hosts atomically, creating the directory when needed.
    public func save(_ hosts: [DockerHostConfiguration]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(Document(version: 1, hosts: hosts.filter { !$0.isLocal }))
        try data.write(to: fileURL, options: [.atomic])
    }
}
