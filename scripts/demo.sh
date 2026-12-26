#!/bin/zsh
# Runs the test version with a fake desktop. Reachable from this Mac only; never touches the real screen or input.
cd "$(dirname "$0")/.." && swift build 2>&1 | grep -E 'error|warning' ; exec env MACGLASS_STDOUT=1 .build/debug/MacGlass --demo --port ${1:-8787} --web Web
