#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$(cd "$script_dir/.." && pwd)"
cd "$project_dir"

configuration="debug"
universal="false"
sign_identity="${HORIZONLENS_SIGN_IDENTITY:--}"
app_bundle="build/HorizonLens.app"

usage() {
    cat <<'EOF'
Usage: build-app.sh [options]

Options:
  --debug                 Build debug configuration (default)
  --release               Build optimized release configuration
  --universal             Build a universal binary (arm64 + x86_64)
  --sign-identity <id>    Code-signing identity (default: "-" ad-hoc, or HORIZONLENS_SIGN_IDENTITY)
  --output <path>         Output .app bundle path (default: build/HorizonLens.app)
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --debug)
            configuration="debug"
            shift
            ;;
        --release)
            configuration="release"
            shift
            ;;
        --universal)
            universal="true"
            shift
            ;;
        --sign-identity)
            [[ $# -ge 2 ]] || { echo "Missing value for --sign-identity" >&2; exit 2; }
            sign_identity="$2"
            shift 2
            ;;
        --output)
            [[ $# -ge 2 ]] || { echo "Missing value for --output" >&2; exit 2; }
            app_bundle="$2"
            shift 2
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

swift_args=(-c "$configuration")
if [[ "$universal" == "true" ]]; then
    swift_args+=(--arch arm64 --arch x86_64)
fi

swift build "${swift_args[@]}" --product HorizonLensApp
bin_path="$(swift build "${swift_args[@]}" --show-bin-path)"

executable_src="$bin_path/HorizonLensApp"
resource_bundle_src="$bin_path/HorizonLens_HorizonLensCore.bundle"

if [[ ! -f "$executable_src" ]]; then
    echo "Expected executable not found at: $executable_src" >&2
    exit 1
fi
if [[ ! -d "$resource_bundle_src" ]]; then
    echo "Expected SwiftPM resource bundle not found at: $resource_bundle_src" >&2
    exit 1
fi

rm -rf "$app_bundle"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"

cp "$executable_src" "$app_bundle/Contents/MacOS/HorizonLensApp"
cp Resources/Info.plist "$app_bundle/Contents/Info.plist"

# Bundle SwiftPM's HorizonLens_HorizonLensCore.bundle so Bundle.module resolves on any Mac.
cp -R "$resource_bundle_src" "$app_bundle/Contents/Resources/HorizonLens_HorizonLensCore.bundle"

# Keep localization catalogs at the bundle root too so macOS resolves CFBundleLocalizations cleanly.
cp -R Sources/HorizonLensCore/Resources/. "$app_bundle/Contents/Resources/"

if [[ -f Resources/AppIcon.icns ]]; then
    cp Resources/AppIcon.icns "$app_bundle/Contents/Resources/AppIcon.icns"
fi

# Strip any extended attributes (e.g., Finder metadata / provenance) before signing.
xattr -cr "$app_bundle" 2>/dev/null || true

entitlements_file="Resources/HorizonLens.entitlements"
if [[ ! -f "$entitlements_file" ]]; then
    echo "Expected entitlements file not found at: $entitlements_file" >&2
    exit 1
fi

codesign_args=(--force --deep --sign "$sign_identity" --entitlements "$entitlements_file")
if [[ "$sign_identity" != "-" ]]; then
    codesign_args+=(--options runtime --timestamp)
fi
codesign "${codesign_args[@]}" "$app_bundle"
codesign --verify --deep --strict --verbose=2 "$app_bundle"

printf 'Built and signed %s (%s%s)\n' \
    "$app_bundle" \
    "$configuration" \
    "$([[ "$universal" == "true" ]] && printf ', universal' || printf '')"
