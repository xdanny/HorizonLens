#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${HORIZONLENS_REPO_URL:-https://github.com/xdanny/HorizonLens.git}"
REF="${HORIZONLENS_REF:-main}"
APPLICATIONS_DIR="/Applications"
CONFIGURATION="release"
UNIVERSAL="false"
SIGN_IDENTITY="${HORIZONLENS_SIGN_IDENTITY:-auto}"
LAUNCH_APP="true"
DEMO_MODE="false"

usage() {
    cat <<'EOF'
HorizonLens macOS Clean Installer

Usage:
  ./scripts/install.sh [options]
  curl -fsSL https://raw.githubusercontent.com/xdanny/HorizonLens/main/scripts/install.sh | bash
  curl -fsSL https://raw.githubusercontent.com/xdanny/HorizonLens/main/scripts/install.sh | bash -s -- --user

Options:
  --user                     Install to ~/Applications instead of /Applications (no admin needed)
  --applications-dir <dir>   Custom Applications directory (default: /Applications)
  --universal                Build a universal binary (arm64 + x86_64)
  --debug                    Build debug configuration instead of release
  --sign-identity <id>       Code-signing identity ("auto", "-", or certificate name/hash)
                             Default: "auto" (uses your local Apple certificate if present so
                             macOS preserves Calendar permissions across updates, else ad-hoc)
  --ad-hoc                   Force ad-hoc code signing ("-")
  --ref <branch-or-tag>      Git ref to clone when run remotely (default: main)
  --no-launch                Do not open HorizonLens after installing
  --demo                     Open HorizonLens in Demo Mode after installing
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --user)
            APPLICATIONS_DIR="$HOME/Applications"
            shift
            ;;
        --applications-dir)
            [[ $# -ge 2 ]] || { echo "Missing value for --applications-dir" >&2; exit 2; }
            APPLICATIONS_DIR="$2"
            shift 2
            ;;
        --universal)
            UNIVERSAL="true"
            shift
            ;;
        --debug)
            CONFIGURATION="debug"
            shift
            ;;
        --sign-identity)
            [[ $# -ge 2 ]] || { echo "Missing value for --sign-identity" >&2; exit 2; }
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --ad-hoc)
            SIGN_IDENTITY="-"
            shift
            ;;
        --ref)
            [[ $# -ge 2 ]] || { echo "Missing value for --ref" >&2; exit 2; }
            REF="$2"
            shift 2
            ;;
        --no-launch)
            LAUNCH_APP="false"
            shift
            ;;
        --demo)
            DEMO_MODE="true"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

# 1. Verify macOS and minimum OS version (macOS 12+ to run; macOS 14.5+ / Swift 6+ to build from source)
if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "Error: HorizonLens only runs on macOS." >&2
    exit 1
fi

macos_version="$(sw_vers -productVersion)"
macos_major="${macos_version%%.*}"
if [[ "$macos_major" -lt 12 ]]; then
    echo "Error: HorizonLens requires macOS 12 Monterey or later (found macOS $macos_version)." >&2
    exit 1
fi

# 2. Verify Swift 6.0+ toolchain BEFORE cloning (Package.swift uses swift-tools-version: 6.0)
if ! command -v swift >/dev/null 2>&1; then
    cat >&2 <<'EOF'
Error: Swift 6.0+ toolchain not found.

Building HorizonLens from source requires Swift 6.0+ (Xcode 16+ / macOS 14.5 Sonoma or later):
  xcode-select --install

On macOS 12–14.4 (or without Xcode tools), download a prebuilt HorizonLens.dmg from GitHub Releases:
  https://github.com/xdanny/HorizonLens/releases
EOF
    exit 1
fi

swift_version="$(swift --version 2>&1 | head -n 1)"
swift_semver="$(printf '%s\n' "$swift_version" | sed -nE 's/.*Swift version ([0-9]+\.[0-9]+).*/\1/p')"
swift_major="${swift_semver%%.*}"
if [[ -z "$swift_major" || "$swift_major" -lt 6 ]]; then
    cat >&2 <<EOF
Error: Building HorizonLens from source requires Swift 6.0 or later (Xcode 16+ on macOS 14.5 Sonoma or later).
Found: ${swift_version:-unknown} (on macOS $macos_version)

Update Xcode / Command Line Tools, or download a prebuilt HorizonLens.dmg (runs on macOS 12+) from:
  https://github.com/xdanny/HorizonLens/releases
