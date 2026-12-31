#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || { echo 'Requires Apple Silicon macOS'; exit 1; }
s=Sources/BlueGlassDebugger
extra_flags=()
if [[ -n "${SWIFTC_EXTRA_FLAGS:-}" ]]; then
  # shellcheck disable=SC2206
  extra_flags=($SWIFTC_EXTRA_FLAGS)
fi
xcrun --sdk macosx swiftc ${extra_flags[@]+"${extra_flags[@]}"} -target arm64-apple-macos14 -sdk "$(xcrun --sdk macosx --show-sdk-path)" -parse-as-library -typecheck "$s"/*.swift "$s"/*/*.swift
