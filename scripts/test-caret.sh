#!/bin/bash
# 只回放模拟 IMK 客户端和显示器，不启动输入法、不发按键。
set -euo pipefail
cd "$(dirname "$0")/.."
out="$(mktemp -d)"
trap 'rm -r "$out"' EXIT
cp scripts/test-caret.swift "$out/main.swift"
TMPDIR="$out" swiftc -swift-version 5 -module-cache-path "$out/cache" \
  -import-objc-header sources/NovaCaret.h sources/NovaCaret.swift "$out/main.swift" -o "$out/test"
"$out/test"
