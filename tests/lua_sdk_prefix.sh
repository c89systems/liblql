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
ln -s "$root" "$work/checkout-alias"
for selected in alternate-one alternate-two default; do
  if [[ "$selected" == default ]]; then
    sdk=$root/build/lua-sdk
    sdk_override=
    checkout=$work/checkout-alias
  else
    sdk=$work/$selected
    sdk_override=$sdk
    checkout=$root
    mkdir "$sdk"
  fi
  config=$sdk/lib/cmake/liblql/liblqlConfig.cmake
  (
    cd -L "$checkout"
    env -u LQL_LUA_RUNNER LQL_LUA_SDK_PREFIX="$sdk_override" \
      LQL_LUAROCKS_TREE="$work/rock" LQL_LUA_RUNNER_BUILD_DIR="$work/runner" \
      make --no-print-directory lua-rock
  ) >"$work/$selected.log" 2>&1 || {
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
    grep -Fq "liblql.so.0 => $root/build/lua-sdk/lib/liblql.so.0" "$work/mismatch.log" ||
      fail 'mismatched runner diagnostic omitted its loaded SDK'
  else
    # Reconfiguring the alternate runner would change this cached SDK prefix.
    # Leaving it alone proves the matching prepared default runner was reused.
    grep -Fx "LQL_LUA_SDK_PREFIX:PATH=$work/alternate-two" "$work/runner/CMakeCache.txt" >/dev/null
  fi
done

touch "$work/alternate-one/unrelated"
(cd "$work/rock" && find . -type f -print0 | sort -z | xargs -0 sha256sum) >"$work/rock-before"
if LQL_LUA_SDK_PREFIX="$work/alternate-one" LQL_LUAROCKS_TREE="$work/rock" \
  sh scripts/build_lua_rock.sh >"$work/rejected-rock.log" 2>&1; then
  fail 'rock refresh accepted an SDK prefix with unrelated payloads'
fi
grep -Fq 'unexpected entry in installation prefix' "$work/rejected-rock.log" || {
  cat "$work/rejected-rock.log"; fail 'rock refresh did not reject the SDK during preflight';
}
(cd "$work/rock" && find . -type f -print0 | sort -z | xargs -0 sha256sum) >"$work/rock-after"
cmp "$work/rock-before" "$work/rock-after" || fail 'SDK rejection changed the installed rock'
sh scripts/remove_path.sh "$work/alternate-one/unrelated"

ln -s rock "$work/rock-alias"
for overlapping_sdk in "$work/rock/sdk" "$work/rock-alias/sdk" "$work/rock"; do
  if LQL_LUA_SDK_PREFIX="$overlapping_sdk" LQL_LUAROCKS_TREE="$work/rock" \
    sh scripts/build_lua_rock.sh >"$work/overlapping-rock.log" 2>&1; then
    fail 'rock refresh accepted overlapping SDK and LuaRocks prefixes'
  fi
  grep -Fq 'SDK prefix and LuaRocks tree overlap' "$work/overlapping-rock.log" || {
    cat "$work/overlapping-rock.log"; fail 'missing overlapping LuaRocks prefix diagnostic';
  }
done
(cd "$work/rock" && find . -type f -print0 | sort -z | xargs -0 sha256sum) >"$work/rock-after"
cmp "$work/rock-before" "$work/rock-after" || fail 'overlap rejection changed the installed rock'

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

split_sdk=$work/split-sdk
cp -a "$root/build/lua-sdk" "$split_sdk"
mkdir -p "$split_sdk/first/lql"
sdk_config=$split_sdk/lib/cmake/liblql/liblqlConfig.cmake
cat >>"$sdk_config" <<'INCLUDES'
set_property(TARGET liblql::lql_shared PROPERTY INTERFACE_INCLUDE_DIRECTORIES
  "${PACKAGE_PREFIX_DIR}/first;${PACKAGE_PREFIX_DIR}/include")
INCLUDES
printf '#define LQL_VERSION "9.9.9"\n' >"$split_sdk/first/lql/version.h"
configure_sdk_route() {
  local route=$1 prefix=$2 explicit_prefix= cache_prefix= env_prefix=
  shift 2
  case "$route" in
    explicit) explicit_prefix=$prefix ;;
    cmake) cache_prefix=$prefix ;;
    environment) env_prefix=$prefix ;;
  esac
  CMAKE_PREFIX_PATH="$env_prefix" cmake -S "$root" -B "$work/runner" \
    -DLQL_LUA_SDK_PREFIX="$explicit_prefix" -DCMAKE_PREFIX_PATH="$cache_prefix" "$@"
}
for route in explicit cmake environment; do
  if configure_sdk_route "$route" "$split_sdk" -Uliblql_DIR >"$work/split.log" 2>&1; then
    fail "$route discovery accepted a stale first version header"
  fi
  grep -Fq 'version metadata does not match the public header' "$work/split.log" &&
    grep -Fq "$split_sdk/first/lql/version.h" "$work/split.log" ||
    { cat "$work/split.log"; fail "missing $route shadowed version diagnostic"; }

  configure_sdk_route "$route" "$root/build/lua-sdk" >"$work/split.log" 2>&1 ||
    { cat "$work/split.log"; fail "$route discovery kept the rejected SDK after changing the prefix"; }
  grep -Fxq "liblql_DIR:PATH=$root/build/lua-sdk/lib/cmake/liblql" "$work/runner/CMakeCache.txt" ||
    fail "$route discovery did not select the replacement SDK"
