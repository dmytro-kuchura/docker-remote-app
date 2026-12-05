import Foundation

/// Turns common OpenSSH failures into advice the user can act on.
public enum SSHTroubleshooting {
    /// Advice for the stderr of a failed ssh run, or nil when nothing specific applies.
    public static func hint(for diagnostics: String, configuration: SSHHostConfiguration) -> String? {
        let text = diagnostics.lowercased()
        let destination = (configuration.user.map { "\($0)@" } ?? "") + configuration.host
        let portOption = configuration.port.map { "-p \($0) " } ?? ""

        if text.contains("permission denied (") || text.contains("too many authentication failures") {
            let identity = configuration.identityFile.map { "-i \($0).pub " } ?? ""
            return """
            The server did not accept any of your SSH keys, and this app cannot type passwords. \
            Authorize your key once from Terminal (it asks for the password one last time):
                ssh-copy-id \(identity)\(portOption)\(destination)
            If your key has a passphrase, add it to the agent first: ssh-add --apple-use-keychain <key file>
            """
        }
        if text.contains("host key verification failed") || text.contains("remote host identification has changed") {
            return """
            The server's host key does not match ~/.ssh/known_hosts. If the server was rebuilt, remove the old key and connect once from Terminal to check the new one:
                ssh-keygen -R \(configuration.host)
            """
        }
        if text.contains("could not resolve hostname") {
            return "The host name \(configuration.host) cannot be resolved. Check it, or the Host alias in ~/.ssh/config."
        }
        if text.contains("connection refused") {
            return "Nothing accepts SSH connections on that address and port. Check the port and that sshd is running."
        }
        if text.contains("timed out") {
            return "The server did not answer. Check the address, VPN and firewall rules."
        }
        return nil
    }
}
