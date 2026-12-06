#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
build_dir=${LQL_SHARED_ONLY_BUILD_DIR:-"$root/build/shared-only"}

sh "$root/scripts/check_owned_path.sh" "$build_dir"
build_dir=$(realpath -m -- "$build_dir")
cmake -S "$root" -B "$build_dir" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" \
  -DLQL_TARGET_ID=x86_64-linux-gnu \
  -DLQL_BUILD_STATIC=OFF \
  -DLQL_BUILD_SHARED=ON
cmake --build "$build_dir"
ctest --test-dir "$build_dir" --stop-on-failure --output-on-failure --no-tests=error

if [ ! -f "$build_dir/liblql.so" ]; then
  printf 'shared-only build: missing shared liblql artifact\n' >&2
  exit 1
fi
if [ -e "$build_dir/liblql.a" ]; then
  printf 'shared-only build: unexpectedly produced liblql.a\n' >&2
  exit 1
fi

cmake -P "$build_dir/check-sdk-stage.cmake"
scratch=$(mktemp -d "$build_dir/install-smoke.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$scratch"' EXIT
install_dir=$scratch/sdk
CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$build_dir" --prefix "$install_dir"
if [ -e "$install_dir/lib/liblql.a" ]; then
  printf 'shared-only build: unexpectedly installed liblql.a\n' >&2
  exit 1
fi
LQL_INSTALL_PREFIX="$install_dir" \
LQL_INSTALL_CONSUMER_DIR="$scratch/consumer" \
  sh "$root/scripts/check_install_tree.sh"

printf '%s\n' 'shared-only build: configured, built, and tested successfully'