done

mv "$split_sdk/include/lql/version.h" "$split_sdk/first/lql/version.h"
configure_sdk_route explicit "$split_sdk" >"$work/split.log" 2>&1 &&
cmake --build "$work/runner" --target lql_lua_runner lql_lua_core >>"$work/split.log" 2>&1 ||
  { cat "$work/split.log"; fail 'SDK with public headers in separate include directories failed'; }

mv "$split_sdk/first/lql/version.h" "$split_sdk/include/lql/version.h"
printf '#define LQL_VERSION "9.9.9"\n#error selected a shadowed system header\n' >"$split_sdk/first/lql/version.h"
cat >>"$sdk_config" <<'INCLUDES'
set_property(TARGET liblql::lql_shared PROPERTY INTERFACE_SYSTEM_INCLUDE_DIRECTORIES "${PACKAGE_PREFIX_DIR}/first")
INCLUDES
configure_sdk_route explicit "$split_sdk" >"$work/split.log" 2>&1 &&
cmake --build "$work/runner" --target lql_lua_runner lql_lua_core >>"$work/split.log" 2>&1 ||
  { cat "$work/split.log"; fail 'system include directory shadowed the normal SDK headers'; }

mv "$split_sdk/include/lql/version.h" "$split_sdk/first/lql/version.h"
if configure_sdk_route explicit "$split_sdk" >"$work/split.log" 2>&1; then
  fail 'accepted public header reachable only through a system include'
fi
grep -Fq 'must be exported in a non-system' "$work/split.log" ||
  { cat "$work/split.log"; fail 'missing system-only version header diagnostic'; }

static_sdk=$work/static-export
cp -a "$root/build/lua-sdk" "$static_sdk"
static_config=$static_sdk/lib/cmake/liblql/liblqlConfig.cmake
cp "$static_config" "$work/static-config"
cp "$static_sdk/lib/liblql.a" "$static_sdk/lib/librenamed.so.0"
cp "$root/build/release/clql" "$static_sdk/lib/libpie.so.0"
for library in liblql.a librenamed.so.0 libpie.so.0; do
  cp "$work/static-config" "$static_config"
  printf 'set_property(TARGET liblql::lql_shared PROPERTY IMPORTED_LOCATION_RELEASE "%s/lib/%s")\n' \
    "$static_sdk" "$library" >>"$static_config"
  if configure_sdk_route explicit "$static_sdk" >"$work/static.log" 2>&1; then
    fail "accepted a non-library as the installed shared library: $library"
  fi
  grep -Fq 'SDK shared export must name a shared library file' "$work/static.log" ||
    { cat "$work/static.log"; fail "missing shared library diagnostic for $library"; }
done

# Check locations that CMake can select without listing them in the SDK export.
outside_library=$root/build/lua-sdk/lib/liblql.so.0
for config in DEBUG FOREIGN; do
  cp "$work/static-config" "$static_config"
  printf 'set_property(TARGET liblql::lql_shared PROPERTY IMPORTED_LOCATION_%s "%s")\n' \
    "$config" "$outside_library" >>"$static_config"
  if [[ "$config" == FOREIGN ]]; then
    printf 'set_property(TARGET liblql::lql_shared PROPERTY MAP_IMPORTED_CONFIG_DEBUG FOREIGN)\n' \
      >>"$static_config"
  fi
  if configure_sdk_route explicit "$static_sdk" -DCMAKE_BUILD_TYPE=Debug >"$work/static.log" 2>&1; then
    fail "accepted an external SDK library for Debug via $config"
  fi
  grep -Fq 'liblql shared library is outside' "$work/static.log" ||
    { cat "$work/static.log"; fail "missing external Debug SDK diagnostic via $config"; }
