#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# The original test also uses AppKit/AppState and macOS Foundation GBK encoding.
# Extract only the platform-neutral assertions, leaving original Tests/main.swift untouched.
awk '/MainActor.assumeIsolated/{exit} !/DataTextEncoding.gbk/' Tests/main.swift > "$tmp/main.swift"
swiftc Sources/BlueGlassDebugger/Models/ProtocolModels.swift "$tmp/main.swift" -o "$tmp/check"
"$tmp/check"
