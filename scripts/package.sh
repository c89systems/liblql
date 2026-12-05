#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

target=${1:-x86_64-linux-gnu}
project=liblql
preset=${target}-release
build_dir=build/$preset
. scripts/package_output.sh
lql_package_output "${2:-release}"
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
if [ "$checksum_suffix" = BINARY-SHA256 ]; then
  checksum_mode=reset
fi
version_header=$build_dir/generated/include/lql/version.h
build_testing=OFF

case "$target" in
  arm64-apple-darwin) build_testing=ON ;;
esac

sh scripts/deps.sh "$target" >/dev/null
cmake --preset "$preset" \
  -DBUILD_TESTING="$build_testing" \
  -DLQL_BUILD_STATIC=ON \
  -DLQL_BUILD_SHARED=ON \
  -DLQL_BUILD_BINARY=ON \
  -DLQL_CLQL_STATIC=ON \
  -DLQL_BUILD_DIRECT_PROBE=OFF
cmake --build --preset "$preset"
if [ ! -f "$version_header" ]; then
  printf 'package: missing generated version header: %s\n' "$version_header" >&2
  exit 1
fi
version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$version_header")
if [ -z "$version" ]; then
  printf 'package: unable to resolve version from %s\n' "$version_header" >&2
  exit 1
fi

root_name=$project-$version-$target
stage=$package_stage/$root_name
archive=$dist_dir/$root_name.tar.gz
checksums=$dist_dir/$project-$version-$checksum_suffix

sh scripts/remove_path.sh "$stage"
mkdir -p "$dist_dir" "$(dirname "$stage")"
if [ "$checksum_suffix" = BINARY-SHA256 ]; then
  lql_reset_binary_inventory
elif [ "$checksum_mode" != "append" ]; then
  sh scripts/remove_path.sh "$dist_dir"/$project-*.tar.gz \
    "$dist_dir"/clql-*.tar.gz \
    "$dist_dir"/$project-*-1.rockspec \
    "$dist_dir"/$project-*-1.src.rock \
    "$dist_dir"/$project-*-CHECKSUMS
fi
cmake --install "$build_dir" --prefix "$stage"

sh scripts/create_tar_gz.sh "$package_stage" "$archive" "$root_name"

(
  cd "$dist_dir"
  if [ "$checksum_mode" = "append" ]; then
    sha256sum "$(basename "$archive")" >>"$(basename "$checksums")"
  else
    sha256sum "$(basename "$archive")" >"$(basename "$checksums")"
  fi
)

printf 'package: wrote %s and %s\n' "$archive" "$checksums"
