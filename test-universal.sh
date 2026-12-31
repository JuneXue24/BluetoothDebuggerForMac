#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc -parse-as-library "$s/ProtocolModels.swift" "$s/MultiDeviceModels.swift" "$s/Reliability.swift" "$s/WorkspaceModels.swift" "$s/AutomationModels.swift" "$s/TransportModels.swift" Tests/UniversalChecks.swift -o "$tmp/check"
"$tmp/check"
