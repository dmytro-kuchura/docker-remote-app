# RemoteDockerApp

A native macOS app (SwiftUI, macOS 14+) for monitoring and managing Docker engines: the local engine and remote hosts reached over SSH. Remote hosts must accept key-based SSH login.

## Requirements

- macOS 14 or later, Xcode with Swift 6
- [GitHub CLI](https://cli.github.com) (`brew install gh`, then `gh auth login`) for releases

## Development

```sh
# Build and run all tests (unit + UI)
xcodebuild -scheme RemoteDockerApp -destination 'platform=macOS' build
xcodebuild -scheme RemoteDockerApp -destination 'platform=macOS' test

# Unit tests only
xcodebuild -scheme RemoteDockerApp -destination 'platform=macOS' test -only-testing:RemoteDockerAppTests

# DockerCore package (fast, no Xcode project needed)
swift test --package-path Packages/DockerCore
```

## Build and install locally

```sh
./scripts/build-app.sh             # builds dist/RemoteDockerApp.app
./scripts/build-app.sh --install   # also copies it to /Applications
```

The app is a universal (Apple Silicon + Intel) Release build with an ad-hoc signature, so no certificates are needed. `--version X.Y.Z` overrides the app's version for one build.

## Release on GitHub

```sh
./scripts/release.sh --dry-run     # build the .pkg and .zip into dist/ without publishing
./scripts/release.sh               # release the version in MARKETING_VERSION
./scripts/release.sh 1.2.0         # release a given version (tag v1.2.0)
```

The script runs the unit tests, builds the app, and packages it as an installer (`.pkg`, installs into `/Applications`) and a zip archive, with SHA-256 checksums. It then tags the current commit, pushes the tag and publishes a GitHub release with release notes. If the release already exists, its notes and assets are updated.

| Option | Effect |
| --- | --- |
| `--dry-run` | build the packages only: no tag, no release |
| `--skip-tests` | do not run the unit tests |
| `RELEASE_REPO=owner/name` | publish to another repository instead of `origin` |

The working tree must be clean, since the release is tagged on the current commit.

## Installing a release

Download the `.pkg` and open it, or unzip the `.zip` and drag `RemoteDockerApp.app` into `/Applications`. The app is not notarized, so macOS blocks it on first open. Either remove the quarantine flag:

```sh
xattr -dr com.apple.quarantine /Applications/RemoteDockerApp.app
```

or try to open it once, then click **Open Anyway** in **System Settings → Privacy & Security**.
