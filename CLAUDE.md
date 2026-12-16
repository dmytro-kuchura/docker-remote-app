# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

A native macOS app (SwiftUI, macOS 14+, Swift 6 language mode) for monitoring and managing Docker engines: the local engine and remote VPS hosts reached over SSH. The UI is modeled on OpenLens/Freelens: a dark, dense, multi-pane workspace.

## Commands

```sh
# App: build, all tests (unit + UI), unit tests only, one Swift Testing test
xcodebuild -scheme RemoteDockerApp -destination 'platform=macOS' build
xcodebuild -scheme RemoteDockerApp -destination 'platform=macOS' test
xcodebuild -scheme RemoteDockerApp -destination 'platform=macOS' test -only-testing:RemoteDockerAppTests
xcodebuild -scheme RemoteDockerApp -destination 'platform=macOS' test \
  -only-testing:'RemoteDockerAppTests/ContainerRowTests/statusFilter()'   # keep the ()

# DockerCore package (most logic lives here; fast, no Xcode needed)
swift test --package-path Packages/DockerCore
swift test --package-path Packages/DockerCore --filter DockerSocketClientTests
# Read-only checks against the real local engine (opt-in)
DOCKER_LIVE_TESTS=1 swift test --package-path Packages/DockerCore --filter LiveDockerEngineTests
```

```sh
# Distribution (outside the App Store): ad-hoc signed universal Release build into dist/
./scripts/build-app.sh [--install]          # --install also copies it to /Applications
./scripts/release.sh [1.2.0] [--dry-run]    # tests, .pkg + .zip, tag vX.Y.Z, GitHub release on origin
```

`release.sh` needs a clean working tree and `gh auth login`, and defaults the version to `MARKETING_VERSION`. `--dry-run` builds the packages without tagging or publishing; `--skip-tests` skips the unit tests; `RELEASE_REPO=owner/name` publishes elsewhere. Builds are always clean: an incremental build can rewrite the SwiftNIO resource bundle after signing and break the seal.

Test client behavior (chunk splitting, cancellation, timeouts, error statuses, new endpoints) against `Tests/DockerCoreTests/FakeDockerEngine.swift`, a NIO HTTP server on a temporary Unix socket. Add a route there rather than mutating the developer's real containers or images.

Launch arguments override UserDefaults, so `RemoteDockerApp -workspace.navigation overview` opens a given sidebar section (`overview`, `containers`, `stacks`, `logs`, `images`, `volumes`, `networks`). No linter or formatter is configured.

## Architecture

Two layers. Everything that does not need SwiftUI is in the local package, so it can be tested with `swift test`.

