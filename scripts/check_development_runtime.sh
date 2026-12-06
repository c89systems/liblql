#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
build_dir=${LQL_DEVELOPMENT_RUNTIME_BUILD_DIR:-$root/build/debug}
lua_build_dir=${LQL_LUA_DEVELOPMENT_RUNTIME_BUILD_DIR:-$root/build/debug-lua}
lua_sdk_prefix=${LQL_LUA_SDK_PREFIX:-$root/build/lua-sdk}
resolver=$root/scripts/cpkt-toolchains.sh
case "${1:-}" in
  '') ;;
  --lua-runner)
    build_dir=$root/build/release
    lua_build_dir=$root/build/debug-lua
    lua_sdk_prefix=$root/build/lua-sdk
    ;;
  *) printf 'development runtime: unknown option: %s\n' "$1" >&2; exit 1 ;;
esac

description=$("$resolver" discover x86_64-linux-gnu)
value() {
  printf '%s\n' "$description" | sed -n "s/^$1=//p"
}

cc=$(value cc)
readelf_tool=$(value readelf)
sysroot=$(value sysroot)
loader=$sysroot/lib/ld-linux-x86-64.so.2
if [ ! -x "$cc" ] || [ ! -x "$readelf_tool" ] || [ -z "$sysroot" ] || [ ! -f "$loader" ]; then
  printf '%s\n' 'development runtime: prepare the toolchain for x86_64-linux-gnu before checking its runtime' >&2
  exit 1
fi

check_compiler() (
  cache=$1/CMakeCache.txt
  if [ ! -f "$cache" ]; then
    printf 'development runtime: missing configured build: %s\n' "$1" >&2
    exit 1
  fi
  configured_cc=$(sed -n 's/^CMAKE_C_COMPILER:[^=]*=//p' "$cache")
  configured_sysroot=$(sed -n 's/^CMAKE_SYSROOT:[^=]*=//p' "$cache")
  if [ "$configured_cc" != "$cc" ] || [ "$configured_sysroot" != "$sysroot" ]; then
    printf 'development runtime: %s requires the selected Bootlin compiler and sysroot\n' "$1" >&2
    printf 'expected %s (%s)\nactual %s (%s)\n' "$cc" "$sysroot" "$configured_cc" "$configured_sysroot" >&2
    exit 1
  fi
)

check_runtime() {
  path=$1
  extra_runtime_dir=${2:-}
  if [ ! -x "$path" ]; then
    printf 'development runtime: missing local executable: %s\n' "$path" >&2
    exit 1
  fi
  if ! "$readelf_tool" -l "$path" | \
    grep -F "Requesting program interpreter: $loader]" >/dev/null; then
    printf 'development runtime: wrong interpreter in %s\n' "$path" >&2
    "$readelf_tool" -l "$path" >&2
    exit 1
  fi
  dynamic=$("$readelf_tool" -d "$path")
  if printf '%s\n' "$dynamic" | grep -E 'RUNPATH' >/dev/null; then
    printf 'development runtime: %s uses RUNPATH; development paths must be transitive RPATH\n' \
      "$path" >&2
    exit 1
  fi
  for runtime_dir in "$sysroot/lib" "$sysroot/usr/lib"; do
    if ! printf '%s\n' "$dynamic" | grep -F "$runtime_dir" >/dev/null; then
      printf 'development runtime: %s is missing Bootlin RPATH %s\n' \
        "$path" "$runtime_dir" >&2
      exit 1
    fi
  done
  if [ -n "$extra_runtime_dir" ] && ! printf '%s\n' "$dynamic" | \
    grep -F "$extra_runtime_dir" >/dev/null; then
    printf 'development runtime: %s is missing local SDK RPATH %s\n' \
      "$path" "$extra_runtime_dir" >&2
    exit 1
  fi
}

check_compiler "$build_dir"
check_compiler "$lua_build_dir"
check_runtime "$lua_build_dir/lql_lua_runner" "$lua_sdk_prefix/lib"
if [ "${1:-}" = --lua-runner ]; then
  exit 0
fi

for binary in \
  lql_filter_file_spooled_example \
  lql_rewrite_file_inline_spooled_example \
  lql_json_scan_test \
  lql_direct_stream_test \
  lql_selector_ast_test \
  lql_direct_probe \
  lql_direct_bench \
  clql
do
  check_runtime "$build_dir/$binary"
done

lua_module=$lua_build_dir/lua/lql/core.so
if [ ! -f "$lua_module" ]; then
  printf 'development runtime: missing Lua facade module: %s\n' "$lua_module" >&2
  exit 1
fi
lua_dynamic=$("$readelf_tool" -d "$lua_module")
if printf '%s\n' "$lua_dynamic" | grep -E 'RPATH|RUNPATH' >/dev/null; then
  printf 'development runtime: Lua facade module must inherit the runner runtime, not embed one\n' >&2
  exit 1
fi
if ! printf '%s\n' "$lua_dynamic" | grep -F 'Shared library: [liblql.so' >/dev/null; then
  printf 'development runtime: Lua facade module is not linked to shared liblql\n' >&2
  exit 1
fi

printf '%s\n' 'development runtime check passed'
