#!/usr/bin/env bash
set -euo pipefail
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
cd "$root"
work=$(mktemp -d "$root/build/tmp/lifecycle-contracts.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$work"' EXIT
fail(){ printf 'lifecycle contracts: %s\n' "$*" >&2; exit 1; }
# Reject unsafe output overrides and traversal without creating or deleting them.
for path in / "$HOME" "$root/README.md" "$root/build/../../outside" ''; do
  if sh scripts/check_owned_path.sh "$path" >"$work/path.log" 2>&1; then fail "accepted unsafe output: $path"; fi
done
mkdir -p "$work/checkout/scripts" "$work/checkout/build" "$work/sibling"
mkdir -p "$work/checkout/cmake"
cp cmake/LqlCachePaths.cmake "$work/checkout/cmake/"
cp scripts/{check_owned_path,remove_path,install_lua_sdk,package_output}.sh "$work/checkout/scripts/"
cp scripts/build_lua_rock.sh "$work/checkout/scripts/"
cp scripts/validate_luarocks.sh "$work/checkout/scripts/"
cat >"$work/checkout/scripts/package-verify.sh" <<'VERIFY'
#!/bin/sh
set -eu
test "$1" = lua
printf '%s\n' "$LQL_DIST_DIR"
VERIFY
chmod +x "$work/checkout/scripts/package-verify.sh"
validator=$work/checkout/scripts/validate_luarocks.sh
[[ $(env -u LQL_DIST_DIR -u LQL_LUA_REHEARSAL_DIR sh "$validator") == build/package-lua-rehearsal ]] ||
  fail 'standalone Lua validator did not select the default rehearsal'
[[ $(env -u LQL_DIST_DIR LQL_LUA_REHEARSAL_DIR=build/custom-rock sh "$validator") == build/custom-rock ]] ||
  fail 'standalone Lua validator ignored the rehearsal override'
[[ $(LQL_LUA_REHEARSAL_DIR=build/custom-rock LQL_DIST_DIR=dist sh "$validator") == dist ]] ||
  fail 'standalone Lua validator ignored the explicit artifact directory'
lua_headers=$work/checkout/build/debug-lua/lua-5.5.1/src
mkdir -p "$lua_headers" "$work/checkout/build/release/generated/include/lql" "$work/checkout/build/luarocks"
touch "$lua_headers/lua.h"
printf '#define LQL_VERSION "0.4.1"\n' >"$work/checkout/build/release/generated/include/lql/version.h"
printf 'existing rock\n' >"$work/checkout/build/luarocks/keep"
if env -u LQL_LUA_SDK_PREFIX -u LQL_LUAROCKS_TREE LIBLQL_TOOLCHAIN_OVERRIDE=1 CC="$(command -v cc)" \
  LQL_LUA_ROCK_LUA_INCDIR="$lua_headers" sh "$work/checkout/scripts/build_lua_rock.sh" \
  >"$work/missing-default-sdk.log" 2>&1; then
  fail 'rock refresh accepted a missing default SDK'
fi
grep -Fq 'expected a prepared liblql SDK' "$work/missing-default-sdk.log" || fail 'missing default SDK diagnostic'
grep -Fxq 'existing rock' "$work/checkout/build/luarocks/keep" || fail 'rock refresh deleted the existing tree'
mkdir "$work/sibling/sdk-scratch"
ln -s "$work/sibling/sdk-scratch" "$work/checkout/build/sdk-parent"
if sh "$work/checkout/scripts/install_lua_sdk.sh" "$work/checkout/build/producer" \
  "$work/checkout/build/sdk-parent/sdk" >"$work/sdk-scratch.log" 2>&1; then
  fail 'SDK refresh accepted a symlinked staging parent'
fi
grep -Fq 'symlinked workspace' "$work/sdk-scratch.log" || fail 'missing SDK scratch diagnostic'
[[ -z $(ls -A "$work/sibling/sdk-scratch") ]] || fail 'SDK refresh wrote outside the checkout'
unlink "$work/checkout/build/sdk-parent"
touch "$work/checkout/source" "$work/sibling/keep"
if sh "$work/checkout/scripts/remove_path.sh" "$work/checkout/source"; then fail 'deleted source through cleanup'; fi
[[ -f "$work/checkout/source" ]] || fail 'source disappeared'
ln -s "$work/sibling" "$work/checkout/build/borrowed"
if sh "$work/checkout/scripts/remove_path.sh" "$work/checkout/build/borrowed/keep"; then fail 'accepted borrowed output'; fi
[[ -f "$work/sibling/keep" ]] || fail 'borrowed output disappeared'
for kind in deps toolchains; do
  cmake -DLQL_CACHE_PATH="$work/checkout/.cache/cold" -DLQL_CACHE_KIND="$kind" \
    -P "$work/checkout/cmake/LqlCachePaths.cmake"
  [[ ! -e "$work/checkout/.cache" ]] || fail 'cache inspection provisioned state'
  for path in relative "$work/sibling" "$work/checkout/build/borrowed/cold"; do
    if cmake -DLQL_CACHE_PATH="$path" -DLQL_CACHE_KIND="$kind" \
      -P "$work/checkout/cmake/LqlCachePaths.cmake" >"$work/cache-path.log" 2>&1; then fail "accepted borrowed cache: $path"; fi
  done
done
# A symlink replacing an entire owned root is still borrowed state.
ln -s "$work/sibling" "$work/checkout/.cache"
if cmake -DLQL_CACHE_PATH="$work/checkout/.cache/cold" -DLQL_CACHE_KIND=deps \
  -P "$work/checkout/cmake/LqlCachePaths.cmake" >"$work/cache-path.log" 2>&1; then fail 'accepted symlinked cache root'; fi
rm "$work/checkout/.cache"
# Required heap checks fail on absent inputs, before attempting instrumentation.
mkdir -p "$work/bin"
printf '#!/bin/sh\nexit 91\n' >"$work/bin/valgrind"; chmod +x "$work/bin/valgrind"
if PATH="$work/bin:$PATH" LQL_DIRECT_BENCH_PATH="$work/missing" sh scripts/check_direct_live_heap.sh >"$work/heap.log" 2>&1; then fail 'heap gate skipped missing binary'; fi
grep -F 'benchmark binary is unavailable' "$work/heap.log" >/dev/null
# Release preconditions run without creating tags, signing keys or Git fixtures.
cp scripts/{check_release_commit,print_release_version}.sh "$work/checkout/scripts/"
cp cmake/{LqlVersion,PrintLqlVersion}.cmake "$work/checkout/cmake/"
cat >"$work/bin/git" <<'GIT'
#!/bin/sh
case "$1" in
 symbolic-ref) case "$*" in
   *refs/remotes/origin/HEAD*) echo origin/trunk ;;
   *refs/tags/*) [ "${FIXTURE_SYMBOLIC:-0}" = 1 ] || exit 1; echo refs/tags/other ;;
   *) echo "${FIXTURE_BRANCH:-trunk}" ;;
 esac ;;
 status)
   case "${FIXTURE_DIRTY:-0}" in
     tracked) echo ' M tracked.c' ;;
     untracked) echo '?? untracked.c' ;;
   esac ;;
 rev-parse) case "$2" in
   --show-toplevel) pwd -P ;;
   HEAD) echo head ;;
   *) echo "${FIXTURE_TAG_COMMIT:-head}" ;;
 esac ;;
 tag) echo v0.0.1; if [ "${FIXTURE_AMBIGUOUS:-0}" = 1 ]; then echo v0.0.2; fi ;;
 cat-file) echo "${FIXTURE_TAG_TYPE:-commit}" ;;
 verify-commit) [ "${FIXTURE_SIGNATURE:-valid}" = valid ] ;;
 *) exit 92 ;;
esac
GIT
chmod +x "$work/bin/git"
env -u LQL_VERSION_OVERRIDE -u LQL_RELEASE_TARGETS -u LQL_DIST_DIR PATH="$work/bin:$PATH" sh "$work/checkout/scripts/check_release_commit.sh" >"$work/release.log" 2>&1
for setting in FIXTURE_BRANCH=feature FIXTURE_DIRTY=tracked FIXTURE_DIRTY=untracked \
  FIXTURE_TAG_TYPE=tag FIXTURE_SIGNATURE=invalid LQL_VERSION_OVERRIDE=0.0.1 \
  LQL_RELEASE_TARGETS=x86_64-linux-gnu LQL_DIST_DIR=build/candidate \
  FIXTURE_AMBIGUOUS=1 FIXTURE_SYMBOLIC=1 FIXTURE_TAG_COMMIT=other; do
 if env -u LQL_VERSION_OVERRIDE -u LQL_RELEASE_TARGETS -u LQL_DIST_DIR PATH="$work/bin:$PATH" "$setting" sh "$work/checkout/scripts/check_release_commit.sh" >"$work/release.log" 2>&1; then fail "accepted invalid release: $setting"; fi
done
# The development CLI has a workstation loader and cannot be staged for shipment.
CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$root/build/debug" \
  --prefix "$work/development-cli" --component clql
[[ ! -e "$work/development-cli" ]] || fail 'installed the development CLI component'

# CMake accepts lowercase Debug and SDK install paths outside the CLI component.
if [[ $(uname -s) == Linux && $(uname -m) == x86_64 ]]; then
  mkdir "$work/other-case"
  multiarch_case=$work/multiarch-case
  fixture_build=$root/build/lifecycle-check/lowercase-debug
  if [[ ${LIBLQL_TOOLCHAIN_OVERRIDE:-} == 1 ]]; then
    multiarch_case+=/override
    fixture_build=$work/lowercase-debug
  fi
  mkdir -p "$multiarch_case/relative"
  ln -s "$work/other-case" "$multiarch_case/relative/build"
  if LQL_PKGCONFIG_MULTIARCH_BUILD_DIR="$work/multiarch-case" \
    sh scripts/check_pkgconfig_multiarch.sh >"$work/multiarch.log" 2>&1; then
    fail 'multiarch accepted a symlinked build directory'
  fi
  grep -Fq 'symlinked workspace' "$work/multiarch.log" ||
    fail 'missing diagnostic for symlinked multiarch build directory'
  ln -s "$work/other-case" "$work/multiarch-alias"
  if LQL_PKGCONFIG_MULTIARCH_BUILD_DIR="$work/multiarch-alias" \
    sh scripts/check_pkgconfig_multiarch.sh >"$work/multiarch.log" 2>&1; then
    fail 'multiarch accepted a symlinked fixture root'
  fi
  grep -Fq 'symlinked workspace' "$work/multiarch.log" ||
    fail 'missing diagnostic for symlinked multiarch fixture root'
  [[ -z $(ls -A "$work/other-case") ]] || fail 'multiarch wrote outside the selected case'

  cmake -S "$root" -B "$fixture_build" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" \
    -DLQL_TARGET_ID=x86_64-linux-gnu -DCMAKE_BUILD_TYPE=debug \
    -DLQL_CLQL_STATIC=ON -DLQL_BUILD_DIRECT_PROBE=OFF \
    -DCMAKE_INSTALL_BINDIR="$fixture_build/outside-cli/bin" \
    -DCMAKE_INSTALL_DATADIR="$fixture_build/outside-cli/share"
  cmake --build "$fixture_build" --target clql
  case $(sed -n '/^LQL_USES_GLIBC:INTERNAL=/p' "$fixture_build/CMakeCache.txt") in
    LQL_USES_GLIBC:INTERNAL=1)
      cmake --build "$fixture_build" --target lql_thread_stack_test
      ctest --test-dir "$fixture_build" -R '^lql\.thread_stack\.contract$' \
        --stop-on-failure --output-on-failure --no-tests=error
      ;;
    LQL_USES_GLIBC:INTERNAL=)
      [[ ${LIBLQL_TOOLCHAIN_OVERRIDE:-} == 1 ]] || fail 'the default Debug fixture did not detect glibc'
      ;;
    *) fail 'the Debug fixture did not record its glibc detection result' ;;
  esac
  CMAKE_INSTALL_MODE=COPY DESTDIR= cmake --install "$fixture_build" \
    --prefix "$work/portable-cli" --component clql
  [[ -x "$work/portable-cli/bin/clql" && -f "$work/portable-cli/share/doc/clql/README.md" ]] ||
    fail 'portable CLI component lost its package layout'
  [[ ! -e "$fixture_build/outside-cli" ]] || fail 'CLI component escaped its staging prefix'
fi

# Exercise actual archive entrypoints under differing umasks and timestamps.
for round in one two; do
 (
  if [[ "$round" = one ]]; then umask 022; else umask 077; fi
  mkdir -p "$work/$round/payload/nested"
  printf payload >"$work/$round/payload/nested/data"
  printf '#!/bin/sh\nexit 0\n' >"$work/$round/payload/run"; chmod u+x "$work/$round/payload/run"
  ln -s nested/data "$work/$round/payload/link"
  touch -t 203001010000 "$work/$round/payload/nested/data"
  sh scripts/create_tar_gz.sh "$work/$round" "$work/$round.tar.gz" payload
  ln -s dist "$work/$round/output"
  export LQL_DIST_DIR="$work/$round/output"
  mkdir "$work/$round/lua"
  printf 'locally maintained\n' >"$work/$round/lua/rockpack"
  LQL_LUA_PACKAGE_BUILD_DIR="$work/$round/lua" sh scripts/package_lua.sh >"$work/$round.log" 2>&1
  grep -Fxq 'locally maintained' "$work/$round/lua/rockpack" || fail 'Lua staging replaced an unrelated path'
  [[ -z $(find "$work/$round/lua" -name 'run.*' -print -quit) ]] || fail 'Lua packaging left staging scratch'
  sh scripts/package-verify.sh checksums
 )
done
cmp "$work/one.tar.gz" "$work/two.tar.gz" || fail 'tar bytes depend on staging metadata'
for archive in "$work/one/dist/"*; do cmp "$archive" "$work/two/dist/${archive##*/}" || fail 'Lua artifact is not deterministic'; done

