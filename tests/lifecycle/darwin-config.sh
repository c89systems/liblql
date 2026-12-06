#!/usr/bin/env bash
# Verify actual presets and package entrypoints without a compiler or osxcross.
set -euo pipefail
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
work=$(mktemp -d "$root/build/tmp/darwin-config.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$work"' EXIT
fixture=$work/checkout
mkdir -p "$fixture/cmake" "$fixture/scripts" "$work/bin"
cp "$root/CMakePresets.json" "$fixture/"
cp "$root/scripts/"{package.sh,package_output.sh,remove_path.sh} "$fixture/scripts/"
: >"$fixture/cmake/cpkt-toolchain.cmake"
printf '#!/bin/sh\necho 0.0.0\n' >"$fixture/scripts/print_release_version.sh"
printf fixture >"$fixture/LICENSE"
printf fixture >"$fixture/README.md"
for script in deps.sh check_owned_path.sh; do
  printf '#!/bin/sh\nexit 0\n' >"$fixture/scripts/$script"
done
# A local placeholder archive lets the fixture check both install components.
printf '#!/bin/sh\ntouch "$2"\n' >"$fixture/scripts/create_tar_gz.sh"
cat >"$fixture/CMakeLists.txt" <<'PROJECT'
cmake_minimum_required(VERSION 3.20)
project(darwin_configuration NONE)
option(BUILD_TESTING "" ON)
option(LQL_BUILD_STATIC "" ON)
option(LQL_BUILD_SHARED "" ON)
option(LQL_BUILD_BINARY "" ON)
option(LQL_CLQL_STATIC "" OFF)
option(LQL_BUILD_DIRECT_PROBE "" ON)
set(LQL_VERSION_OVERRIDE "" CACHE STRING "")
set(version "0.0.0")
if(LQL_VERSION_OVERRIDE)
  set(version "${LQL_VERSION_OVERRIDE}")
elseif(DEFINED ENV{LQL_VERSION_OVERRIDE})
  set(version "$ENV{LQL_VERSION_OVERRIDE}")
endif()
if(DEFINED ENV{FIXTURE_WRONG_HEADER})
  set(version "$ENV{FIXTURE_WRONG_HEADER}")
endif()
file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/generated/include/lql")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/generated/include/lql/version.h"
  "#define LQL_VERSION \"${version}\"\n")
file(WRITE "${CMAKE_CURRENT_BINARY_DIR}/clql" "fixture")
PROJECT
export REAL_CMAKE PACKAGE_TRACE=$work/package.trace
REAL_CMAKE=$(command -v cmake)
cat >"$work/bin/cmake" <<'CMAKE'
#!/bin/sh
if [ "$PWD" != "$(pwd -P)" ]; then
  printf 'package configure used the logical checkout path: %s\n' "$PWD" >&2
  exit 88
fi
case "$1" in
  --build) printf 'build\n' >>"$PACKAGE_TRACE"; exit 0 ;;
  --install)
    test -z "${DESTDIR:-}" && test "${CMAKE_INSTALL_MODE:-}" = COPY || exit 87
    case "$*" in
      *' --component clql') printf 'CLI\n' >>"$PACKAGE_TRACE" ;;
      *) printf 'SDK\n' >>"$PACKAGE_TRACE" ;;
    esac
    exit 0
    ;;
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
cmake --preset "$preset" \
  -DLQL_VERSION_OVERRIDE=0.4.1 \
  -DCMAKE_INSTALL_BINDIR:PATH="$fixture/build/elsewhere" \
  -DCMAKE_INSTALL_LIBDIR:PATH="$fixture/build/elsewhere" \
  -DCMAKE_INSTALL_INCLUDEDIR:PATH="$fixture/build/elsewhere" \
  -DCMAKE_INSTALL_DATADIR:PATH="$fixture/build/elsewhere" >"$work/configure.log" 2>&1