**`Packages/DockerCore`** (SwiftNIO, `nonisolated` by default):
- `DockerAPI/DockerSocketClient` is an actor: an HTTP/1.1 client over a Unix socket using `NIOAsyncChannel`. It opens one connection per request, so long-lived streams never block short requests. It tracks open channels so `shutdown()` ends every stream. Timeouts are scheduled on the event loop and close the channel. Every `NIOAsyncChannel` must be finished through `executeThenClose`; dropping one is a NIO fatal error.
- `DockerAPI/DockerEngineAPI` holds the typed endpoints. Stats is newline-delimited JSON, split with NIOExtras' `LineBasedFrameDecoder` through `NIOSingleStepByteToMessageProcessor`. Logs use Docker's 8-byte multiplexed framing (`DockerLogFrameDecoder`) unless `Content-Type` says raw/TTY. Streams are `AsyncThrowingStream`s whose termination cancels the request.
- `StatsCalculator` mirrors the `docker stats` CLI. CPU % is the delta between `cpu_stats` and `precpu_stats` × online CPUs, so 100% means one core. Memory subtracts `total_inactive_file` (cgroup v1), `inactive_file` (v2) or `cache` (old engines).
- `SSH/SSHTunnelManager` is an actor that runs `/usr/bin/ssh -nNT -L /tmp/docker-monitor-<id>.sock:<remote.sock>`. It uses `BatchMode`, never prompts, forces `ControlMaster=no`, and sets the socket mode to 0600. Readiness means the local socket file exists. If ssh exits before that, `openSocketTunnel` throws `SSHTunnelError.exited` with ssh's stderr. `onTermination` fires only for tunnels that were established, so startup failures are not reported as dropped tunnels. Hosts must accept key-based login: the app cannot type passwords. `SSHTroubleshooting` turns ssh's stderr into advice (for example `ssh-copy-id` for "Permission denied"). A separate lock-protected registry lets `terminateAllSynchronously()` kill ssh from `applicationWillTerminate`. It also forwards remote TCP ports on demand, for opening published ports in a browser.
- `removeImage(id:)` also accepts a `repository:tag` reference and keeps its slashes. Docker refuses to delete an image with several tags by ID unless forced, so `HostSession.removeImages` removes each tag instead and removes images one at a time.
- `LogExplorer/` is the engine of the Log Explorer, all pure and tested: `LogRecord` (a line plus its container, detected `LogLevel` and fields parsed from JSON or logfmt by `LogFieldExtractor`), `LogQuery` (a KQL subset: free text, `field:value` with `*`, `/regex/`, `level >= warn`, `AND`/`OR`/`NOT`/`-`, parentheses; keywords are uppercase only), `LogFilter` pills, `LogRecordBuffer` (time-ordered, capped), `LogHistogram` and `LogFieldStatistics`. Built-in fields (`container`, `service`, `project`, `level`…) shadow parsed ones of the same name; those stay reachable as `fields.<name>`. `LogOptions.since`/`until` are sent in whole seconds.
- The models decode tolerantly: Docker sends `null` for empty lists and maps, and nanosecond RFC 3339 dates go through `DockerDate`.

**App target** (`SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`; pure data types are marked `nonisolated struct`):
- `AppModel` holds the hosts (the built-in local host plus saved SSH hosts in `~/Library/Application Support/<bundle id>/hosts.json`), one `HostSession` per host, and the selection, navigation and inspector state. `AppDelegate` owns it so termination can clean up tunnels.
- `HostSession` is the per-host connection: it polls the container list every 3 s (15 s in the background), re-inspects containers that are new, have changed state or are older than 60 s, and keeps one stats stream per running container, but only while its host is selected. A `generation` counter discards results from superseded connect attempts. A remote host goes local socket → SSH tunnel → the same `DockerEngineAPI`.
- `Features/LogExplorer` is a Kibana Discover–style view over several containers of one host. `AppModel` keeps one `LogExplorerModel` per host so state survives section changes. Each container streams in a detached task that builds `LogRecord`s off the main actor; batches are flushed every 250 ms, and only new records are filtered when they arrive in time order. Containers menus and stack menus open it through `AppModel.exploreLogs(containerIDs:)`. "Download" (`LogExportSheet`, `LogExporter`, also on the inspector's Logs tab) saves a period to a `.log` file. It reads straight from the Engine with no tail limit, not from the capped buffer, and merges the containers' streams line by line in time order. It writes to a temporary file and moves it into place only on success.
- `Features/*` hold the views; `DesignSystem/` holds `Theme` colors and shared components (`ResourceMetricBarView`, `ResourceHeaderBar`, `StatusIndicatorView`, `SectionCard`).

## Project file and settings

- The project file is JSON: `RemoteDockerApp.xcodeproj/project.xcproj`, canonicalized with `xcrun xcprojformatter --update RemoteDockerApp.xcodeproj`. Targets use folder references, so new files in `RemoteDockerApp/`, `RemoteDockerAppTests/` or `RemoteDockerAppUITests/` join their target automatically. The local package is linked through the top-level `"packages"` entry and the app target's `"package-product-members"`. Add new SPM dependencies to `Packages/DockerCore/Package.swift`, not to the project.
- **The App Sandbox is off on purpose.** A sandboxed app cannot open `/var/run/docker.sock` or `~/.docker/run/docker.sock`, and an `ssh` it launches inherits the sandbox and cannot read `~/.ssh`. Hardened Runtime stays on.
- Unit tests use Swift Testing; UI tests use XCTest. The test target does not default to MainActor, so mark tests `@MainActor` when they touch app types, and import SwiftUI explicitly (`MemberImportVisibility` is on).
