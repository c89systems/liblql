#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
tree=$1
sdk_prefix=$root/build/lua-sdk
lua_runner=$root/build/debug-lua/lql_lua_runner

if [ ! -f "$tree/share/lua/5.5/lql/init.lua" ]; then
  printf 'lua-rock: missing installed Lua module in %s\n' "$tree" >&2
  exit 1
fi
if [ ! -f "$tree/lib/lua/5.5/lql/core.so" ]; then
  printf 'lua-rock: missing installed Lua C module in %s\n' "$tree" >&2
  exit 1
fi
tools=$("$root/scripts/discover_target_tools.sh" "$root/build/release" x86_64-linux-gnu)
readelf_tool=$(printf '%s\n' "$tools" | sed -n 's/^READELF=//p')
"$root/scripts/check_lua_symbols.sh" "$tree/lib/lua/5.5/lql/core.so" "$root/build/release"
dynamic=$("$readelf_tool" -d "$tree/lib/lua/5.5/lql/core.so")
if ! printf '%s\n' "$dynamic" | grep -Fq 'Shared library: [liblql.so.0]'; then
  printf 'lua-rock: Lua C module does not depend on shared liblql\n' >&2
  printf '%s\n' "$dynamic" >&2
  exit 1
fi
if printf '%s\n' "$dynamic" | grep -q 'RUNPATH'; then
  printf '%s\n' 'lua-rock: Lua module must use transitive RPATH, not RUNPATH' >&2
  exit 1
fi
if ! printf '%s\n' "$dynamic" | grep -Fq "$sdk_prefix/lib"; then
  printf 'lua-rock: Lua module is missing local SDK RPATH: %s/lib\n' "$sdk_prefix" >&2
  exit 1
fi
if [ ! -x "$tree/bin/lql.lua" ]; then
  printf 'lua-rock: missing installed lql.lua CLI in %s\n' "$tree" >&2
  exit 1
fi
if [ -e "$tree/share/lua/5.5/lql/cli.lua" ]; then
  printf 'lua-rock: lql.cli must not be installed as a Lua facade module\n' >&2
  exit 1
fi
if [ -e "$root/lua/lql_core.o" ]; then
  printf 'lua-rock: LuaRocks generated object in source tree: lua/lql_core.o\n' >&2
  exit 1
fi
for suite in smoke close; do
  LQL_TEST_THREAD_STACK=1 GLIBC_TUNABLES=glibc.pthread.stack_cache_size=0 \
  TMPDIR="$root/build/tmp" \
  LUA_PATH="$tree/share/lua/5.5/?.lua;$tree/share/lua/5.5/?/init.lua;;" \
  LUA_CPATH="$tree/lib/lua/5.5/?.so;$tree/lib/lua/5.5/?/core.so;;" \
    "$lua_runner" "$root/lua/tests/lql_$suite.lua"
done

printf 'lua-rock: installed rock smoke passed\n'
