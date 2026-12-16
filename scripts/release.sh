#!/usr/bin/env bash

# ==============================================================================
# RemoteDockerApp - Build, Package & GitHub Release Script
#
# Usage: ./scripts/release.sh [VERSION] [--skip-tests] [--dry-run]
#   VERSION        e.g. 1.2.0 or v1.2.0; defaults to MARKETING_VERSION from the Xcode project
#   --skip-tests   do not run the unit tests before building
#   --dry-run      build the .pkg and .zip into dist/ but do not tag or publish
#
# Builds dist/RemoteDockerApp.app through scripts/build-app.sh, packages it as an installer
# (.pkg) and a zip archive, tags the current commit and publishes a GitHub release with both.
# Set RELEASE_REPO=owner/name to publish somewhere other than the `origin` repository.
# ==============================================================================

set -euo pipefail

# Text formatting
BOLD="\033[1m"
GREEN="\033[32m"
BLUE="\033[34m"
YELLOW="\033[33m"
RED="\033[31m"
RESET="\033[0m"

PROJECT_NAME="RemoteDockerApp"   # Xcode project, target and scheme
APP_NAME="RemoteDockerApp"       # product: RemoteDockerApp.app
PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$PROJECT_DIR"

usage() {
    echo "Usage: $0 [VERSION] [--skip-tests] [--dry-run]"
    echo "  VERSION        e.g. 1.2.0 or v1.2.0 (default: MARKETING_VERSION from the project)"
    echo "  --skip-tests   do not run the unit tests before building"
    echo "  --dry-run      build the .pkg and .zip into dist/ but do not tag or publish"
    echo "  RELEASE_REPO=owner/name overrides the repository the release is published to."
}

VERSION_ARG=""
RUN_TESTS=true
DRY_RUN=false
while [ $# -gt 0 ]; do
    case "$1" in
        --skip-tests) RUN_TESTS=false ;;
        --dry-run) DRY_RUN=true ;;
        -h|--help) usage; exit 0 ;;
        -*)
            echo -e "${RED}Error: unknown option '$1'. Run '$0 --help'.${RESET}"
            exit 1
            ;;
        *)
            if [ -n "$VERSION_ARG" ]; then
                echo -e "${RED}Error: more than one version given.${RESET}"
                exit 1
            fi
            VERSION_ARG="$1"
            ;;
    esac
    shift
done

echo -e "${BOLD}${BLUE}=== RemoteDockerApp Release Automation ===${RESET}"

# 1. Check dependencies and the working tree
if ! command -v gh >/dev/null 2>&1; then
    echo -e "${RED}Error: GitHub CLI (gh) is not installed. Run 'brew install gh' first.${RESET}"
    exit 1
fi

if ! gh auth status >/dev/null 2>&1; then
    echo -e "${RED}Error: GitHub CLI is not authenticated. Run 'gh auth login' first.${RESET}"
    exit 1
fi

# The release is tagged on HEAD, so the build must be exactly what is committed
if [ "$DRY_RUN" = false ] && [ -n "$(git status --porcelain)" ]; then
    echo -e "${RED}Error: the working tree has uncommitted changes. Commit or stash them first.${RESET}"
    git status --short
    exit 1
fi

# Default to the repository behind `origin` (git@github.com:owner/name.git or https://github.com/owner/name)
if [ -z "${RELEASE_REPO:-}" ]; then
    ORIGIN_URL="$(git remote get-url origin)"
    RELEASE_REPO="$(echo "$ORIGIN_URL" | sed -E 's#^(git@github\.com:|https://github\.com/|ssh://git@github\.com/)##; s#\.git$##')"
fi

# Fail before the build if releases can't be published to the target repo
if [ "$(gh api "repos/$RELEASE_REPO" --jq '.permissions.push' 2>/dev/null)" != "true" ]; then
    echo -e "${RED}Error: no push access to https://github.com/$RELEASE_REPO (or it does not exist).${RESET}"
    exit 1
fi

# 2. Determine the version and tag
if [ -n "$VERSION_ARG" ]; then
    VERSION="${VERSION_ARG#v}"
else
    VERSION="$(xcodebuild -project "$PROJECT_NAME.xcodeproj" -target "$PROJECT_NAME" -configuration Release -showBuildSettings 2>/dev/null | awk -F' = ' '/ MARKETING_VERSION = /{print $2; exit}')"
    VERSION="${VERSION:-1.0.0}"
