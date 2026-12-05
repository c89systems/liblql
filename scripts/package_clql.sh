#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

target=${1:-x86_64-linux-gnu}
project=clql
library_project=liblql
preset=${target}-release
build_dir=build/$preset
dist_dir=${LQL_DIST_DIR:-dist}
sh "$root/scripts/check_owned_path.sh" "$dist_dir"
version_header=$build_dir/generated/include/lql/version.h

if [ ! -f "$version_header" ]; then
  printf 'package clql: missing generated version header: %s\n' "$version_header" >&2
  exit 1
fi
version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$version_header")
if [ -z "$version" ]; then
  printf 'package clql: unable to resolve version from %s\n' "$version_header" >&2
  exit 1
fi

root_name=$project-$version-$target
stage=build/package/$root_name
archive=$dist_dir/$root_name.tar.gz
checksums=$dist_dir/$library_project-$version-CHECKSUMS

sh scripts/remove_path.sh "$stage"
mkdir -p "$dist_dir"
if [ ! -f "$checksums" ] ||
   [ ! -f "$dist_dir/$library_project-$version-$target.tar.gz" ]; then
  printf 'package clql: prepare the SDK package for %s first\n' "$target" >&2
  exit 1
fi
cmake --install "$build_dir" --prefix "$stage" --component clql

sh scripts/create_tar_gz.sh build/package "$archive" "$root_name"

(
  cd "$dist_dir"
  sha256sum "$(basename "$archive")" >>"$(basename "$checksums")"
)

printf 'package clql: wrote %s and %s\n' "$archive" "$checksums"
