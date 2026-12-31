#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc "$s/Reliability.swift" "$s/ProtocolModels.swift" "$s/CommunicationLog.swift" Tests/ReliabilityChecks.swift -o "$tmp/check"
"$tmp/check"