: >"$PACKAGE_TRACE"
CMAKE_INSTALL_MODE=ABS_SYMLINK DESTDIR="$work/elsewhere" \
  sh scripts/package.sh arm64-apple-darwin release sdk-and-cli \
  >"$work/package.log" 2>&1 || {
  cat "$work/package.log"; fail 'SDK and CLI packaging failed';
}
cmp -s "$PACKAGE_TRACE" <(printf 'build\nSDK\nCLI\n') ||
  fail 'Darwin SDK and CLI did not share one prepared build'
check_cache
grep -Fxq 'LQL_VERSION_OVERRIDE:STRING=' "$cache" || fail 'packaging left a version override in the preset cache'
LQL_VERSION_OVERRIDE=0.4.2 cmake --preset "$preset" >"$work/configure.log" 2>&1
grep -Fxq '#define LQL_VERSION "0.4.2"' "${cache%/*}/generated/include/lql/version.h" ||
  fail 'a later direct configure ignored its version override'
env -u LQL_VERSION_OVERRIDE cmake --preset "$preset" >"$work/configure.log" 2>&1
grep -Fxq '#define LQL_VERSION "0.0.0"' "${cache%/*}/generated/include/lql/version.h" ||
  fail 'a later direct configure retained a version override'
for entry in BINDIR:bin LIBDIR:lib INCLUDEDIR:include DATADIR:share; do
  grep -Fx "CMAKE_INSTALL_${entry%:*}:PATH=${entry#*:}" "$cache" >/dev/null ||
    fail "packaging retained an unsafe install destination for ${entry%:*}"
done
printf 'Darwin configuration: cold/warm presets compile tests once and stage the SDK and CLI without cross execution\n'

# The binary scope validates physical ownership even from a logical checkout path.
ln -s "$fixture" "$work/checkout-alias"
cd -L "$work/checkout-alias"
: >"$PACKAGE_TRACE"
if sh scripts/package.sh x86_64-linux-musl binary >"$work/foreign.log" 2>&1; then
  fail 'binary rehearsal accepted a non-native target'
fi
grep -Fq 'expected native target' "$work/foreign.log" || fail 'missing target diagnostic'
[[ ! -s "$PACKAGE_TRACE" && ! -e build/package-binary ]] ||
  fail 'binary rehearsal touched outputs for a non-native target'
mkdir -p build/package-binary/stage
blocked_stage=build/package-binary/stage/clql-0.0.0-x86_64-linux-gnu
printf 'preserve this file\n' >"$blocked_stage"
sh scripts/package.sh x86_64-linux-gnu binary sdk-and-cli >"$work/alias.log" 2>&1 || {
  cat "$work/alias.log"; fail 'binary packaging failed from checkout alias';
}
cmp -s "$PACKAGE_TRACE" <(printf 'build\nSDK\nCLI\n') ||
  fail 'binary SDK and CLI did not share one prepared build'
grep -Fxq 'preserve this file' "$blocked_stage" || fail 'binary packaging replaced an unowned staging path'
[[ -z $(find build/package-binary/stage -mindepth 1 -type d -print) ]] || fail 'binary packaging left staging scratch'
before=$(sha256sum build/package-binary/liblql-* build/package-binary/clql-*)
: >"$PACKAGE_TRACE"
if FIXTURE_WRONG_HEADER=0.4.1 sh scripts/package.sh x86_64-linux-gnu binary sdk-and-cli \
  >"$work/mismatch.log" 2>&1; then
  fail 'binary packaging accepted a mismatched generated version'
fi
grep -Fq 'expected version 0.0.0' "$work/mismatch.log" || fail 'missing binary version mismatch diagnostic'
grep -Fxq 'build' "$PACKAGE_TRACE" && [[ $(wc -l <"$PACKAGE_TRACE") == 1 ]] ||
  fail 'binary packaging staged artifacts from a mismatched build'
[[ $(sha256sum build/package-binary/liblql-* build/package-binary/clql-*) == "$before" ]] ||
  fail 'binary packaging changed archives after a version mismatch'
printf 'Binary packaging: a checkout alias can stage both native archives in fresh scratch\n'
