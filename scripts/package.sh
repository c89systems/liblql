#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

target=${1:-x86_64-linux-gnu}
scope=${2:-release}
[ "$#" -le 2 ] || { printf 'usage: %s [target [scope]]\n' "$0" >&2; exit 1; }
if [ "$scope" = binary ] && [ "$target" != x86_64-linux-gnu ]; then
  printf 'binary rehearsal: expected native target x86_64-linux-gnu, got %s\n' "$target" >&2
  exit 1
fi
project=liblql
preset=${target}-release
build_dir=build/$preset
. scripts/package_output.sh
lql_package_output "$scope" writable
if [ "$scope" = release ]; then
  lql_check_release_package_output
fi
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
if [ "$checksum_suffix" = BINARY-SHA256 ]; then
  checksum_mode=reset
fi
version_header=$build_dir/generated/include/lql/version.h
expected_version=$(sh scripts/print_release_version.sh)
export LQL_VERSION_OVERRIDE="$expected_version"
build_testing=OFF

case "$target" in
  arm64-apple-darwin) build_testing=ON ;;
esac

lql_check_package_scratch "$build_dir"
lql_check_package_workspace "$package_stage"
if [ "$scope" != selected ]; then
  sh scripts/deps.sh "$target" >/dev/null
fi
cmake --preset "$preset" \
  -ULQL_VERSION_OVERRIDE \
  -DBUILD_TESTING="$build_testing" \
  -DLQL_BUILD_STATIC=ON \
  -DLQL_BUILD_SHARED=ON \
  -DLQL_BUILD_BINARY=ON \
  -DLQL_BUILD_LUA=OFF \
  -DLQL_BUILD_FUZZERS=OFF \
  -DLQL_CLQL_STATIC=ON \
  -DLQL_BUILD_DIRECT_PROBE=OFF \
  -DLQL_INSTALL=ON \
  -DCMAKE_INSTALL_BINDIR:PATH=bin \
  -DCMAKE_INSTALL_LIBDIR:PATH=lib \
  -DCMAKE_INSTALL_INCLUDEDIR:PATH=include \
  -DCMAKE_INSTALL_DATADIR:PATH=share
cmake --build --preset "$preset"
if [ ! -f "$version_header" ]; then
  printf 'package: missing generated version header: %s\n' "$version_header" >&2
  exit 1
fi
version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$version_header")
if [ "$version" != "$expected_version" ]; then
  printf 'package: expected version %s in %s, got %s\n' "$expected_version" "$version_header" "$version" >&2
  exit 1
fi

sdk_root=$project-$version-$target
cli_root=clql-$version-$target
checksums=$dist_dir/$project-$version-$checksum_suffix

mkdir -p "$dist_dir" "$package_stage"
package_stage=$(mktemp -d "$package_stage/run.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$package_stage"' EXIT
CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$build_dir" --prefix "$package_stage/$sdk_root"
CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$build_dir" --prefix "$package_stage/$cli_root" --component clql
lql_write_package "$checksums" "$checksum_mode" "$sdk_root.tar.gz" "$cli_root.tar.gz"
printf 'package: wrote %s and %s in %s\n' "$sdk_root.tar.gz" "$cli_root.tar.gz" "$dist_dir"
