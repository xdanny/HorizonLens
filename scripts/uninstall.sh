#!/usr/bin/env bash
set -euo pipefail

CUSTOM_DIR=""
PURGE_DATA="false"

usage() {
    cat <<'EOF'
HorizonLens macOS Uninstaller

Usage:
  ./scripts/uninstall.sh [options]

Options:
  --applications-dir <dir>   Remove HorizonLens.app from a specific directory
  --purge-data               Also remove preferences, caches, and saved application state
  -h, --help                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --applications-dir)
            [[ $# -ge 2 ]] || { echo "Missing value for --applications-dir" >&2; exit 2; }
            CUSTOM_DIR="$2"
            shift 2
            ;;
        --purge-data)
            PURGE_DATA="true"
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

# 1. Quit running HorizonLens instance cleanly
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

# 2. Remove installed app bundle(s)
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
targets=()
if [[ -n "$CUSTOM_DIR" ]]; then
    targets+=("$CUSTOM_DIR/HorizonLens.app")
else
    targets+=("/Applications/HorizonLens.app" "$HOME/Applications/HorizonLens.app")
fi

removed_any="false"
for app_path in "${targets[@]}"; do
    if [[ -d "$app_path" ]]; then
        if [[ -x "$lsregister" ]]; then
            "$lsregister" -u "$app_path" >/dev/null 2>&1 || true
        fi
        parent_dir="$(dirname "$app_path")"
        if [[ -w "$parent_dir" ]]; then
            rm -rf "$app_path"
        else
            sudo rm -rf "$app_path"
        fi
        printf 'Removed %s\n' "$app_path"
        removed_any="true"
    fi
done

if [[ "$removed_any" == "false" ]]; then
    printf 'No installed HorizonLens.app found in checked locations.\n'
fi

# 3. Optionally purge preferences and local app data
if [[ "$PURGE_DATA" == "true" ]]; then
    data_paths=(
        "$HOME/Library/Preferences/com.horizonlens.app.plist"
        "$HOME/Library/Caches/com.horizonlens.app"
        "$HOME/Library/Saved Application State/com.horizonlens.app.savedState"
        "$HOME/Library/Application Support/HorizonLens"
    )
    defaults delete com.horizonlens.app >/dev/null 2>&1 || true
    for path in "${data_paths[@]}"; do
        if [[ -e "$path" ]]; then
            rm -rf "$path"
            printf 'Removed %s\n' "$path"
        fi
    done
    printf 'Note: If you connected Google Calendar directly, remove the "com.horizonlens.app.google" item in Keychain Access.\n'
fi

printf 'HorizonLens uninstall complete.\n'
