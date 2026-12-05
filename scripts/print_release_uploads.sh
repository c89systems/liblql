#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

project=liblql
dist_dir=${LQL_DIST_DIR:-dist}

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
if [ "${1:-}" = --complete ]; then
  . scripts/package_output.sh
  version=${manifest##*/liblql-}
  version=${version%-CHECKSUMS}
  listed=$(awk '{print $2}' "$manifest" | LC_ALL=C sort)
  targets=$lql_linux_release_targets
  if printf '%s\n' "$listed" | grep -q -- "-$lql_darwin_release_target\.tar\.gz\$"; then
    targets="$targets $lql_darwin_release_target"
  fi
  expected=$(
    printf '%s\n' "$project-$version.tar.gz" "$project-lua-$version.tar.gz" \
      "$project-$version-1.rockspec" "$project-$version-1.src.rock"
    for target in $targets; do
      printf '%s\n' "$project-$version-$target.tar.gz" "clql-$version-$target.tar.gz"
    done
  )
  if [ "$listed" != "$(printf '%s\n' "$expected" | LC_ALL=C sort)" ]; then
    printf '%s\n' 'release upload list: expected the complete release artifact set' >&2
    exit 1
  fi
fi
printf '%s\n' "$manifest"

awk '{print $2}' "$manifest" | sort | while IFS= read -r artifact; do
  path=$dist_dir/$artifact
  if [ ! -f "$path" ]; then
    printf 'release upload list: checksum-listed artifact is missing: %s\n' \
      "$path" >&2
    exit 1
  fi
  printf '%s\n' "$path"
done