done
if cmake -S "$root" -B "$work/multi-config" -G 'Ninja Multi-Config' \
  -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" -DLQL_TARGET_ID=x86_64-linux-gnu \
  -DLQL_BUILD_LUA=ON -DLQL_LUA_SDK_PREFIX="$static_sdk" >"$work/static.log" 2>&1; then
  fail 'multi-config build accepted an external SDK library for Debug'
fi
grep -Fq 'liblql shared library is outside' "$work/static.log" ||
  { cat "$work/static.log"; fail 'missing multi-config SDK diagnostic'; }
sed -i "s|$outside_library|$static_sdk/lib/liblql.so.0|" "$static_config"
cmake -S "$root" -B "$work/multi-config" >"$work/static.log" 2>&1 ||
  { cat "$work/static.log"; fail 'multi-config build rejected an in-prefix mapped SDK library'; }

multiarch=lib/x86_64-linux-gnu
cmake -S "$root" -B "$work/multiarch-build" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" -DLQL_TARGET_ID=x86_64-linux-gnu \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_LIBDIR="$multiarch" \
  -DBUILD_TESTING=OFF -DLQL_BUILD_BINARY=OFF -DLQL_BUILD_STATIC=ON -DLQL_BUILD_DIRECT_PROBE=OFF \
  >"$work/multiarch.log" 2>&1 &&
cmake --build "$work/multiarch-build" >>"$work/multiarch.log" 2>&1 &&
sh scripts/install_lua_sdk.sh "$work/multiarch-build" "$work/multiarch-sdk" \
  >>"$work/multiarch.log" 2>&1 || {
  cat "$work/multiarch.log"; fail 'multiarch SDK installation failed';
}
multiarch_sdk=$work/multiarch-sdk
for source in explicit cmake environment; do
  prefix_args=(-DCMAKE_PREFIX_PATH= -DLQL_LUA_SDK_PREFIX=)
  prefix_env=
  case "$source" in
    explicit) prefix_args+=(-DLQL_LUA_SDK_PREFIX="$multiarch_sdk") ;;
    cmake) prefix_args+=(-DCMAKE_PREFIX_PATH="$multiarch_sdk") ;;
    environment) prefix_env=$multiarch_sdk ;;
  esac
  CMAKE_PREFIX_PATH="$prefix_env" cmake -S "$root" -B "$work/runner" \
    "${prefix_args[@]}" >>"$work/multiarch.log" 2>&1 || {
    cat "$work/multiarch.log"; fail "multiarch SDK discovery via $source failed";
  }
  grep -Fx "liblql_DIR:PATH=$multiarch_sdk/$multiarch/cmake/liblql" \
    "$work/runner/CMakeCache.txt" >/dev/null
done
mkdir -p "$work/shadow-include/lql"
printf '#error CPATH header shadowed the selected SDK\n' >"$work/shadow-include/lql/lql.h"
CPATH="$work/shadow-include" cmake --build "$work/runner" --target lql_lua_runner lql_lua_core \
  >>"$work/multiarch.log" 2>&1 || {
  cat "$work/multiarch.log"; fail 'multiarch SDK compile or link failed';
}

# Exercise compatibility independently of release refs and local tool caches.
check_sdk_version() {
  local consumer=$1 sdk_version=$2
  shift 2
  cmake -S "$root/tests/lua-sdk-version" -B "$work/version-$consumer-$sdk_version" \
    -DLQL_FIXTURE_SDK="$root/build/lua-sdk" -DLQL_FIXTURE_SDK_VERSION="$sdk_version" \
    -DLQL_FIXTURE_CONSUMER_VERSION="$consumer" "$@"
}
for pair in 0.0.0/0.0.0 0.0.0/0.4.1 0.6.1/0.4.1 0.6.1/0.4.2 0.6.1/0.7.0; do
  check_sdk_version "${pair%/*}" "${pair#*/}" >"$work/versions.log" 2>&1 || {
    cat "$work/versions.log"; fail "compatible consumer/SDK versions $pair rejected";
  }
