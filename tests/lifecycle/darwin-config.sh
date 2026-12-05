#!/usr/bin/env bash
# Verify actual presets and package entrypoints without a compiler or osxcross.
set -euo pipefail
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
work=$(mktemp -d "$root/build/tmp/darwin-config.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$work"' EXIT
fixture=$work/checkout
mkdir -p "$fixture/cmake" "$fixture/scripts" "$work/bin"
cp "$root/CMakePresets.json" "$fixture/"
cp "$root/scripts/"{package.sh,package_clql.sh,package_output.sh,remove_path.sh} "$fixture/scripts/"
: >"$fixture/cmake/cpkt-toolchain.cmake"
printf fixture >"$fixture/LICENSE"
printf fixture >"$fixture/README.md"
for script in deps.sh check_owned_path.sh; do
  printf '#!/bin/sh\nexit 0\n' >"$fixture/scripts/$script"
done
# Stop at staging after configuration/build. Running CTest for Darwin is a
# separate failure, so enabling test compilation cannot enable cross execution.
printf '#!/bin/sh\nexit 73\n' >"$fixture/scripts/create_tar_gz.sh"
cat >"$fixture/CMakeLists.txt" <<'PROJECT'
cmake_minimum_required(VERSION 3.20)
project(darwin_configuration NONE)
option(BUILD_TESTING "" ON)
option(LQL_BUILD_STATIC "" ON)
option(LQL_BUILD_SHARED "" ON)
option(LQL_BUILD_BINARY "" ON)
option(LQL_CLQL_STATIC "" OFF)
option(LQL_BUILD_DIRECT_PROBE "" ON)
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/generated/include/lql")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/generated/include/lql/version.h"
  "#define LQL_VERSION \"0.0.0\"\n")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/clql" "fixture")
PROJECT
export REAL_CMAKE
REAL_CMAKE=$(command -v cmake)
cat >"$work/bin/cmake" <<'CMAKE'
#!/bin/sh
case "$1" in
  --build) exit "${DENY_BUILD:-0}" ;;
  --install) exit 73 ;;
  --preset) [ "${DENY_BUILD:-0}" = 0 ] || exit "$DENY_BUILD" ;;
esac
exec "$REAL_CMAKE" "$@"
CMAKE
printf '#!/bin/sh\nexit 89\n' >"$work/bin/ctest"
chmod +x "$work/bin/cmake" "$work/bin/ctest"
export PATH="$work/bin:$PATH"
export LQL_DIST_DIR=dist
export LQL_BINARY_PACKAGE_DIR=build/package-binary
cd "$fixture"
preset=arm64-apple-darwin-release
cache=$fixture/build/$preset/CMakeCache.txt
fail() { printf 'Darwin configuration: %s\n' "$*" >&2; exit 1; }
check_cache() {
  local variable expected actual
  for variable in BUILD_TESTING LQL_BUILD_STATIC LQL_BUILD_SHARED LQL_BUILD_BINARY LQL_CLQL_STATIC LQL_BUILD_DIRECT_PROBE; do
    expected=ON
    [[ "$variable" != LQL_BUILD_DIRECT_PROBE ]] || expected=OFF
    actual=$(sed -n "s/^$variable:BOOL=//p" "$cache")
    [[ "$actual" == "$expected" ]] || fail "$variable=$actual, expected $expected"
  done
}
poison_cache() {
  cmake --preset "$preset" -DBUILD_TESTING=OFF -DLQL_BUILD_STATIC=OFF \
    -DLQL_BUILD_SHARED=OFF -DLQL_BUILD_BINARY=OFF -DLQL_CLQL_STATIC=OFF \
    -DLQL_BUILD_DIRECT_PROBE=ON >"$work/configure.log" 2>&1
}
cmake --preset "$preset" >"$work/configure.log" 2>&1
check_cache
poison_cache
cmake --preset "$preset" >"$work/configure.log" 2>&1
check_cache
poison_cache
status=0
cmake --preset "$preset" \
  -DCMAKE_INSTALL_BINDIR:PATH="$fixture/build/elsewhere" \
  -DCMAKE_INSTALL_LIBDIR:PATH="$fixture/build/elsewhere" \
  -DCMAKE_INSTALL_INCLUDEDIR:PATH="$fixture/build/elsewhere" \
  -DCMAKE_INSTALL_DATADIR:PATH="$fixture/build/elsewhere" >"$work/configure.log" 2>&1
sh scripts/package.sh arm64-apple-darwin >"$work/sdk.log" 2>&1 || status=$?
if [[ "$status" != 73 ]]; then
  cat "$work/sdk.log"
  fail "SDK packaging stopped with $status before staging"
fi
check_cache
for entry in BINDIR:bin LIBDIR:lib INCLUDEDIR:include DATADIR:share; do
  grep -Fx "CMAKE_INSTALL_${entry%:*}:PATH=${entry#*:}" "$cache" >/dev/null ||
    fail "packaging retained an unsafe install destination for ${entry%:*}"
done
touch dist/liblql-0.0.0-CHECKSUMS dist/liblql-0.0.0-arm64-apple-darwin.tar.gz
status=0
DENY_BUILD=86 sh scripts/package_clql.sh arm64-apple-darwin >"$work/cli.log" 2>&1 ||
  status=$?
if [[ "$status" != 73 ]]; then
  cat "$work/cli.log"
  fail "CLI packaging stopped with $status before staging the prepared binary"
fi
printf 'Darwin configuration: cold/warm presets compile tests once and stage the SDK and CLI without cross execution\n'

# The binary scope validates physical ownership even from a logical checkout path.
ln -s "$fixture" "$work/checkout-alias"
cd -L "$work/checkout-alias"
status=0
sh scripts/package.sh x86_64-linux-gnu binary >"$work/alias-sdk.log" 2>&1 || status=$?
if [[ "$status" != 73 ]]; then
  cat "$work/alias-sdk.log"
  fail "binary SDK from a checkout alias stopped with $status before staging"
fi
touch build/package-binary/liblql-0.0.0-x86_64-linux-gnu.tar.gz
printf 'fixture  liblql-0.0.0-x86_64-linux-gnu.tar.gz\n' >build/package-binary/liblql-0.0.0-BINARY-SHA256
status=0
DENY_BUILD=86 sh scripts/package_clql.sh x86_64-linux-gnu binary >"$work/alias-cli.log" 2>&1 ||
  status=$?
if [[ "$status" != 73 ]]; then
  cat "$work/alias-cli.log"
  fail "binary CLI from a checkout alias stopped with $status before staging"
fi
printf 'Binary packaging: a checkout alias can stage both native archives\n'
