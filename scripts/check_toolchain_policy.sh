#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
work=$root/build/toolchain-policy-check

sh "$root/scripts/remove_path.sh" "$work"
mkdir -p "$work"

if cmake -S "$root" -B "$work/rejected" -G Ninja -DCMAKE_TOOLCHAIN_FILE= >"$work/rejected.log" 2>&1; then
  printf '%s\n' 'toolchain policy: host Linux compiler was accepted' >&2
  exit 1
fi
if ! grep -F 'liblql Linux builds require the pinned Bootlin toolchain' \
  "$work/rejected.log" >/dev/null; then
  printf '%s\n' 'toolchain policy: missing actionable Bootlin rejection' >&2
  cat "$work/rejected.log" >&2
  exit 1
fi

printf '%s\n' 'toolchain policy check passed'
