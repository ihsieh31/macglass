#!/bin/zsh
# Builds MacGlass from this source and installs it. Needs Xcode.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh
./install.sh --app build/MacGlass.app "$@"
