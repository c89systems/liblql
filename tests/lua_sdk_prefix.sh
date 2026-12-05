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
  config=$sdk/lib/cmake/liblql/liblqlConfig.cmake
  mkdir -p "$(dirname -- "$config")"
  ln -sf "$root/build/release/liblqlConfig.cmake" "$config"
  env -u LQL_LUA_RUNNER LQL_LUA_SDK_PREFIX="$sdk" \
    LQL_LUAROCKS_TREE="$work/rock" LQL_LUA_RUNNER_BUILD_DIR="$work/runner" \
    make --no-print-directory lua-rock >"$work/$selected.log" 2>&1 || {
      cat "$work/$selected.log"; fail "$selected SDK failed";
    }
  grep -Fx 'lua-rock: installed rock smoke passed' "$work/$selected.log"
  [[ -f "$config" && ! -L "$config" ]] || fail "$selected SDK retained a build-tree link"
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

(
# Give both sides of the compatibility test an independent version selection.
# An exact release tag in the active checkout takes precedence over overrides.
fixture=$work/version-source
mkdir -p "$fixture/docs"
cp -R CMakeLists.txt LICENSE README.md cmake include lua scripts src tests tools "$fixture/"
cp docs/liblql-self-contained-execution-spec.md "$fixture/docs/"
source "$root/scripts/fixture_cache_env.sh"
lql_redirect_fixture_caches "$root" "$fixture"
multiarch=lib/x86_64-linux-gnu
configure_args=(-G Ninja -DCMAKE_TOOLCHAIN_FILE="$fixture/cmake/cpkt-toolchain.cmake"
  -DLQL_TARGET_ID=x86_64-linux-gnu -DBUILD_TESTING=OFF
  -DLQL_BUILD_BINARY=OFF -DLQL_BUILD_DIRECT_PROBE=OFF)
runner=$work/version-runner
configure_untagged_runner() {
  cmake -S "$fixture" -B "$runner" "${configure_args[@]}" \
    -DCMAKE_BUILD_TYPE=Debug -DLQL_BUILD_LUA=ON -DLQL_VERSION_OVERRIDE=0.0.0 "$@"
}
install_versioned_sdk() {
  local version=$1 prefix=$2
  cmake -S "$fixture" -B "$work/multiarch-build" "${configure_args[@]}" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_LIBDIR="$multiarch" \
    -DLQL_VERSION_OVERRIDE="$version" \
    >"$work/multiarch.log" 2>&1 &&
  cmake --build "$work/multiarch-build" >>"$work/multiarch.log" 2>&1 &&
  CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$work/multiarch-build" \
    --prefix "$prefix" >>"$work/multiarch.log" 2>&1 || {
    cat "$work/multiarch.log"; fail "multiarch SDK installation failed for $version";
  }
  grep -Fx "Version: $version" "$prefix/$multiarch/pkgconfig/liblql.pc" >/dev/null ||
    fail "installed fixture version differs from $version"
}
multiarch_sdk=$work/multiarch-sdk
install_versioned_sdk 0.4.1 "$multiarch_sdk"
for source in explicit cmake environment; do
  prefix_args=(-DCMAKE_PREFIX_PATH= -DLQL_LUA_SDK_PREFIX=)
  prefix_env=
  case "$source" in
    explicit) prefix_args+=(-DLQL_LUA_SDK_PREFIX="$multiarch_sdk") ;;
    cmake) prefix_args+=(-DCMAKE_PREFIX_PATH="$multiarch_sdk") ;;
    environment) prefix_env=$multiarch_sdk ;;
  esac
  CMAKE_PREFIX_PATH="$prefix_env" configure_untagged_runner \
    "${prefix_args[@]}" >>"$work/multiarch.log" 2>&1 || {
    cat "$work/multiarch.log"; fail "multiarch SDK discovery via $source failed";
  }
  grep -Fx "liblql_DIR:PATH=$multiarch_sdk/$multiarch/cmake/liblql" \
    "$runner/CMakeCache.txt" >/dev/null
done
cmake --build "$runner" --target lql_lua_runner >>"$work/multiarch.log" 2>&1 || {
  cat "$work/multiarch.log"; fail 'multiarch SDK runner link failed';
}
install_versioned_sdk 0.4.2 "$work/newer-sdk"
configure_untagged_runner -DLQL_LUA_SDK_PREFIX="$work/newer-sdk" \
  >"$work/newer.log" 2>&1 || { cat "$work/newer.log"; fail 'compatible newer SDK rejected'; }
install_versioned_sdk 0.4.0 "$work/older-sdk"
if configure_untagged_runner -DLQL_LUA_SDK_PREFIX="$work/older-sdk" \
  >"$work/older.log" 2>&1; then
  fail 'accepted SDK below compatibility floor'
fi
grep -Fq 'requested version "0.4.1"' "$work/older.log" || {
  cat "$work/older.log"; fail 'older SDK failure did not come from the compatibility check';
}
)

mkdir "$work/empty"
if cmake -S "$root" -B "$work/runner" \
  -DLQL_LUA_SDK_PREFIX="$work/empty" \
  -DCMAKE_INSTALL_LIBDIR=../alternate-one/lib \
  -Dliblql_DIR="$root/build/lua-sdk/lib/cmake/liblql" \
  >"$work/missing.log" 2>&1; then
  fail 'a missing explicit SDK prefix fell back to another installation'
fi
grep -F 'liblqlConfig.cmake' "$work/missing.log" >/dev/null || {
  cat "$work/missing.log"; fail 'missing SDK failure did not come from package discovery';
}
mkdir -p "$work/empty/lib/cmake"
ln -s "$work/alternate-one/lib/cmake/liblql" "$work/empty/lib/cmake/liblql"
for library in liblql.a liblql.so.0; do
  ln -s "$work/alternate-one/lib/$library" "$work/empty/lib/$library"
done
if cmake -S "$root" -B "$work/runner" -DLQL_LUA_SDK_PREFIX="$work/empty" \
  -DCMAKE_INSTALL_LIBDIR=lib >"$work/alias.log" 2>&1; then
  fail 'a symlink escaped the explicit SDK prefix'
fi
grep -Fq 'liblql config is outside LQL_LUA_SDK_PREFIX' "$work/alias.log" || {
  cat "$work/alias.log"; fail 'symlinked SDK failure did not come from the prefix check';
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
