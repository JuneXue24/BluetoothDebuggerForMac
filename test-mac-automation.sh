#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || { echo 'Requires Apple Silicon macOS'; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger
swiftc -D UI_TEST -target arm64-apple-macos14 -parse-as-library "$s"/Models/*.swift "$s"/Services/*.swift Tests/MacAutomationIntegration.swift -o "$tmp/check"
"$tmp/check"
