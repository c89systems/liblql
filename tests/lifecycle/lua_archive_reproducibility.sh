#!/bin/sh
set -eu

sh scripts/check_owned_path.sh --no-symlinks build/tmp
work=$(mktemp -d "$PWD/build/tmp/lua-archive-reproducibility.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$work"' EXIT

for mask in 022 077; do
  (
    umask "$mask"
    LQL_PACKAGE_CHECKSUM_MODE=reset LQL_DIST_DIR="$work/$mask" sh scripts/package_lua.sh
  )
done

# Compare the inventory and the bytes, including the checksum manifest.
diff -qr "$work/022" "$work/077"
