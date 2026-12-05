#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

target=${1:-x86_64-linux-gnu}
scope=${2:-release}
products=${3:-sdk}
if [ "$scope" = binary ] && [ "$target" != x86_64-linux-gnu ]; then
  printf 'binary rehearsal: expected native target x86_64-linux-gnu, got %s\n' "$target" >&2
  exit 1
fi
case "$scope:$products" in
  *:sdk|*:sdk-and-cli|binary:cli) ;;
  *) printf 'package: unknown product selection: %s\n' "$products" >&2; exit 1 ;;
esac
project=liblql
preset=${target}-release
build_dir=build/$preset
. scripts/package_output.sh
lql_package_output "$scope"
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
if [ "$checksum_suffix" = BINARY-SHA256 ]; then
  checksum_mode=reset
fi
version_header=$build_dir/generated/include/lql/version.h
build_testing=OFF

case "$target" in
  arm64-apple-darwin) build_testing=ON ;;
esac

if [ "$products" != cli ]; then
  sh scripts/deps.sh "$target" >/dev/null
  cmake --preset "$preset" \
    -DBUILD_TESTING="$build_testing" \
    -DLQL_BUILD_STATIC=ON \
    -DLQL_BUILD_SHARED=ON \
    -DLQL_BUILD_BINARY=ON \
    -DLQL_CLQL_STATIC=ON \
    -DLQL_BUILD_DIRECT_PROBE=OFF \
    -DLQL_INSTALL=ON \
    -DCMAKE_INSTALL_BINDIR:PATH=bin \
    -DCMAKE_INSTALL_LIBDIR:PATH=lib \
    -DCMAKE_INSTALL_INCLUDEDIR:PATH=include \
    -DCMAKE_INSTALL_DATADIR:PATH=share
  cmake --build --preset "$preset"
fi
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

if [ "$products" = cli ]; then
  if [ "$binary_manifest" != "$checksums" ] || [ ! -f "$archive" ] ||
     ! lql_binary_owns "$root_name.tar.gz"; then
    printf '%s\n' 'binary rehearsal: build and stage the SDK before appending the CLI' >&2
    exit 1
  fi
else
  lql_reset_package_workspace "$stage"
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
  CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$build_dir" --prefix "$stage"
  lql_write_package "$archive" "$checksums" "$root_name" "$checksum_mode"
  printf 'package: wrote %s and %s\n' "$archive" "$checksums"
fi

if [ "$products" != sdk ]; then
  root_name=clql-$version-$target
  stage=$package_stage/$root_name
  archive=$dist_dir/$root_name.tar.gz
  lql_reset_package_workspace "$stage"
  CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$build_dir" --prefix "$stage" --component clql
  lql_write_package "$archive" "$checksums" "$root_name" append
  printf 'package: wrote %s and %s\n' "$archive" "$checksums"
fi
