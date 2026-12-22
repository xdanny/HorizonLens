#!/usr/bin/env bash
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
project_dir="$(cd "$script_dir/.." && pwd)"
cd "$project_dir"

pkill -x HorizonLensApp 2>/dev/null || true
pkill -x HorizonLens 2>/dev/null || true
"$script_dir/build-app.sh"
open build/HorizonLens.app --args "$@"
