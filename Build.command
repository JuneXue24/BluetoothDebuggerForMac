#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ $(uname -s) != Darwin || $(uname -m) != arm64 ]]; then
  echo '需要 Apple Silicon Mac。'; exit 1
fi
xcodebuild -version
./test-mac-typecheck.sh
./test-multi.sh
./test-reliability.sh
./test-gatt.sh
./test-workspace.sh
./test-stability.sh
./test-persistence.sh
./test-stabilization152.sh
./test-portable-protocol.sh
./test-automation.sh
./test-universal.sh
./test-analysis.sh
./test-embedded.sh
./test-rc1-portable.sh
./test.sh
./test-mac-session.sh
./test-mac-gatt.sh
./test-mac-workspace.sh
./test-mac-automation.sh
./test-mac-universal.sh
./test-mac-analysis.sh
./test-mac-rc1.sh
./build_mac_arm64.sh --release --open
