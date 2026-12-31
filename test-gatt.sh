#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc "$s/GATTExplorerModels.swift" "$s/MultiDeviceModels.swift" "$s/Reliability.swift" "$s/ProtocolModels.swift" Tests/GATTExplorerChecks.swift -o "$tmp/check"
"$tmp/check"
