#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc -parse-as-library "$s/AnalysisModels.swift" "$s/AnalysisProtocol.swift" "$s/EmbeddedModels.swift" "$s/EmbeddedAnalysis.swift" "$s/EmbeddedCode.swift" Sources/BlueGlassDebugger/Services/CaptureRecorder.swift Tests/AnalysisChecks.swift -o "$tmp/check"
"$tmp/check"