done
for pair in 0.0.0/0.4.0 0.6.1/0.4.0 0.6.1/0.0.0; do
  if check_sdk_version "${pair%/*}" "${pair#*/}" >"$work/older.log" 2>&1; then
    fail "accepted SDK below compatibility floor: $pair"
  fi
  grep -Eq 'required minimum 0\.4\.1|requested version "0\.4\.1"' "$work/older.log" || {
    cat "$work/older.log"; fail 'older SDK failure did not come from the compatibility check';
  }
done
check_sdk_version 0.0.0 0.0.0 -DLQL_FIXTURE_SEARCH_PATH=ON \
  -DCMAKE_PREFIX_PATH="$work/version-0.0.0-0.4.0/sdk" >"$work/development-version.log" 2>&1 || {
  cat "$work/development-version.log"; fail 'an older released SDK blocked discovery of the development SDK';
}
check_sdk_version 0.6.1 0.4.1 -DLQL_FIXTURE_VERSION_COMPATIBILITY=SameMajorVersion \
  >"$work/published-version-format.log" 2>&1 || {
  cat "$work/published-version-format.log"; fail 'published SDK version metadata rejected at the floor';
}
for search_path in OFF ON; do
  if check_sdk_version 0.6.1 0.7.0 -DLQL_FIXTURE_VERSION_METADATA=0.4.1 \
    -DLQL_FIXTURE_SEARCH_PATH="$search_path" >"$work/version-mismatch.log" 2>&1; then
    fail 'accepted incompatible SDK with different CMake version metadata'
  fi
  grep -Fq 'version metadata does not match the package config' "$work/version-mismatch.log" || {
    cat "$work/version-mismatch.log"; fail 'missing mismatched SDK version diagnostic';
  }
  if check_sdk_version 0.6.1 0.4.2 -DLQL_FIXTURE_HEADER_VERSION=0.7.0 \
    -DLQL_FIXTURE_SEARCH_PATH="$search_path" >"$work/header-mismatch.log" 2>&1; then
    fail 'accepted SDK with a mismatched public version header'
  fi
  grep -Fq 'version metadata does not match the public header' "$work/header-mismatch.log" || {
    cat "$work/header-mismatch.log"; fail 'missing mismatched SDK header diagnostic';
  }
done

# Use the real headers and compiler to verify the LuaRocks native build floors.
headers=$work/compiler-headers
mkdir -p "$headers/lua" "$headers/lql"
lua_headers=$root/build/debug-lua/lua-5.5.1/src
sdk_headers=$root/build/lua-sdk/include
cp "$lua_headers/lauxlib.h" "$lua_headers/luaconf.h" "$headers/lua/"
cc=$(sed -n 's/^CMAKE_C_COMPILER:[^=]*=//p' "$root/build/debug-lua/CMakeCache.txt")
check_compile_floor() {
  "$cc" -fsyntax-only -I"$headers" -I"$sdk_headers" -I"$headers/lua" "$@" "$root/lua/lql_core.c"
}
set_compile_versions() {
  local minor=$1 patch=$2 lua_patch=$3
  sed -E \
    -e "s/^#define LQL_VERSION .*/#define LQL_VERSION \"0.$minor.$patch\"/" \
    -e 's/^#define LQL_VERSION_MAJOR .*/#define LQL_VERSION_MAJOR 0/' \
    -e "s/^#define LQL_VERSION_MINOR .*/#define LQL_VERSION_MINOR $minor/" \
    -e "s/^#define LQL_VERSION_PATCH .*/#define LQL_VERSION_PATCH $patch/" \
    "$sdk_headers/lql/version.h" >"$headers/lql/version.h"
  sed -E "s/^(#define LUA_VERSION_RELEASE_N[[:space:]]+)[0-9]+$/\1$lua_patch/" \
    "$lua_headers/lua.h" >"$headers/lua/lua.h"
}
for versions in '4 1 1' '7 0 2'; do
  read -r minor patch lua_patch <<<"$versions"
  set_compile_versions "$minor" "$patch" "$lua_patch"
  check_compile_floor >"$work/compile-floor.log" 2>&1 ||
    { cat "$work/compile-floor.log"; fail "failed to build at compatible SDK/Lua versions $versions"; }
done
set_compile_versions 4 0 1
if check_compile_floor >"$work/compile-floor.log" 2>&1; then
  fail 'Lua source compiled with SDK headers below the minimum'