EOF
    exit 1
fi

printf '==> Environment: macOS %s (%s) | %s\n' "$macos_version" "$(uname -m)" "$swift_version"

# 3. Locate local checkout or shallow-clone into a temporary directory
tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/horizonlens-install.XXXXXX")"
cleanup() {
    rm -rf "$tmp_root"
}
trap cleanup EXIT

repo_root=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    candidate_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
    if [[ -f "$candidate_root/HorizonLens/Package.swift" ]]; then
        repo_root="$candidate_root"
    fi
fi

if [[ -z "$repo_root" && -f "$PWD/HorizonLens/Package.swift" ]]; then
    repo_root="$PWD"
fi

if [[ -z "$repo_root" ]]; then
    if ! command -v git >/dev/null 2>&1; then
        echo "Error: git is required for remote installation." >&2
        exit 1
    fi
    printf '==> Cloning HorizonLens (%s) into temporary workspace...\n' "$REF"
    git clone --depth 1 --branch "$REF" "$REPO_URL" "$tmp_root/repo"
    repo_root="$tmp_root/repo"
else
    printf '==> Using local checkout: %s\n' "$repo_root"
fi

# 4. Build and sign HorizonLens.app into staging directory
staged_app="$tmp_root/HorizonLens.app"
build_args=("--$CONFIGURATION" --sign-identity "$SIGN_IDENTITY" --output "$staged_app")
if [[ "$UNIVERSAL" == "true" ]]; then
    build_args+=(--universal)
fi

printf '==> Building HorizonLens.app (%s%s)...\n' \
    "$CONFIGURATION" \
    "$([[ "$UNIVERSAL" == "true" ]] && printf ', universal' || printf '')"
"$repo_root/HorizonLens/scripts/build-app.sh" "${build_args[@]}"

# 5. Quit any running instance cleanly before replacing the bundle
if pgrep -x HorizonLensApp >/dev/null 2>&1 || pgrep -x HorizonLens >/dev/null 2>&1; then
    printf '==> Stopping running HorizonLens instance...\n'
    osascript -e 'tell application id "com.horizonlens.app" to quit' >/dev/null 2>&1 || true
    for _ in 1 2 3 4 5; do
        if ! pgrep -x HorizonLensApp >/dev/null 2>&1; then
            break
        fi
        sleep 0.4
    done
    pkill -x HorizonLensApp 2>/dev/null || true
    pkill -x HorizonLens 2>/dev/null || true
fi

# 6. Install atomically into Applications directory
mkdir -p "$APPLICATIONS_DIR" 2>/dev/null || true
dest_app="$APPLICATIONS_DIR/HorizonLens.app"
dest_tmp="$APPLICATIONS_DIR/.HorizonLens.app.installing.$$"

need_sudo="false"
if [[ ! -w "$APPLICATIONS_DIR" ]]; then
    need_sudo="true"
fi

run_install_cmd() {
    if [[ "$need_sudo" == "true" ]]; then
        sudo "$@"
    else
        "$@"
    fi
}

printf '==> Installing to %s...\n' "$dest_app"
run_install_cmd mkdir -p "$APPLICATIONS_DIR"
run_install_cmd rm -rf "$dest_tmp"
run_install_cmd ditto "$staged_app" "$dest_tmp"
run_install_cmd rm -rf "$dest_app"
run_install_cmd mv "$dest_tmp" "$dest_app"
run_install_cmd xattr -dr com.apple.quarantine "$dest_app" 2>/dev/null || true

# 7. Verify installed bundle and register with LaunchServices
codesign --verify --deep --strict "$dest_app"

lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -x "$lsregister" ]]; then
    "$lsregister" -f "$dest_app" >/dev/null 2>&1 || true
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$dest_app/Contents/Info.plist" 2>/dev/null || echo 'unknown')"
printf '\nInstalled HorizonLens %s to %s\n' "$version" "$dest_app"

if [[ "$LAUNCH_APP" == "true" ]]; then
    if [[ "$DEMO_MODE" == "true" ]]; then
        printf '==> Launching HorizonLens in Demo Mode...\n'
        open "$dest_app" --args --demo
    else
        printf '==> Launching HorizonLens...\n'
        open "$dest_app"
    fi
else
    printf 'Run `open "%s"` (or `open "%s" --args --demo`) when ready.\n' "$dest_app" "$dest_app"
fi
