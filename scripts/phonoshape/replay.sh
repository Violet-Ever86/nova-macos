#!/bin/bash
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
APP=${NOVA_APP:-"$ROOT/build-release/Build/Products/Release/Squirrel.app"}
FW="$APP/Contents/Frameworks"
SS="$APP/Contents/SharedSupport"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir "$T/user" "$T/shared" "$T/log"
if [[ -n "${NOVA_PS_SEED_MEMORY:-}" ]]; then
  mkdir "$T/user/nova_lm"
  cp "$NOVA_PS_SEED_MEMORY" "$T/user/nova_lm/personal_memory.tsv"
fi
for f in "$SS"/*; do
  case "${f##*/}" in
    lua|nova.schema.yaml)
      if [[ "${NOVA_PS_BUNDLED:-0}" != 1 ]]; then f="$ROOT/nova-schema/${f##*/}"; fi
      ln -s "$f" "$T/shared/"
      ;;
    *) ln -s "$f" "$T/shared/" ;;
  esac
done
printf 'patch:\n  translator/enable_user_dict: false\n' > "$T/user/nova.custom.yaml"
clang++ -std=c++17 -O2 "$ROOT/scripts/phonoshape/probe.cc" -I"$ROOT" -L"$FW" -lrime.1 -Wl,-rpath,"$FW" -o "$T/probe"
# Keep relative-path model files inside the temporary session, not the signed app.
mkdir "$T/work"
cd "$T/work"
"$T/probe" "$T/shared" "$T/user" "$T/log"
if grep -Ei 'lua.*(error|failed)|stack traceback' "$T/log/"* 2>/dev/null >&2; then exit 6; fi
if [[ -n "${NOVA_PS_SEED_MEMORY:-}" ]]; then
  cmp "$NOVA_PS_SEED_MEMORY" "$T/user/nova_lm/personal_memory.tsv"
fi
if [[ -n "${NOVA_CHECK_PS_STORE:-}" ]]; then
  for f in nova_learned.txt nova_learned_apps.txt nova_picked.txt nova_bounds.txt nova_pairs.txt \
           nova_lm/personal_memory.tsv nova_lm/personal_memory_apps.tsv; do
    [[ ! -s "$T/user/$f" ]] || ! grep -qv '^#' "$T/user/$f" || exit 7
  done
  cat "$T/user/nova_phonoshape_choices.tsv" >&2
fi