fi
grep -Fq 'require liblql SDK 0.4.1 or newer' "$work/compile-floor.log"
set_compile_versions 4 1 0
if check_compile_floor >"$work/compile-floor.log" 2>&1; then
  fail 'Lua source compiled with Lua headers below the minimum'
fi
grep -Fq 'require Lua 5.5.1 or newer' "$work/compile-floor.log"
set_compile_versions 0 0 1
if check_compile_floor >"$work/compile-floor.log" 2>&1; then
  fail 'a versioned Lua build compiled with an unversioned SDK'
fi
grep -Fq 'require liblql SDK 0.4.1 or newer' "$work/compile-floor.log"
check_compile_floor -DLQL_ALLOW_UNVERSIONED_SDK >"$work/compile-floor.log" 2>&1 ||
  { cat "$work/compile-floor.log"; fail 'development build rejected the development SDK'; }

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
for asset in include lib/liblql.so.0 lib/cmake/liblql/liblqlConfigVersion.cmake \
  lib/cmake/liblql/liblqlTargets.cmake lib/cmake/liblql/liblqlTargets-release.cmake; do
  alias_sdk=$work/aliased-${asset##*/}
  cp -a "$root/build/lua-sdk" "$alias_sdk"
  sh scripts/remove_path.sh "$alias_sdk/$asset"
  ln -s "$root/build/lua-sdk/$asset" "$alias_sdk/$asset"
  for source in explicit cmake; do
    case "$source" in
      explicit) sdk_args=(-DLQL_LUA_SDK_PREFIX="$alias_sdk" -DCMAKE_PREFIX_PATH=) ;;
      cmake) sdk_args=(-DLQL_LUA_SDK_PREFIX= -DCMAKE_PREFIX_PATH="$alias_sdk") ;;
    esac
    if cmake -S "$root" -B "$work/runner" -Uliblql_DIR "${sdk_args[@]}" \
      >"$work/alias.log" 2>&1; then
      fail "$source discovery accepted SDK with a symlinked $asset outside its prefix"
    fi
    grep -Eq 'liblql (include directory|shared library|version metadata|target export) is outside' "$work/alias.log" || {
      cat "$work/alias.log"; fail "missing $source containment diagnostic for $asset";
    }
  done
done

legacy_search_sdk=$work/legacy-search-sdk
cp -a "$root/build/lua-sdk" "$legacy_search_sdk"
sed -i '/^set(liblql_SDK_PREFIX /d' "$legacy_search_sdk/lib/cmake/liblql/liblqlConfig.cmake"
cmake -S "$root" -B "$work/runner" -Uliblql_DIR -DLQL_LUA_SDK_PREFIX= \
  -DCMAKE_PREFIX_PATH="$legacy_search_sdk" >"$work/legacy-search.log" 2>&1 || {
  cat "$work/legacy-search.log"; fail 'search-path discovery rejected an older installed SDK layout';
}
sh scripts/remove_path.sh "$legacy_search_sdk/include"
ln -s "$root/build/lua-sdk/include" "$legacy_search_sdk/include"
if cmake -S "$root" -B "$work/runner" >"$work/legacy-search.log" 2>&1; then
  fail 'search-path discovery accepted external headers with an older installed SDK layout'
