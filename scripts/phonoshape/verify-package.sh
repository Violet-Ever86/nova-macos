#!/bin/bash
# Validate the same offline bytes with both current hosts. Neither host is installed.
set -euo pipefail
MAC=$(cd "$(dirname "$0")/../.." && pwd)
WIN="${NOVA_WINDOWS_DIR:-$MAC/../nova-windows}"
P="${NOVA_MARKET_REPO:-$MAC/../nova-plugins}"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
archive=$1
digest=$2
test "$(shasum -a 256 "$archive" | cut -c1-64)" = "$digest"
python3 -IB "$P/scripts/novaplugin.py" check "$archive"
python3 -IB "$MAC/scripts/novaplugin.py" check "$archive"
folder="$T/smart-phonoshape"
python3 -I -m zipfile -e "$archive" "$folder"
diff -r "$folder" "$P/examples/smart-phonoshape"
clang++ -std=c++17 -I"$WIN/include" "$WIN/nova/tests/plugins/novaplugin_check.cpp" -o "$T/windows"
swiftc -module-cache-path "$T/cache" "$MAC/sources/NovaPlugins.swift" \
  "$WIN/nova/tests/plugins/novaplugin_check.swift" -o "$T/macos"
"$T/windows" "$folder"
"$T/macos" "$folder"
mkdir "$T/user"
"$T/windows" --install "$folder" "$MAC/plugins" "$T/user" "$MAC/nova-schema/nova_quanpin.txt"
"$T/windows" --scan "$MAC/plugins" "$T/user" | grep '^user/smart-phonoshape phonoshape .* ok'
# An old validator must reject the new type even if its version check is bypassed.
git -C "$MAC" show v1.0.6.2:scripts/novaplugin.py > "$T/old.py"
if python3 -IB "$T/old.py" check "$archive" > "$T/old.log"; then exit 1; fi
grep 'type 只能是' "$T/old.log"
