#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc -parse-as-library "$s/ProtocolModels.swift" "$s/MultiDeviceModels.swift" "$s/Reliability.swift" "$s/GATTExplorerModels.swift" "$s/WorkspaceModels.swift" Tests/Stabilization152Checks.swift -o "$tmp/check"
"$tmp/check"
