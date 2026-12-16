#!/usr/bin/env bash

# ==============================================================================
# RemoteDockerApp - Build & Bundle Script (local, never publishes)
#
# Usage: ./scripts/build-app.sh [--install] [--version X.Y.Z]
#   --install          also copy the bundle to /Applications (replacing an existing copy)
#   --version X.Y.Z    override MARKETING_VERSION for this build (release.sh passes the tag)
#
# Produces dist/RemoteDockerApp.app. scripts/release.sh reuses it before publishing.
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
    echo "Usage: $0 [--install] [--version X.Y.Z]"
    echo "  --install          copy the built app to /Applications"
    echo "  --version X.Y.Z    override the app's version (MARKETING_VERSION)"
}

INSTALL=false
VERSION=""
while [ $# -gt 0 ]; do
    case "$1" in
        --install) INSTALL=true ;;
        --version)
            if [ $# -lt 2 ]; then
                echo -e "${RED}Error: --version needs a value.${RESET}"
                exit 1
            fi
            VERSION="${2#v}"
            shift
            ;;
        -h|--help) usage; exit 0 ;;
        *)
            echo -e "${RED}Error: unknown argument '$1'. Run '$0 --help'.${RESET}"
            exit 1
            ;;
    esac
    shift
done

if ! command -v xcodebuild >/dev/null 2>&1; then
    echo -e "${RED}Error: xcodebuild not found. Install Xcode and run 'xcode-select -s /Applications/Xcode.app'.${RESET}"
    exit 1
fi

# 1. Build the Release app with Xcode: a universal binary (arm64 + x86_64) for macOS 14+.
#    Ad-hoc signed: this bundle is for GitHub releases and local installs, not the App Store, so it needs
#    no certificates or provisioning. Hardened Runtime stays on (all dependencies are linked statically,
#    so library validation has no foreign dylibs to reject). The App Sandbox stays off, see CLAUDE.md.
#    CURRENT_PROJECT_VERSION (CFBundleVersion) is the commit count, so every build from a new commit is newer.
#    Always a clean build: incremental builds can rewrite the SwiftNIO resource bundle's Info.plist after the
#    app was signed, which breaks its seal. Resolved packages in DerivedData are kept, so this stays quick.
BUILD_NUMBER="$(git rev-list --count HEAD 2>/dev/null || echo 1)"
VERSION_SETTINGS=(CURRENT_PROJECT_VERSION="$BUILD_NUMBER")
if [ -n "$VERSION" ]; then
    VERSION_SETTINGS+=(MARKETING_VERSION="$VERSION")
fi

echo -e "\n${BLUE}Building Release app with xcodebuild...${RESET}"
DERIVED_DATA="$PROJECT_DIR/build/DerivedData"
xcodebuild \
    -project "$PROJECT_NAME.xcodeproj" \
    -scheme "$PROJECT_NAME" \
    -configuration Release \
    -destination "generic/platform=macOS" \
    -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER= \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    "${VERSION_SETTINGS[@]}" \
    clean build -quiet

BUILT_APP="$DERIVED_DATA/Build/Products/Release/$APP_NAME.app"
if [ ! -d "$BUILT_APP" ]; then
    echo -e "${RED}Error: App bundle not found at $BUILT_APP${RESET}"
    exit 1
fi

DIST_DIR="$PROJECT_DIR/dist"
BUNDLE_DIR="$DIST_DIR/$APP_NAME.app"
mkdir -p "$DIST_DIR"
rm -rf "$BUNDLE_DIR"
ditto "$BUILT_APP" "$BUNDLE_DIR"

# 2. Verify the signature and report what was built
echo -e "\n${BLUE}Verifying bundle...${RESET}"
codesign --verify --deep --strict "$BUNDLE_DIR"
PLIST="$BUNDLE_DIR/Contents/Info.plist"
BUILT_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
BUILT_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$PLIST")"
ARCHS="$(lipo -archs "$BUNDLE_DIR/Contents/MacOS/$APP_NAME")"

echo -e "${GREEN}Built:${RESET} $BUNDLE_DIR"
echo -e "${GREEN}Version:${RESET} $BUILT_VERSION ($BUILT_BUILD), ${ARCHS}"

# 3. Optionally install into /Applications
if [ "$INSTALL" = true ]; then
    INSTALL_PATH="/Applications/$APP_NAME.app"
    echo -e "\n${BLUE}Installing to $INSTALL_PATH...${RESET}"

    if pgrep -f "$INSTALL_PATH/Contents/MacOS/$APP_NAME" >/dev/null 2>&1; then
        echo -e "${YELLOW}Warning: $APP_NAME is running from /Applications. Quit and reopen it to use the new build.${RESET}"
    fi

    rm -rf "$INSTALL_PATH"
    # ditto preserves the code signature, permissions and extended attributes
    ditto "$BUNDLE_DIR" "$INSTALL_PATH"
    echo -e "${GREEN}Installed:${RESET} $INSTALL_PATH"
fi

echo -e "\n${BOLD}${GREEN}Done.${RESET}"