fi
grep -Fq 'liblql include directory is outside' "$work/legacy-search.log" || {
  cat "$work/legacy-search.log"; fail 'missing older SDK containment diagnostic';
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

# A shared-only refresh must retire an earlier SDK's static exports and bytes.
exports=$multiarch_sdk/$multiarch/cmake/liblql
grep -Fq 'liblql::lql_static' "$exports/liblqlTargets.cmake" || fail 'missing initial static export'
touch "$multiarch_sdk/unrelated"
if sh scripts/install_lua_sdk.sh "$work/multiarch-build" "$multiarch_sdk" \
  >"$work/refresh.log" 2>&1; then
  fail 'refresh accepted an SDK prefix with unrelated payloads'
fi
grep -Fq 'unexpected entry in installation prefix' "$work/refresh.log" || {
  cat "$work/refresh.log"; fail 'refresh failed before validating payload ownership';
}
[[ -f "$multiarch_sdk/unrelated" && -f "$multiarch_sdk/$multiarch/liblql.a" ]] ||
  fail 'a rejected SDK refresh changed the prefix'
sh scripts/remove_path.sh "$multiarch_sdk/unrelated"
cmake -S "$root" -B "$work/multiarch-build" -DLQL_BUILD_STATIC=OFF \
  >"$work/refresh.log" 2>&1 &&
cmake --build "$work/multiarch-build" >>"$work/refresh.log" 2>&1 &&
sh scripts/install_lua_sdk.sh "$work/multiarch-build" "$multiarch_sdk" \
  >>"$work/refresh.log" 2>&1 &&
cmake -S "$root" -B "$work/runner" -DLQL_LUA_SDK_PREFIX="$multiarch_sdk" \
  >>"$work/refresh.log" 2>&1 || { cat "$work/refresh.log"; fail 'shared-only SDK refresh failed'; }
[[ ! -e "$multiarch_sdk/$multiarch/liblql.a" ]] &&
  ! grep -Fq 'liblql::lql_static' "$exports/liblqlTargets.cmake" ||
  fail 'shared-only refresh retained static payloads'

real_cmake=$(command -v cmake)
mkdir "$work/no-install"
cat >"$work/no-install/cmake" <<'CMAKE'
#!/bin/sh
if [ "$1" = --install ]; then
  printf '%s\n' 'unexpected install invocation' >&2
  exit 99
fi
exec "$LQL_TEST_CMAKE" "$@"
CMAKE
chmod +x "$work/no-install/cmake"
for setting in "LIBDIR=$work/displaced-lib" "INCLUDEDIR=../headers" \
  "DATADIR=$work/displaced-docs" "DATADIR=../../docs" "DATADIR=../../sdk/share" \
  "DATAROOTDIR=../../docs"; do
  displaced=${setting%%=*}
  cmake -S "$root" -B "$work/multiarch-build" -DCMAKE_INSTALL_LIBDIR="$multiarch" \
    -DCMAKE_INSTALL_INCLUDEDIR=include -DCMAKE_INSTALL_DATAROOTDIR=share \
    -DCMAKE_INSTALL_DATADIR= "-DCMAKE_INSTALL_$setting" \
    >"$work/refresh.log" 2>&1 || { cat "$work/refresh.log"; fail "configure fixture for $setting failed"; }
  if PATH="$work/no-install:$PATH" LQL_TEST_CMAKE="$real_cmake" \
    sh scripts/install_lua_sdk.sh "$work/multiarch-build" "$multiarch_sdk" \
    >"$work/refresh.log" 2>&1; then
    fail "published a staged SDK with displaced $setting"
  fi
  if [[ "$displaced" == DATAROOTDIR ]]; then displaced=DATADIR; fi
  grep -Fq "CMAKE_INSTALL_$displaced" "$work/refresh.log" &&
    ! grep -Fq 'unexpected install invocation' "$work/refresh.log" || {
    cat "$work/refresh.log"; fail "staging preflight failed for displaced $setting";
  }
  [[ -f "$exports/liblqlConfig.cmake" && -f "$multiarch_sdk/$multiarch/liblql.so.0" &&
     -f "$multiarch_sdk/share/doc/liblql/LICENSE" ]] || fail 'incomplete staging replaced the working SDK'
done

cmake -S "$root" -B "$work/multiarch-build" -DCMAKE_INSTALL_LIBDIR=. \
  -DCMAKE_INSTALL_DATAROOTDIR=share -DCMAKE_INSTALL_DATADIR=share \
  >"$work/dot-sdk.log" 2>&1 &&
sh scripts/install_lua_sdk.sh "$work/multiarch-build" "$work/dot-sdk" \
  >>"$work/dot-sdk.log" 2>&1 &&
sh scripts/install_lua_sdk.sh "$work/multiarch-build" "$work/dot-sdk" \
  >>"$work/dot-sdk.log" 2>&1 || { cat "$work/dot-sdk.log"; fail 'dot-libdir SDK refresh failed'; }
[[ -f "$work/dot-sdk/liblql.so.0" ]] || fail 'dot-libdir SDK refresh lost the shared library'

# GNUInstallDirs expands relative paths under / even when the cache retains lib.
root_sdk=$work/root-prefix-sdk
cmake -S "$root" -B "$work/multiarch-build" -DCMAKE_INSTALL_PREFIX=/ \
  -DCMAKE_INSTALL_LIBDIR:PATH=lib -DCMAKE_INSTALL_INCLUDEDIR:PATH=include \
  -DCMAKE_INSTALL_DATAROOTDIR:PATH=share -DCMAKE_INSTALL_DATADIR:PATH=share \
  >"$work/root-prefix.log" 2>&1 &&
sh scripts/install_lua_sdk.sh "$work/multiarch-build" "$root_sdk" \
  >>"$work/root-prefix.log" 2>&1 || { cat "$work/root-prefix.log"; fail 'root-prefix SDK staging failed'; }
[[ -f "$root_sdk/usr/lib/liblql.so.0" && -f "$root_sdk/usr/include/lql/lql.h" &&
   -f "$root_sdk/usr/share/doc/liblql/LICENSE" ]] || fail 'root-prefix SDK lost its effective install layout'
root_sdk_libdir=$(PKG_CONFIG_PATH="$root_sdk/usr/lib/pkgconfig" pkg-config --variable=libdir liblql)
[[ $(realpath -e -- "$root_sdk_libdir") == "$root_sdk/usr/lib" ]] ||
  fail 'root-prefix SDK pkg-config metadata did not relocate'

# Familiar SDK filenames do not grant ownership of an untracked prefix.
legacy_sdk=$work/legacy-sdk
cp -a "$root/build/lua-sdk" "$legacy_sdk"
sh scripts/remove_path.sh "$legacy_sdk/.liblql-sdk-files"
saved_sdk=$work/saved-sdk
mkdir -p "$saved_sdk/lib64"
printf 'locally maintained\n' >"$saved_sdk/lib64/liblql.a"
for unmanaged in "$legacy_sdk" "$saved_sdk"; do
  cp -a "$unmanaged" "$work/before-refresh"
  if PATH="$work/no-install:$PATH" LQL_TEST_CMAKE="$real_cmake" \
    sh scripts/install_lua_sdk.sh "$root/build/release" "$unmanaged" \
    >"$work/unmanaged-sdk.log" 2>&1; then
    fail 'accepted a nonempty prefix without an inventory'
  fi
  grep -Fq 'Restage into an empty prefix' "$work/unmanaged-sdk.log" &&
    ! grep -Fq 'unexpected install invocation' "$work/unmanaged-sdk.log" || {
    cat "$work/unmanaged-sdk.log"; fail 'missing unmanaged prefix diagnostic';
  }
  diff -qr "$work/before-refresh" "$unmanaged" || fail 'refresh changed an unmanaged prefix'
  sh scripts/remove_path.sh "$work/before-refresh"
done

printf 'locally maintained\n' >"$work/replacement"
for inventory in typed path-only; do
  changed_sdk=$work/changed-$inventory-sdk
  cp -a "$root/build/lua-sdk" "$changed_sdk"
  if [[ "$inventory" == path-only ]]; then
    find "$changed_sdk" -mindepth 1 -printf '%P\0' | LC_ALL=C sort -z >"$changed_sdk/.liblql-sdk-files"
  fi
  config_version=$changed_sdk/lib/cmake/liblql/liblqlConfigVersion.cmake
  sh scripts/remove_path.sh "$changed_sdk/include" "$changed_sdk/lib/liblql.so" "$config_version"
  cp "$work/replacement" "$changed_sdk/include"
  cp "$work/replacement" "$changed_sdk/lib/liblql.so"
  ln -s "$work/replacement" "$config_version"
  if sh scripts/install_lua_sdk.sh "$root/build/release" "$changed_sdk" >"$work/changed-sdk.log" 2>&1; then
    fail "refresh accepted changed entry types in a $inventory inventory"
  fi
  if [[ "$inventory" == path-only ]]; then
    grep -Fq 'Restage into an empty prefix' "$work/changed-sdk.log" || {
      cat "$work/changed-sdk.log"; fail 'missing obsolete inventory diagnostic';
    }
  else
    for entry in 'f include' 'f lib/liblql.so' 'l lib/cmake/liblql/liblqlConfigVersion.cmake'; do
      grep -Fxq "$entry" "$work/changed-sdk.log" || { cat "$work/changed-sdk.log"; fail "missing type diagnostic for $entry"; }
    done
  fi
  cmp "$work/replacement" "$changed_sdk/include"
  cmp "$work/replacement" "$changed_sdk/lib/liblql.so"
  [[ $(readlink "$config_version") == "$work/replacement" ]] || fail 'refresh replaced a changed SDK entry'
done

readonly_sdk=$work/readonly-sdk
cp -a "$root/build/lua-sdk" "$readonly_sdk"
chmod a-w "$readonly_sdk/lib"
if [[ ! -w "$readonly_sdk/lib" ]]; then
  readonly_inode=$(stat -c %i -- "$readonly_sdk")
  if sh scripts/install_lua_sdk.sh "$root/build/release" "$readonly_sdk" >"$work/readonly-sdk.log" 2>&1; then
    fail 'refresh accepted an SDK that could not be retired'
  fi
  grep -Fq "cannot retire the installation directory: $readonly_sdk/lib" "$work/readonly-sdk.log" ||
    { cat "$work/readonly-sdk.log"; fail 'missing read-only SDK diagnostic'; }
  [[ $(stat -c %i -- "$readonly_sdk") == "$readonly_inode" ]] || fail 'refresh replaced a read-only SDK'
fi
chmod u+w "$readonly_sdk/lib"

mkdir "$work/deny-cleanup"
cat >"$work/deny-cleanup/find" <<'FIND'
#!/bin/sh
set -eu
case "$1" in
  */.lua-sdk-install.*)
    if [ "$*" = "$1 -depth -delete" ]; then
      printf '%s\n' "$1" >"$LQL_TEST_CLEANUP_MARKER"
      exit 93
    fi
    ;;
