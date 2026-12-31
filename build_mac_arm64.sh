#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ $(uname -s) == Darwin && $(uname -m) == arm64 ]] || { echo 'Requires Apple Silicon macOS'; exit 1; }

app="蓝牙调试器.app"
s="Sources/BlueGlassDebugger"
opt_flag="-Onone"
sign_identity="-"
open_app=0
make_dmg=0
entitlements="Resources/BlueGlassDebugger.entitlements"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --release) opt_flag="-O" ;;
    --open) open_app=1 ;;
    --dmg) make_dmg=1 ;;
    --sign) shift; [[ $# -gt 0 ]] || { echo "--sign requires an identity"; exit 1; }; sign_identity="$1" ;;
    *) echo "Unknown option: $1"; exit 1 ;;
  esac
  shift
done

stage=$(mktemp -d "$PWD/.build-app.XXXXXX")
trap 'rm -rf "$stage"' EXIT
built="$stage/$app"
mkdir -p "$built/Contents/"{MacOS,Resources}

extra_flags=()
if [[ -n "${SWIFTC_EXTRA_FLAGS:-}" ]]; then
  # shellcheck disable=SC2206
  extra_flags=($SWIFTC_EXTRA_FLAGS)
fi

sdk_path=$(xcrun --sdk macosx --show-sdk-path)
xcrun --sdk macosx swiftc \
  ${extra_flags[@]+"${extra_flags[@]}"} \
  "$opt_flag" \
  -target arm64-apple-macos14 \
  -sdk "$sdk_path" \
  -parse-as-library \
  "$s"/*.swift "$s"/*/*.swift \
  -o "$built/Contents/MacOS/BlueGlassDebugger"

archs=$(lipo -archs "$built/Contents/MacOS/BlueGlassDebugger")
[[ "$archs" == *"arm64"* ]] || { echo "Expected arm64 binary, got: $archs"; exit 1; }

cp Resources/Info.plist "$built/Contents/"
cp Resources/AppIcon.icns "$built/Contents/Resources/"

sign_args=(--force --sign "$sign_identity")
if [[ -f "$entitlements" ]]; then
  sign_args+=(--entitlements "$entitlements")
fi
if [[ "$sign_identity" != "-" ]]; then
  sign_args+=(--options runtime --timestamp)
fi

codesign "${sign_args[@]}" "$built"
codesign --verify --deep --strict "$built"

backup=""
if [[ -e "$app" ]]; then
  backup="$app.backup.$(date +%Y%m%d-%H%M%S).$$"
  mv "$app" "$backup"
fi
if ! mv "$built" "$app"; then
  if [[ -n "$backup" ]]; then mv "$backup" "$app"; fi
  exit 1
fi
echo "Built and verified: $app ($archs, opt=$opt_flag, sign=$sign_identity)"
if [[ -n "$backup" ]]; then echo "Previous app retained: $backup"; fi
if [[ $open_app -eq 1 ]]; then open "$app"; fi
if [[ $make_dmg -eq 1 ]]; then
  dmg="蓝牙调试器-2.0.0-RC1-arm64.dmg"
  rm -f "$dmg"
  hdiutil create -srcfolder "$app" -volname "BlueGlassDebugger-RC1" "$dmg"
fi