# Give each incomplete source tarball a matching manifest and valid checksums.
source_dist=$work/source-dist
LQL_DIST_DIR="$source_dist" LQL_SOURCE_PACKAGE_BUILD_DIR="$work/source-stage" sh scripts/package_source.sh
source_name=liblql-$(sh scripts/print_release_version.sh)
mkdir "$work/source-extract"
tar -xzf "$source_dist/$source_name.tar.gz" -C "$work/source-extract"
source_root=$work/source-extract/$source_name
cp "$source_root/RELEASE_MANIFEST" "$work/source-manifest"
for path in cmake/LqlLuaSdk.cmake cmake/lua-sdk-check/CMakeLists.txt scripts/install_lua_sdk.sh; do
  mv "$source_root/$path" "$work/missing"
  grep -Fxv "$path" "$work/source-manifest" >"$source_root/RELEASE_MANIFEST"
  tar -czf "$source_dist/$source_name.tar.gz" -C "$work/source-extract" "$source_name"
  (cd "$source_dist" && sha256sum "$source_name.tar.gz" >"$source_name-CHECKSUMS")
  if LQL_DIST_DIR="$source_dist" LQL_PACKAGE_VERIFY_DIR="$work/source-verify" \
    sh scripts/package-verify.sh source >"$work/source.log" 2>&1; then
    fail "source verification accepted an archive missing $path"
  fi
  grep -Fq "missing source payload path: $path" "$work/source.log" || {
    cat "$work/source.log"; fail "missing source payload diagnostic for $path";
  }
  mv "$work/missing" "$source_root/$path"
done
# Target identity comes from artifact bytes as well as the chosen toolchain.
reader=$(command -v readelf)
cat >"$work/checkout/build/CMakeCache.txt" <<CACHE
CMAKE_C_COMPILER:FILEPATH=/usr/bin/cc
CMAKE_READELF:FILEPATH=$reader
LQL_TARGET_ID:STRING=aarch64-linux-gnu
CACHE
if scripts/check_artifact_architecture.sh /bin/sh aarch64-linux-gnu "$work/checkout/build" >"$work/arch.log" 2>&1; then fail 'accepted native bytes as aarch64'; fi
grep -F 'expected AArch64/ELF64' "$work/arch.log" >/dev/null
printf 'lifecycle contracts: output ownership, release preconditions, required inputs, archive bytes and target identity passed\n'
