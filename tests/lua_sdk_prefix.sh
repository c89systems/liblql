#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"
work=$(mktemp -d "$root/build/tmp/lua-sdk.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$work"' EXIT
sdk=$root/build/lua-sdk
fail() { printf 'Lua SDK: %s\n' "$*" >&2; exit 1; }

check_version() {
  name=$1
  consumer=$2
  installed=$3
  shift 3
  cmake -S tests/lua-sdk-version -B "$work/$name" \
    -DLQL_FIXTURE_SDK="$sdk" -DLQL_FIXTURE_CONSUMER_VERSION="$consumer" \
    -DLQL_FIXTURE_SDK_VERSION="$installed" "$@"
}

check_version development 0.0.0 0.0.0
check_version floor 0.6.1 0.4.1 -DLQL_FIXTURE_VERSION_COMPATIBILITY=SameMajorVersion
check_version newer 0.6.1 0.7.0 -DLQL_FIXTURE_SEARCH_PATH=ON
if check_version below-floor 0.6.1 0.4.0 >"$work/rejected.log" 2>&1; then
  fail 'a version below the SDK floor was accepted'
fi
grep -Fq 'requested version "0.4.1"' "$work/rejected.log" ||
  { cat "$work/rejected.log"; fail 'SDK rejection lost its version diagnostic'; }

if check_version bad-headers 0.6.1 0.4.1 -DLQL_FIXTURE_HEADER_VERSION=0.4.2 >"$work/rejected.log" 2>&1; then
  fail 'mixed SDK headers and package metadata were accepted'
fi
grep -Fq 'version metadata does not match the public header' "$work/rejected.log" ||
  { cat "$work/rejected.log"; fail 'SDK rejection lost its header diagnostic'; }

mkdir "$work/empty"
cmake -S "$root" -B "$work/consumer" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" -DLQL_BUILD_LUA=ON \
  -DCMAKE_PREFIX_PATH="$sdk" >"$work/discovery.log" 2>&1 ||
  { cat "$work/discovery.log"; fail 'CMAKE_PREFIX_PATH did not discover the target SDK'; }
grep -Fxq "liblql_DIR:PATH=$sdk/lib/cmake/liblql" "$work/consumer/CMakeCache.txt" ||
  fail 'CMAKE_PREFIX_PATH selected an unexpected SDK'
if cmake -S "$root" -B "$work/consumer" -DLQL_LUA_SDK_PREFIX="$work/empty" \
  >"$work/rejected.log" 2>&1; then
  fail 'an empty explicit prefix fell back to another SDK'
fi
grep -Fq 'liblqlConfig.cmake' "$work/rejected.log" ||
  { cat "$work/rejected.log"; fail 'SDK rejection lost its discovery diagnostic'; }

headers=$work/compiler-headers
mkdir -p "$headers/lua" "$headers/lql"
lua_headers=$(sed -n 's/^LQL_LUA_INCLUDE_DIR:INTERNAL=//p' "$root/build/debug-lua/CMakeCache.txt")
cp "$lua_headers/lauxlib.h" "$lua_headers/luaconf.h" "$headers/lua/"
cc=$(sed -n 's/^CMAKE_C_COMPILER:[^=]*=//p' "$root/build/debug-lua/CMakeCache.txt")
compile() {
  "$cc" -fsyntax-only -I"$headers" -I"$sdk/include" -I"$headers/lua" "$root/lua/lql_core.c"
}
set_versions() {
  sed -E \
    -e "s/^#define LQL_VERSION .*/#define LQL_VERSION \"0.$1.$2\"/" \
    -e 's/^#define LQL_VERSION_MAJOR .*/#define LQL_VERSION_MAJOR 0/' \
    -e "s/^#define LQL_VERSION_MINOR .*/#define LQL_VERSION_MINOR $1/" \
    -e "s/^#define LQL_VERSION_PATCH .*/#define LQL_VERSION_PATCH $2/" \
    "$sdk/include/lql/version.h" >"$headers/lql/version.h"
  sed -E "s/^(#define LUA_VERSION_RELEASE_N[[:space:]]+)[0-9]+$/\1$3/" \
    "$lua_headers/lua.h" >"$headers/lua/lua.h"
}
expect_compile_failure() {
  if compile >"$work/rejected.log" 2>&1 || ! grep -Fq "$1" "$work/rejected.log"; then
    cat "$work/rejected.log" >&2
    fail "expected compiler diagnostic: $1"
  fi
}
set_versions 4 1 1
compile
set_versions 7 0 2
compile
set_versions 4 0 1
expect_compile_failure 'require liblql SDK 0.4.1 or newer'
set_versions 4 1 0
expect_compile_failure 'require Lua 5.5.1 or newer'