esac
exec "$LQL_TEST_REAL_FIND" "$@"
FIND
chmod +x "$work/deny-cleanup/find"
real_find=$(command -v find)
current_version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$root/build/lua-sdk/include/lql/version.h")
previous_version=0.4.1
if [[ "$current_version" == "$previous_version" ]]; then
  previous_version=0.4.2
fi
previous_fixture=$work/version-0.6.1-$previous_version/sdk
cp "$previous_fixture/include/lql/version.h" "$readonly_sdk/include/lql/version.h"
cp "$previous_fixture/lib/cmake/liblql/"{liblqlConfig,liblqlConfigVersion}.cmake "$readonly_sdk/lib/cmake/liblql/"
if ! PATH="$work/deny-cleanup:$PATH" LQL_TEST_REAL_FIND="$real_find" LQL_TEST_CLEANUP_MARKER="$work/cleanup-marker" \
  sh scripts/install_lua_sdk.sh "$root/build/release" "$readonly_sdk" >"$work/cleanup.log" 2>&1; then
  cat "$work/cleanup.log"; fail 'refresh reported failure after publishing the SDK'
fi
previous_sdk=$(cat "$work/cleanup-marker")/previous
grep -Fq "installed SDK $current_version at $readonly_sdk. Staging cleanup failed" "$work/cleanup.log" ||
  { cat "$work/cleanup.log"; fail 'missing post-publication cleanup diagnostic'; }
