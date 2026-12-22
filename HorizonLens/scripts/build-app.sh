#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$(cd "$script_dir/.." && pwd)"
cd "$project_dir"

configuration="debug"
universal="false"
sign_identity="${HORIZONLENS_SIGN_IDENTITY:-auto}"
explicit_sign_identity="false"
if [[ -n "${HORIZONLENS_SIGN_IDENTITY:-}" && "${HORIZONLENS_SIGN_IDENTITY}" != "auto" ]]; then
    explicit_sign_identity="true"
fi
app_bundle="build/HorizonLens.app"

usage() {
    cat <<'EOF'
Usage: build-app.sh [options]

Options:
  --debug                 Build debug configuration (default)
  --release               Build optimized release configuration
  --universal             Build a universal binary (arm64 + x86_64)
  --sign-identity <id>    Code-signing identity ("auto", "-", or certificate name/hash)
                          Default: "auto" (prefers local Developer ID Application,
                          then Apple Development, falling back to "-" ad-hoc)
  --ad-hoc                Force ad-hoc code signing ("-")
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
            if [[ "$sign_identity" == "auto" ]]; then
                explicit_sign_identity="false"
            else
                explicit_sign_identity="true"
            fi
            shift 2
            ;;
        --ad-hoc)
            sign_identity="-"
            explicit_sign_identity="true"
            shift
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

resolved_identity_label=""
resolve_auto_identity() {
    local identities line hash label
    identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
    for prefix in "Developer ID Application:" "Apple Development:"; do
        line="$(printf '%s\n' "$identities" | grep -F "\"$prefix" | head -n 1 || true)"
        if [[ -n "$line" ]]; then
            hash="$(printf '%s\n' "$line" | sed -nE 's/^[[:space:]]*[0-9]+\)[[:space:]]+([0-9A-Fa-f]{40})[[:space:]]+"(.+)"$/\1/p')"
            label="$(printf '%s\n' "$line" | sed -nE 's/^[[:space:]]*[0-9]+\)[[:space:]]+([0-9A-Fa-f]{40})[[:space:]]+"(.+)"$/\2/p')"
            if [[ -n "$hash" ]]; then
                sign_identity="$hash"
                resolved_identity_label="$label"
                return 0
            fi
        fi
    done
    sign_identity="-"
    resolved_identity_label="ad-hoc"
}

if [[ "$sign_identity" == "auto" ]]; then
    resolve_auto_identity
else
    if [[ "$sign_identity" == "-" ]]; then
        resolved_identity_label="ad-hoc"
    else
        resolved_identity_label="$sign_identity"
    fi
fi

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

sign_bundle() {
    local identity="$1"
    local label="$2"
    local args=(--force --deep --sign "$identity" --entitlements "$entitlements_file")
    if [[ "$identity" != "-" ]]; then
        args+=(--options runtime)
        if [[ "$label" == "Developer ID Application:"* ]]; then
            args+=(--timestamp)
        fi
    fi
    codesign "${args[@]}" "$app_bundle"
}

if ! sign_bundle "$sign_identity" "$resolved_identity_label"; then
    if [[ "$explicit_sign_identity" == "true" || "$sign_identity" == "-" ]]; then
        exit 1
    fi
    echo "Warning: signing with \"$resolved_identity_label\" failed; falling back to ad-hoc signing." >&2
    sign_identity="-"
    resolved_identity_label="ad-hoc"
    sign_bundle "-" "ad-hoc"
fi

codesign --verify --deep --strict --verbose=2 "$app_bundle"

printf 'Built and signed %s (%s%s, %s)\n' \
    "$app_bundle" \
    "$configuration" \
    "$([[ "$universal" == "true" ]] && printf ', universal' || printf '')" \
    "$resolved_identity_label"
