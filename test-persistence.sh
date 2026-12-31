#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc -parse-as-library "$s/ProtocolModels.swift" "$s/WorkspaceModels.swift" "$s/CommunicationLog.swift" Tests/PersistenceChecks.swift -o "$tmp/check"
"$tmp/check"