fi
if [[ ! "$VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}([-+][0-9A-Za-z.-]+)?$ ]]; then
    echo -e "${RED}Error: '$VERSION' is not a version like 1.2 or 1.2.3.${RESET}"
    exit 1
fi
VERSION_TAG="v$VERSION"

HEAD_SHA="$(git rev-parse HEAD)"
if git rev-parse -q --verify "refs/tags/$VERSION_TAG" >/dev/null; then
    TAG_SHA="$(git rev-parse "$VERSION_TAG^{commit}")"
    if [ "$TAG_SHA" != "$HEAD_SHA" ]; then
        echo -e "${RED}Error: tag $VERSION_TAG already exists on another commit (${TAG_SHA:0:7}, HEAD is ${HEAD_SHA:0:7}).${RESET}"
        echo "Pick a new version, e.g. '$0 <next version>', or bump MARKETING_VERSION."
        exit 1
    fi
fi

echo -e "${GREEN}Target release version:${RESET} ${BOLD}${VERSION_TAG}${RESET} (commit ${HEAD_SHA:0:7})"
echo -e "${GREEN}Release repository:${RESET} ${BOLD}https://github.com/${RELEASE_REPO}${RESET}"

# 3. Run the unit tests (DockerCore package and the app's unit tests; UI tests take over the screen, so they're skipped)
if [ "$RUN_TESTS" = true ]; then
    echo -e "\n${BLUE}0/4 Running unit tests...${RESET}"
    swift test --package-path Packages/DockerCore --quiet
    xcodebuild -project "$PROJECT_NAME.xcodeproj" -scheme "$PROJECT_NAME" -destination 'platform=macOS' \
        -derivedDataPath "$PROJECT_DIR/build/TestDerivedData" \
        test -only-testing:RemoteDockerAppTests -quiet
fi

# 4. Build & sign the .app bundle (shared with local builds)
echo -e "\n${BLUE}1/4 Building .app bundle via scripts/build-app.sh...${RESET}"
DIST_DIR="$PROJECT_DIR/dist"
BUNDLE_DIR="$DIST_DIR/$APP_NAME.app"
ZIP_PATH="$DIST_DIR/${APP_NAME}-macOS-${VERSION_TAG}.zip"
PKG_PATH="$DIST_DIR/${APP_NAME}-macOS-${VERSION_TAG}.pkg"
CHECKSUMS_PATH="$DIST_DIR/SHA256SUMS.txt"

# Start from a clean dist/ so stale packages from earlier releases are never uploaded
rm -rf "$DIST_DIR"
"$PROJECT_DIR/scripts/build-app.sh" --version "$VERSION"

BUNDLE_ID="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$BUNDLE_DIR/Contents/Info.plist")"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$BUNDLE_DIR/Contents/Info.plist" 2>/dev/null || echo 14.0)"

# 5. Zip archive. ditto preserves resource forks, permissions and the code signature
echo -e "\n${BLUE}2/4 Packaging app into a zip archive...${RESET}"
ditto -c -k --sequesterRsrc --keepParent "$BUNDLE_DIR" "$ZIP_PATH"
echo -e "${GREEN}Created:${RESET} $ZIP_PATH"

# 6. Installer package that puts the app in /Applications.
#    Bundle relocation is turned off: otherwise Installer "updates" any other copy with the same bundle ID
#    it finds on disk (for example one in Xcode's DerivedData) instead of installing to /Applications.
echo -e "\n${BLUE}3/4 Building installer package (.pkg)...${RESET}"
PKG_ROOT="$PROJECT_DIR/build/pkg-root"
COMPONENT_PLIST="$PROJECT_DIR/build/pkg-components.plist"
rm -rf "$PKG_ROOT"
mkdir -p "$PKG_ROOT"
ditto "$BUNDLE_DIR" "$PKG_ROOT/$APP_NAME.app"
pkgbuild --analyze --root "$PKG_ROOT" "$COMPONENT_PLIST" >/dev/null
/usr/libexec/PlistBuddy -c 'Delete :0:BundleIsRelocatable' "$COMPONENT_PLIST" >/dev/null 2>&1 || true
/usr/libexec/PlistBuddy -c 'Add :0:BundleIsRelocatable bool false' "$COMPONENT_PLIST"
pkgbuild \
    --root "$PKG_ROOT" \
    --component-plist "$COMPONENT_PLIST" \
    --install-location /Applications \
    --identifier "$BUNDLE_ID.pkg" \
    --version "$VERSION" \
    --quiet \
    "$PKG_PATH"
rm -rf "$PKG_ROOT" "$COMPONENT_PLIST"
echo -e "${GREEN}Created:${RESET} $PKG_PATH"

(cd "$DIST_DIR" && shasum -a 256 "$(basename "$PKG_PATH")" "$(basename "$ZIP_PATH")" > "$(basename "$CHECKSUMS_PATH")")

