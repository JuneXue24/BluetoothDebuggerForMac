#!/bin/bash
set -eu
cd "$(dirname "$0")"
s=Sources/BlueGlassDebugger
tmp=$(mktemp -d)
trap 'rm -f "$tmp/check"; rmdir "$tmp"' EXIT
swiftc -D UI_TEST -target arm64-apple-macos14 "$s"/{Models,Services}/*.swift Tests/main.swift -o "$tmp/check"
"$tmp/check"
