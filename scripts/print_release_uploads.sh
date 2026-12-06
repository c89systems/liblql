#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"
dist_dir=$(realpath -m -- "${LQL_DIST_DIR:-dist}")
if [ "$dist_dir" != "$root/dist" ]; then
  printf '%s\n' 'release upload list: requires the release inventory in dist/' >&2
  exit 1
fi

. scripts/package_output.sh
checksum_suffix=CHECKSUMS
manifest=$(lql_package_manifest)
lql_verify_package_manifest "$manifest"
if ! lql_release_manifest_is_complete "$manifest"; then
  printf '%s\n' 'release upload list: expected the complete release artifact set' >&2
  exit 1
fi
printf 'dist/%s\n' "${manifest##*/}"
awk '{ print "dist/" $2 }' "$manifest" | LC_ALL=C sort
