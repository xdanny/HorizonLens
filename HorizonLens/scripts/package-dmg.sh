#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$(cd "$script_dir/.." && pwd)"
cd "$project_dir"

CONFIGURATION="release"
UNIVERSAL="false"
APP_BUNDLE=""
SIGN_IDENTITY="${HORIZONLENS_SIGN_IDENTITY:--}"
OUTPUT_DIR="$project_dir/dist"
NOTARIZE="false"

usage() {
    cat <<'EOF'
Usage: package-dmg.sh [options]

Builds (or reuses) HorizonLens.app and packages a clean drag-to-Applications
macOS .dmg, a .zip archive, and SHA256SUMS.txt.

Options:
  --release               Build release configuration (default)
  --debug                 Build debug configuration
  --universal             Build a universal binary (arm64 + x86_64)
  --app <path>            Package an already-built HorizonLens.app
  --sign-identity <id>    Code-signing identity for distribution (default: "-" ad-hoc,
                          or HORIZONLENS_SIGN_IDENTITY; use "Developer ID Application: ..."
                          for public distribution, never "Apple Development:")
  --output-dir <dir>      Output directory (default: HorizonLens/dist)
  --notarize              Notarize and staple the .dmg (requires Apple notarization env vars)
  -h, --help              Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --release)
            CONFIGURATION="release"
            shift
            ;;
        --debug)
            CONFIGURATION="debug"
            shift
            ;;
        --universal)
            UNIVERSAL="true"
            shift
            ;;
        --app)
            [[ $# -ge 2 ]] || { echo "Missing value for --app" >&2; exit 2; }
            APP_BUNDLE="$2"
            shift 2
            ;;
        --sign-identity)
            [[ $# -ge 2 ]] || { echo "Missing value for --sign-identity" >&2; exit 2; }
            SIGN_IDENTITY="$2"
            shift 2
            ;;
        --output-dir)
            [[ $# -ge 2 ]] || { echo "Missing value for --output-dir" >&2; exit 2; }
            OUTPUT_DIR="$2"
            shift 2
            ;;
        --notarize)
            NOTARIZE="true"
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

if [[ "$SIGN_IDENTITY" == "auto" ]]; then
    echo "Error: package-dmg.sh requires an explicit Developer ID Application identity or \"-\" (ad-hoc), not \"auto\"." >&2
    exit 2
fi
if [[ "$SIGN_IDENTITY" == "Apple Development:"* ]]; then
    echo "Error: Apple Development certificates are for local testing only, not distributable DMGs. Use a Developer ID Application certificate or \"-\" (ad-hoc)." >&2
    exit 2
fi
if [[ "$NOTARIZE" == "true" && "$SIGN_IDENTITY" == "-" ]]; then
    echo "Error: --notarize requires a Developer ID Application --sign-identity." >&2
    exit 2
fi

tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/horizonlens-dmg.XXXXXX")"
cleanup() {
    rm -rf "$tmp_root"
}
trap cleanup EXIT

if [[ -z "$APP_BUNDLE" ]]; then
    APP_BUNDLE="$tmp_root/HorizonLens.app"
    build_args=("--$CONFIGURATION" --sign-identity "$SIGN_IDENTITY" --output "$APP_BUNDLE")
    if [[ "$UNIVERSAL" == "true" ]]; then
        build_args+=(--universal)
    fi
    "$script_dir/build-app.sh" "${build_args[@]}"
fi

if [[ ! -d "$APP_BUNDLE" ]]; then
    echo "App bundle not found: $APP_BUNDLE" >&2
    exit 1
fi

codesign --verify --deep --strict "$APP_BUNDLE"

app_sig_info="$(codesign -dvv "$APP_BUNDLE" 2>&1)"
if printf '%s\n' "$app_sig_info" | grep -qE '^Authority=Apple Development:'; then
    echo "Error: $APP_BUNDLE is signed with an Apple Development certificate, which is for local testing only and cannot be packaged into a distributable DMG. Rebuild with --ad-hoc or a Developer ID Application certificate." >&2
    exit 2
fi
if [[ "$NOTARIZE" == "true" ]] && ! printf '%s\n' "$app_sig_info" | grep -qE '^Authority=Developer ID Application:'; then
    echo "Error: --notarize requires $APP_BUNDLE to be signed with a Developer ID Application certificate." >&2
    exit 2
fi

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_BUNDLE/Contents/Info.plist")"
archs="$(lipo -archs "$APP_BUNDLE/Contents/MacOS/HorizonLensApp")"
if [[ "$archs" == *"arm64"* && "$archs" == *"x86_64"* ]]; then
    arch_label="universal"
else
    arch_label="${archs// /-}"
fi

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR="$(cd "$OUTPUT_DIR" && pwd)"
base_name="HorizonLens-${version}-${arch_label}"
dmg_path="$OUTPUT_DIR/${base_name}.dmg"
zip_path="$OUTPUT_DIR/${base_name}.zip"
sums_path="$OUTPUT_DIR/SHA256SUMS.txt"

stage_dir="$tmp_root/dmg-root"
mkdir -p "$stage_dir"
ditto "$APP_BUNDLE" "$stage_dir/HorizonLens.app"
ln -s /Applications "$stage_dir/Applications"

rm -f "$dmg_path" "$zip_path"
hdiutil create \
    -volname "HorizonLens" \
    -srcfolder "$stage_dir" \
    -ov \
    -format UDZO \
    -imagekey zlib-level=9 \
    "$dmg_path"

if [[ "$SIGN_IDENTITY" != "-" ]]; then
    codesign --force --sign "$SIGN_IDENTITY" --timestamp "$dmg_path"
fi

if [[ "$NOTARIZE" == "true" ]]; then
    if [[ -n "${APPLE_NOTARY_KEYCHAIN_PROFILE:-}" ]]; then
        xcrun notarytool submit "$dmg_path" --keychain-profile "$APPLE_NOTARY_KEYCHAIN_PROFILE" --wait
    elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" ]]; then
        xcrun notarytool submit "$dmg_path" \
            --apple-id "$APPLE_ID" \
            --team-id "$APPLE_TEAM_ID" \
            --password "$APPLE_APP_SPECIFIC_PASSWORD" \
            --wait
    else
        echo "Error: --notarize requires APPLE_NOTARY_KEYCHAIN_PROFILE or APPLE_ID + APPLE_TEAM_ID + APPLE_APP_SPECIFIC_PASSWORD." >&2
        exit 1
    fi
    xcrun stapler staple "$dmg_path"
    xcrun stapler validate "$dmg_path"
fi

ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$zip_path"

(
    cd "$OUTPUT_DIR"
    shasum -a 256 "$(basename "$dmg_path")" "$(basename "$zip_path")" > "$sums_path"
)

printf 'Packaged:\n  %s\n  %s\n  %s\n' "$dmg_path" "$zip_path" "$sums_path"
