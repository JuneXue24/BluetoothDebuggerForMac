#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || { echo 'Requires Apple Silicon macOS and graphical session'; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger
swiftc -D UI_TEST -target arm64-apple-macos14 -parse-as-library "$s"/*/*.swift Tests/Layout.swift -o "$tmp/layout"
mkdir -p LayoutResults
(cd LayoutResults && "$tmp/layout")
