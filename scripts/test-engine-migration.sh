#!/bin/bash
# 经典/智能音形双内置引擎插件：校验规则、4 类升级迁移、单选互斥防全关、builtScheme 与 table 优先级单测。
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cp "$ROOT/scripts/test-engine-migration.swift" "$T/main.swift"
CLANG_MODULE_CACHE_PATH="$T/clang" SWIFTC_MODULE_CACHE_PATH="$T/swift" TMPDIR="$T" \
  swiftc "$ROOT/sources/NovaPlugins.swift" "$ROOT/sources/NovaAuxGen.swift" "$T/main.swift" -o "$T/t"
"$T/t" "$ROOT/plugins"
