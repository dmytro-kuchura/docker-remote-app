import AppKit
import SwiftUI

/// Owns the app model so termination can reach the SSH tunnels without going through a view.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()

    func applicationWillTerminate(_ notification: Notification) {
        // There is no run loop left for async work: kill ssh and remove sockets right now.
        model.terminateTunnels()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct RemoteDockerAppApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Docker Monitor") {
            MainWindowView()
                .environment(appDelegate.model)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1040, minHeight: 620)
        }
        .defaultSize(width: 1440, height: 880)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            WorkspaceCommands(model: appDelegate.model)
        }
    }
}

/// Menu commands for the active host.
struct WorkspaceCommands: Commands {
    let model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Add SSH Host…") {
                model.hostEditor = .add
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
        }
        CommandMenu("Host") {
            Button("Refresh") {
                let session = model.activeSession
                Task {
                    await session.refreshContainers()
                    await session.refreshResources()
                }
            }
            .keyboardShortcut("r")

            Button("Reconnect") {
                let session = model.activeSession
                Task { await session.reconnect() }
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Divider()

            ForEach(NavigationItem.allCases) { item in
                Button(item.title) {
                    model.navigation = item
                }
                .keyboardShortcut(KeyEquivalent(Character("\((NavigationItem.allCases.firstIndex(of: item) ?? 0) + 1)")))
            }
        }
    }
}
