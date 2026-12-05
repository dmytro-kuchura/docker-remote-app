import Foundation

/// Finds the Docker Engine socket of the local machine.
public enum DockerSocketLocator {
    /// Candidate socket paths in priority order: `DOCKER_HOST` (when it is a `unix://` URL),
    /// Docker Desktop, the system path, then OrbStack, Colima and Rancher Desktop.
    public static func candidatePaths(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) -> [String] {
        var paths: [String] = []
        if let dockerHost = environment["DOCKER_HOST"], dockerHost.hasPrefix("unix://") {
            paths.append(String(dockerHost.dropFirst("unix://".count)))
        }
        paths += [
            "\(homeDirectory)/.docker/run/docker.sock",
            "/var/run/docker.sock",
            "\(homeDirectory)/.orbstack/run/docker.sock",
            "\(homeDirectory)/.colima/default/docker.sock",
            "\(homeDirectory)/.rd/docker.sock",
        ]
        return paths
    }

    /// The first candidate that is a Unix socket, following symlinks, or nil if none is.
    public static func locate(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: String = NSHomeDirectory()
    ) -> String? {
        candidatePaths(environment: environment, homeDirectory: homeDirectory).first(where: isSocket)
    }

    /// Whether `path` names a Unix domain socket.
    public static func isSocket(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFSOCK
    }
}