grep -Fxq "#define LQL_VERSION \"$previous_version\"" "$previous_sdk/include/lql/version.h" ||
  fail 'cleanup fixture did not retire the previous SDK'
diff -qr "$root/build/lua-sdk" "$readonly_sdk" || fail 'cleanup failure affected the new SDK'

cancelled_sdk=$work/cancelled-sdk
cp -a "$previous_sdk" "$cancelled_sdk"
mkdir "$work/cancel-refresh"
cat >"$work/cancel-refresh/mv" <<'MV'
#!/bin/sh
set -eu
"$LQL_TEST_REAL_MV" "$@"
case "${4:-}" in
  */previous)
    printf '%s\n' "$4" >"$LQL_TEST_CANCEL_MARKER"
    kill -TERM "$PPID"
    ;;
esac
MV
chmod +x "$work/cancel-refresh/mv"
real_mv=$(command -v mv)
PATH="$work/cancel-refresh:$PATH" LQL_TEST_REAL_MV="$real_mv" \
  LQL_TEST_CANCEL_MARKER="$work/cancel-marker" \
  sh scripts/install_lua_sdk.sh "$root/build/release" "$cancelled_sdk" \
  >"$work/cancelled-sdk.log" 2>&1 && fail 'cancelled SDK refresh reported success'
[[ -s "$work/cancel-marker" ]] || { cat "$work/cancelled-sdk.log"; fail 'refresh did not reach replacement'; }
diff -qr "$previous_sdk" "$cancelled_sdk" || fail 'cancelled refresh failed to restore the previous SDK'
cancel_stage=$(dirname -- "$(cat "$work/cancel-marker")")
[[ $(dirname -- "$cancel_stage") == "$(dirname -- "$cancelled_sdk")" ]] ||
  fail 'the staged SDK backup was not created beside the installation prefix'
[[ ! -e "$cancel_stage" ]] || fail 'cancelled refresh left staging scratch'
printf '%s\n' 'Lua SDK prefix: alternate runner, matching reuse, mismatch, missing prefix and rooted discovery passed'
