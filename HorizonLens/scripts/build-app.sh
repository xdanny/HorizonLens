#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$(cd "$script_dir/.." && pwd)"
cd "$project_dir"

configuration="debug"
swift_args=(-c debug)
if [[ "${1:-}" == "--release" ]]; then
    configuration="release"
    swift_args=(-c release)
elif [[ $# -gt 0 ]]; then
    echo "Usage: $0 [--release]" >&2
    exit 2
fi

swift build "${swift_args[@]}"
bin_path="$(swift build "${swift_args[@]}" --show-bin-path)"
app_bundle="build/HorizonLens.app"
rm -rf "$app_bundle"
mkdir -p "$app_bundle/Contents/MacOS" "$app_bundle/Contents/Resources"
cp "$bin_path/HorizonLensApp" "$app_bundle/Contents/MacOS/HorizonLensApp"
cp Resources/Info.plist "$app_bundle/Contents/Info.plist"
# Keep the app's localization catalogs at the bundle root as well as in SwiftPM's
# resource bundle, so Bundle.main can resolve them after codesigning/packaging.
cp -R Sources/HorizonLensCore/Resources/. "$app_bundle/Contents/Resources/"

codesign --force --deep --sign - "$app_bundle"
codesign --verify --strict --verbose=2 "$app_bundle"
printf 'Built and signed %s\n' "$app_bundle"
