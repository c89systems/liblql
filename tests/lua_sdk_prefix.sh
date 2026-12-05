#!/usr/bin/env bash
set -euo pipefail
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
work=$(mktemp -d "$root/build/tmp/lua-sdk-prefix.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$work"' EXIT
fail() { printf 'Lua SDK prefix: %s\n' "$*" >&2; exit 1; }
cd "$root"

# Exercise the public Make entrypoint with distinct owned SDK installations.
# An explicitly selected runner still has to match; automatic reuse must pick
# the prepared default runner or build a runner for the alternate installation.
for selected in alternate-one alternate-two default; do
  if [[ "$selected" == default ]]; then sdk=$root/build/lua-sdk; else sdk=$work/$selected; fi
  env -u LQL_LUA_RUNNER LQL_LUA_SDK_PREFIX="$sdk" \
    LQL_LUAROCKS_TREE="$work/rock" LQL_LUA_RUNNER_BUILD_DIR="$work/runner" \
    make --no-print-directory lua-rock >"$work/$selected.log" 2>&1 || {
      cat "$work/$selected.log"; fail "$selected SDK failed";
    }
  grep -Fx 'lua-rock: installed rock smoke passed' "$work/$selected.log"
  if [[ "$selected" != default ]]; then
    [[ -x "$work/runner/lql_lua_runner" ]] || fail 'alternate SDK runner was not built'
    env LQL_LUA_SDK_PREFIX="$sdk" LQL_LUAROCKS_TREE="$work/rock" \
      LQL_LUA_RUNNER="$root/build/debug-lua/lql_lua_runner" \
      sh scripts/check_lua_rock.sh >"$work/mismatch.log" 2>&1 &&
      fail 'accepted explicitly mismatched runner'
    grep -F 'runner does not load the requested SDK' "$work/mismatch.log" >/dev/null
  else
    # Reconfiguring the alternate runner would change this cached SDK prefix.
    # Leaving it alone proves the matching prepared default runner was reused.
    grep -Fx "LQL_LUA_SDK_PREFIX:PATH=$work/alternate-two" "$work/runner/CMakeCache.txt" >/dev/null
  fi
done

for source in cmake environment; do
  prefix_args=(-DCMAKE_PREFIX_PATH=)
  prefix_env=
  if [[ "$source" == cmake ]]; then
    sdk=$root/build/lua-sdk
    prefix_args=(-DCMAKE_PREFIX_PATH="$sdk")
  else
    sdk=$work/alternate-one
    prefix_env=$sdk
  fi
  CMAKE_PREFIX_PATH="$prefix_env" cmake -S "$root" -B "$work/runner" \
    -DLQL_LUA_SDK_PREFIX= "${prefix_args[@]}" >"$work/discovery.log" 2>&1 || {
    cat "$work/discovery.log"; fail "$source CMAKE_PREFIX_PATH failed";
  }
  grep -Fx "liblql_DIR:PATH=$sdk/lib/cmake/liblql" "$work/runner/CMakeCache.txt" >/dev/null
done

multiarch=lib/x86_64-linux-gnu
cmake -S "$root" -B "$work/multiarch-build" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" -DLQL_TARGET_ID=x86_64-linux-gnu \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_LIBDIR="$multiarch" \
  -DBUILD_TESTING=OFF -DLQL_BUILD_BINARY=OFF -DLQL_BUILD_DIRECT_PROBE=OFF \
  >"$work/multiarch.log" 2>&1 &&
cmake --build "$work/multiarch-build" >>"$work/multiarch.log" 2>&1 &&
cmake --install "$work/multiarch-build" --prefix "$work/multiarch-sdk" >>"$work/multiarch.log" 2>&1 &&
cmake -S "$root" -B "$work/runner" -DLQL_LUA_SDK_PREFIX="$work/multiarch-sdk" \
  -DCMAKE_INSTALL_LIBDIR="$multiarch" >>"$work/multiarch.log" 2>&1 &&
cmake --build "$work/runner" --target lql_lua_runner >>"$work/multiarch.log" 2>&1 || {
  cat "$work/multiarch.log"; fail 'multiarch SDK discovery and runner link failed';
}
grep -Fx "liblql_DIR:PATH=$work/multiarch-sdk/$multiarch/cmake/liblql" \
  "$work/runner/CMakeCache.txt" >/dev/null

mkdir "$work/empty"
if cmake -S "$root" -B "$work/runner" \
  -DLQL_LUA_SDK_PREFIX="$work/empty" \
  -Dliblql_DIR="$root/build/lua-sdk/lib/cmake/liblql" \
  >"$work/missing.log" 2>&1; then
  fail 'a missing explicit SDK prefix fell back to another installation'
fi
grep -F 'liblqlConfig.cmake' "$work/missing.log" >/dev/null || {
  cat "$work/missing.log"; fail 'missing SDK failure did not come from package discovery';
}

cat >"$work/check-stack-env" <<'RUNNER'
#!/bin/sh
set -eu
test "${LQL_TEST_THREAD_STACK:-}" = 1
test "${GLIBC_TUNABLES:-}" = glibc.pthread.stack_cache_size=0
exec ./build/debug-lua/lql_lua_runner "$@"
RUNNER
chmod +x "$work/check-stack-env"
LQL_LUAROCKS_TREE="$work/rock" LQL_LUA_RUNNER="$work/check-stack-env" \
  sh scripts/check_lua_cli_smoke.sh
printf '%s\n' 'Lua SDK prefix: alternate runner, matching reuse, mismatch, missing prefix and rooted discovery passed'
