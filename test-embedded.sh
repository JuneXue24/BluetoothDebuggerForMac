#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s=Sources/BlueGlassDebugger/Models
swiftc -parse-as-library "$s/AnalysisModels.swift" "$s/AnalysisProtocol.swift" "$s/EmbeddedModels.swift" "$s/EmbeddedAnalysis.swift" "$s/EmbeddedCode.swift" Tests/EmbeddedChecks.swift -o "$tmp/check"
"$tmp/check" "$tmp"
for target in STM32F401RET6 STM32F407VGT6; do
  cp "$tmp/$target.h" "$tmp/bg_embedded.h"
  "${CC:-cc}" -std=c99 -Wall -Wextra -Werror -I"$tmp" Tests/EmbeddedCChecks.c -o "$tmp/ccheck"
  "$tmp/ccheck" "$tmp/swift-frame.bin" "$tmp/swift-adc.bin"
  echo "$target generated C99 host compile/run PASS"
  if command -v clang >/dev/null && [[ $(uname -s) != Darwin ]]; then
    printf '#include "bg_embedded.h"\nint bg_probe(uint8_t *b){return (int)bg_encode(b,16,b+8,2);}\n' > "$tmp/probe.c"
    clang --target=arm-none-eabi -mcpu=cortex-m4 -mthumb -ffreestanding -std=c99 -Wall -Wextra -Werror -I"$tmp" -c "$tmp/probe.c" -o "$tmp/probe.o"
    echo "$target Cortex-M4 freestanding object compile PASS (no BSP/link/flash)"
  fi
done
