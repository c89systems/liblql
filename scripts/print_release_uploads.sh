#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"

project=liblql
dist_dir=$(realpath -m -- "${LQL_DIST_DIR:-dist}")
output_dir=$dist_dir
mode=${1:---complete}
case "$mode" in
  --complete)
    if [ "$dist_dir" != "$root/dist" ]; then
      printf '%s\n' 'release upload list: requires the release inventory in dist/' >&2
      exit 1
    fi
    output_dir=dist
    ;;
  --verify-inventory) ;;
  *) printf 'release upload list: unknown option: %s\n' "$mode" >&2; exit 1 ;;
esac

manifests=$(find "$dist_dir" -maxdepth 1 -name "$project-*-CHECKSUMS" -type f |
  sort)
count=$(printf '%s\n' "$manifests" | sed '/^$/d' | wc -l | tr -d ' ')
if [ "$count" != 1 ]; then
  printf 'release upload list: expected exactly one checksum manifest, found %s\n' \
    "$count" >&2
  printf '%s\n' "$manifests" >&2
  exit 1
fi

manifest=$(printf '%s\n' "$manifests" | sed -n '1p')
. scripts/package_output.sh
if [ "$mode" = --complete ]; then
  lql_verify_package_manifest "$manifest"
  if ! lql_release_manifest_is_complete "$manifest"; then
    printf '%s\n' 'release upload list: expected the complete release artifact set' >&2
    exit 1
  fi
else
  lql_validate_checksum_records "$manifest"
fi
printf '%s/%s\n' "$output_dir" "${manifest##*/}"

awk '{print $2}' "$manifest" | sort | while IFS= read -r artifact; do
  path=$dist_dir/$artifact
  if [ ! -f "$path" ]; then
    printf 'release upload list: checksum-listed artifact is missing: %s\n' \
      "$path" >&2
    exit 1
  fi
  printf '%s/%s\n' "$output_dir" "$artifact"
done
