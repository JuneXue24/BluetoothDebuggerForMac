#!/bin/bash
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc Sources/BlueGlassDebugger/Models/MultiDeviceModels.swift Sources/BlueGlassDebugger/Models/Reliability.swift Sources/BlueGlassDebugger/Models/ProtocolModels.swift Tests/MultiDevice.swift -o "$tmp/check"
"$tmp/check"