# 7. Release notes: installation guide plus the commits since the previous tag
PREVIOUS_TAG="$(git describe --tags --abbrev=0 --match 'v*' "HEAD^" 2>/dev/null || true)"
if [ -n "$PREVIOUS_TAG" ]; then
    CHANGES="$(git log --no-merges --pretty='- %s (%h)' "$PREVIOUS_TAG..HEAD")"
    CHANGES_TITLE="### 📝 Changes since ${PREVIOUS_TAG}"
else
    CHANGES="$(git log --no-merges --pretty='- %s (%h)' -n 30 HEAD)"
    CHANGES_TITLE="### 📝 Changes"
fi

NOTES_FILE="$DIST_DIR/RELEASE_NOTES.md"
cat <<EOF > "$NOTES_FILE"
## RemoteDockerApp ${VERSION_TAG}

A native macOS app for monitoring and managing Docker engines: the local engine and remote hosts over SSH.

${CHANGES_TITLE}
${CHANGES}

### 📦 Installation

**Installer (.pkg):** download **\`$(basename "$PKG_PATH")\`** and open it. It installs **\`${APP_NAME}.app\`** into **\`/Applications\`**.

**Archive (.zip):** download **\`$(basename "$ZIP_PATH")\`**, unzip it and drag **\`${APP_NAME}.app\`** into **\`/Applications\`**.

### 🔐 First launch (Gatekeeper)
The app is not notarized with an Apple Developer ID, so macOS blocks files downloaded from the internet on first open
(*"Apple could not verify ... is free of malware"*).

**Option A (Terminal):** remove the quarantine flag from what you downloaded or installed:
\`\`\`bash
xattr -dr com.apple.quarantine ~/Downloads/$(basename "$PKG_PATH")   # before opening the installer
xattr -dr com.apple.quarantine /Applications/${APP_NAME}.app        # after unzipping and moving the app
\`\`\`

**Option B (System Settings):** try to open it once, then go to **System Settings → Privacy & Security** and click **Open Anyway**.

### 💻 System requirements
- **macOS** ${MIN_MACOS} or later
- **Apple Silicon or Intel** (universal binary)
- Docker running locally, or SSH hosts that accept key-based login

Checksums (SHA-256) are in \`SHA256SUMS.txt\`.
EOF

if [ "$DRY_RUN" = true ]; then
    echo -e "\n${YELLOW}Dry run: nothing was tagged or published. Packages are in $DIST_DIR:${RESET}"
    ls -lh "$DIST_DIR"
    exit 0
fi

# 8. Publish to GitHub Releases
echo -e "\n${BLUE}4/4 Publishing to GitHub Releases ($RELEASE_REPO)...${RESET}"

if ! git rev-parse -q --verify "refs/tags/$VERSION_TAG" >/dev/null; then
    echo "Creating git tag $VERSION_TAG..."
    git tag -a "$VERSION_TAG" -m "Release $VERSION_TAG"
fi
if ! git ls-remote --exit-code --tags origin "refs/tags/$VERSION_TAG" >/dev/null 2>&1; then
    echo "Pushing tag to origin..."
    git push origin "$VERSION_TAG"
fi

ASSETS=("$PKG_PATH" "$ZIP_PATH" "$CHECKSUMS_PATH")
if gh release view "$VERSION_TAG" --repo "$RELEASE_REPO" >/dev/null 2>&1; then
    echo -e "${YELLOW}Release $VERSION_TAG already exists. Updating release notes and assets...${RESET}"
    gh release edit "$VERSION_TAG" --repo "$RELEASE_REPO" --title "RemoteDockerApp $VERSION_TAG" --notes-file "$NOTES_FILE"
    gh release upload "$VERSION_TAG" --repo "$RELEASE_REPO" "${ASSETS[@]}" --clobber
else
    echo "Creating new release $VERSION_TAG..."
    # Without a separate RELEASE_REPO the tag was just pushed, so make gh insist on it rather than create one
    VERIFY_TAG=()
    if [ "$RELEASE_REPO" = "$(git remote get-url origin | sed -E 's#^(git@github\.com:|https://github\.com/|ssh://git@github\.com/)##; s#\.git$##')" ]; then
        VERIFY_TAG=(--verify-tag)
    fi
    gh release create "$VERSION_TAG" "${ASSETS[@]}" \
        --repo "$RELEASE_REPO" \
        --title "RemoteDockerApp $VERSION_TAG" \
        --notes-file "$NOTES_FILE" \
        "${VERIFY_TAG[@]+"${VERIFY_TAG[@]}"}"
fi

echo -e "\n${BOLD}${GREEN}🎉 Release $VERSION_TAG successfully published!${RESET}"
gh release view "$VERSION_TAG" --repo "$RELEASE_REPO" --json url --jq .url
