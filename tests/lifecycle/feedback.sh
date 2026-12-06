#!/usr/bin/env bash
# Exercise the real Make graph with cheap stand-ins for tools and costly gates.
set -euo pipefail
# The synthetic checkout supplies its own command-line overrides.
unset MAKEFLAGS MAKEOVERRIDES MFLAGS
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
work=$(mktemp -d "$root/build/tmp/feedback.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$work"' EXIT
checkout=$work/checkout
mkdir -p "$checkout/scripts" "$checkout/bin" "$checkout/reference/go-benchmark"
cp "$root/Makefile" "$checkout/"
export TRACE=$work/trace
fail() { printf 'feedback contract: %s\n' "$*" >&2; exit 1; }
cat >"$work/step" <<'STEP'
#!/bin/sh
name=${0##*/}
case "$name" in
  run_linux_release_matrix.sh)
    if [ "${FIXTURE_FINAL_RELEASE:-0}" = 1 ]; then
      [ "$LQL_DIST_DIR" = dist ] && [ ! -L build/final-release-link ] || exit 81
    fi
    ;;
  package.sh|package-verify.sh)
    root=$(pwd -P)
    . scripts/package_output.sh
    lql_package_output binary || exit $?
    printf 'package-output %s %s\n' "$dist_dir" "$checksum_suffix" >>"$TRACE"
    ;;
esac
printf '%s %s\n' "$name" "$*" >>"$TRACE"
if [ "${FAIL_STEP:-}" = "$name" ]; then exit 63; fi
STEP
for script in check_owned_path.sh build.sh deps.sh check_lua_symbols.sh install_lua_sdk.sh \
  check_lifecycle_version_contract.sh \
  check_development_runtime.sh check_valgrind.sh check_direct_parity_smoke.sh \
  check_direct_perf_gate.sh check_direct_parity_matrix.sh package.sh package_matrix.sh \
  package-verify.sh run_linux_release_matrix.sh; do
  cp "$work/step" "$checkout/scripts/$script"
  chmod +x "$checkout/scripts/$script"
done
cp "$root/scripts/"{check_thread_stack.sh,create_tar_gz.sh,package_output.sh,package_verify.sh,print_release_uploads.sh,remove_path.sh} "$checkout/scripts/"
for tool in cmake ctest go; do
  cp "$work/step" "$checkout/bin/$tool"
  chmod +x "$checkout/bin/$tool"
done
export PATH="$checkout/bin:$PATH"
cat >"$checkout/scripts/check_release_commit.sh" <<'RELEASE'
#!/bin/sh
test -d "$TMPDIR" || exit 63
printf 'signature preflight has temporary storage\n'
exit 64
RELEASE
if make --no-print-directory -C "$checkout" release >"$work/release.log" 2>&1; then
  fail 'release continued after refusing the commit'
fi
grep -Fx 'signature preflight has temporary storage' "$work/release.log" >/dev/null ||
  fail 'release preflight lacked temporary storage in a fresh checkout'

gates='ctest-contract test test-release musl-stack-check development-runtime-check valgrind sdk-parity-gate direct-perf-gate package-verify'
sed -i "s/^override LQL_STANDARD_GATES := .*/override LQL_STANDARD_GATES := $gates/" "$checkout/Makefile"
run_graph() {
  local operation=$1
  shift
  : >"$TRACE"
  make --no-print-directory "$@" -C "$checkout" "$operation" TEST_ALL_GATES=test-release \
    >"$work/make.log" 2>&1
}
count() { awk -v step="$1" '$1 == step { n++ } END { print n+0 }' "$TRACE"; }
once() { [[ $(count "$1") == 1 ]] || fail "$1 did not run exactly once"; }
run_graph prerelease || { cat "$work/make.log"; fail 'prerelease graph failed'; }
for step in build.sh check_development_runtime.sh check_valgrind.sh \
  check_lifecycle_version_contract.sh \
  check_direct_parity_smoke.sh check_direct_perf_gate.sh \
  check_direct_parity_matrix.sh \
  run_linux_release_matrix.sh; do
  once "$step"
done
for step in package.sh package-verify.sh; do
  [[ $(count "$step") == 0 ]] || fail "prerelease duplicated binary proof: $step"
done
[[ $(grep -Fc 'cmake --preset release' "$TRACE") == 1 ]] || fail 'release build configured twice'
once install_lua_sdk.sh
[[ $(count go) == 2 ]] || fail 'benchmark tools were rebuilt per parity gate'
[[ $(count ctest) == 3 ]] || fail 'native Debug and musl Debug/Release coverage changed'
grep -F 'ctest --preset debug ' "$TRACE" >/dev/null || fail 'native debug tests omitted'
for preset in musl-debug musl-release; do
  [[ $(grep -Fc "ctest --test-dir build/$preset " "$TRACE") == 1 ]] || fail "$preset tests duplicated or omitted"
done
previous=0
for step in check_lifecycle_version_contract.sh check_direct_parity_smoke.sh check_direct_perf_gate.sh \
  check_direct_parity_matrix.sh run_linux_release_matrix.sh; do
  current=$(awk -v step="$step" '$1 == step { print NR }' "$TRACE")
  (( current > previous )) || fail 'release proof stages ran out of order'
  previous=$current
done
run_graph release-pipeline || { cat "$work/make.log"; fail 'standalone release pipeline failed'; }
once check_lifecycle_version_contract.sh
once run_linux_release_matrix.sh
for step in check_lifecycle_version_contract.sh check_direct_parity_smoke.sh check_direct_parity_matrix.sh; do
  export FAIL_STEP=$step
  if run_graph release-pipeline -k; then fail "accepted failed gate $step"; fi
  once "$step"
  [[ $(count run_linux_release_matrix.sh) == 0 ]] || fail 'packaged after a failed gate'
done
unset FAIL_STEP
cat >"$checkout/scripts/check_release_commit.sh" <<'RELEASE'
#!/bin/sh
test "$(realpath -m -- "$LQL_DIST_DIR")" = "$(pwd -P)/dist"
RELEASE
cat >"$checkout/scripts/clean.sh" <<'CLEAN'
#!/bin/sh
set -eu
test -L build/final-release-link
unlink build/final-release-link
CLEAN
chmod +x "$checkout/scripts/clean.sh"
ln -s ../dist "$checkout/build/final-release-link"
: >"$TRACE"
FIXTURE_FINAL_RELEASE=1 make --no-print-directory -C "$checkout" release \
  LQL_DIST_DIR=build/final-release-link >"$work/release.log" 2>&1 || {
  cat "$work/release.log"; fail 'release lost its destination after cleanup';
}
once check_lifecycle_version_contract.sh
for operation in prerelease release-pipeline; do
  : >"$TRACE"
  if make --no-print-directory -k -C "$checkout" "$operation" LQL_DIST_DIR=build/selected \
    TEST_ALL_GATES="$gates" LQL_RELEASE_TARGETS=x86_64-linux-musl >"$work/make.log" 2>&1; then
    fail "$operation accepted a partial release matrix"
  fi
  grep -Fq 'unset LQL_RELEASE_TARGETS' "$work/make.log" || fail 'missing partial matrix diagnostic'
  [[ ! -s "$TRACE" ]] || fail "$operation started checks with a partial release matrix"
done
: >"$TRACE"
make --no-print-directory -C "$checkout" test-all-gates TEST_ALL_GATES=test-release \
  >"$work/make.log" 2>&1 || { cat "$work/make.log"; fail 'optimized test-all lane failed'; }
grep -Fx 'ctest --test-dir build/release --stop-on-failure --output-on-failure --no-tests=error' \
  "$TRACE" >/dev/null || fail 'test-all skipped the full optimized native suite'
: >"$TRACE"
mkdir -p "$checkout/build/rehearsal"
ln -s rehearsal "$checkout/build/rehearsal-link"
make --no-print-directory -C "$checkout" package-verify \
  LQL_DIST_DIR=dist LQL_BINARY_PACKAGE_DIR=build/rehearsal-link >"$work/make.log" 2>&1 || {
  cat "$work/make.log"; fail 'binary rehearsal failed';
}
once package-verify.sh
[[ $(count package.sh) == 2 ]] || fail 'binary rehearsal did not stage the SDK and CLI once each'
grep -Fx 'package-verify.sh binary' "$TRACE" >/dev/null || fail 'missing binary manifest scope'
expected_packages=$'package.sh x86_64-linux-gnu binary\npackage.sh x86_64-linux-gnu binary cli'
[[ $(grep '^package.sh ' "$TRACE") == "$expected_packages" ]] ||
  fail 'binary rehearsal did not stage the SDK before appending the CLI'
[[ $(grep -Fxc "package-output $checkout/build/rehearsal BINARY-SHA256" "$TRACE") == 3 ]] ||
  fail 'binary steps did not share the isolated output and manifest'
[[ $(count run_linux_release_matrix.sh) == 0 ]] || fail 'binary rehearsal produced a matrix'
for first in package package-clql; do
  if [[ "$first" == package ]]; then second=package-clql; else second=package; fi
  : >"$TRACE"
  make --no-print-directory -C "$checkout" "$first" "$second" \
    LQL_BINARY_PACKAGE_DIR=build/rehearsal-link >"$work/make.log" 2>&1 || {
    cat "$work/make.log"; fail "binary package goals failed in $first order";
  }
  [[ $(grep '^package.sh ' "$TRACE") == "$expected_packages" ]] ||
    fail "binary package goals repeated or reordered SDK staging in $first order"
done
mkdir "$checkout/dist"
ln -s ../dist "$checkout/build/release-link"
for paths in 'dist dist' 'dist build/release-link' 'dist build/package/rehearsal' \
  'build/rehearsal build/rehearsal' 'build/rehearsal build/rehearsal/child' \
  'build/rehearsal/child build/rehearsal'; do
  read -r release_output rehearsal_output <<<"$paths"
  : >"$TRACE"
  if make --no-print-directory -C "$checkout" package-verify \
    LQL_DIST_DIR="$release_output" LQL_BINARY_PACKAGE_DIR="$rehearsal_output" \
    >"$work/make.log" 2>&1; then
    fail "accepted overlapping package outputs: $paths"
  fi
  grep -F 'binary rehearsal:' "$work/make.log" >/dev/null || fail 'missing overlap diagnostic'
  [[ $(count package.sh) == 0 ]] || fail 'staged packages before rejecting overlap'
done
binary_output="$checkout/build/blocked-binary"
mkdir "$binary_output"
(
  cd "$binary_output"
  printf 'locally maintained\n' >verify
  printf 'existing artifact\n' >liblql-0.4.1-x86_64-linux-gnu.tar.gz
  sha256sum liblql-0.4.1-x86_64-linux-gnu.tar.gz >liblql-0.4.1-BINARY-SHA256
)
cp "$binary_output/liblql-0.4.1-BINARY-SHA256" "$work/blocked-binary-checksums"
: >"$TRACE"
if make --no-print-directory -C "$checkout" package-verify LQL_BINARY_PACKAGE_DIR="$binary_output" \
  >"$work/make.log" 2>&1; then
  fail 'binary rehearsal accepted a verification workspace blocked by a file'
fi
grep -Fq 'expected a directory' "$work/make.log" || fail 'missing binary workspace diagnostic'
[[ $(count package.sh) == 0 ]] || fail 'binary rehearsal staged archives before validating verification path'
cmp "$work/blocked-binary-checksums" "$binary_output/liblql-0.4.1-BINARY-SHA256"
(cd "$binary_output" && sha256sum -c liblql-0.4.1-BINARY-SHA256) >/dev/null
grep -Fxq 'locally maintained' "$binary_output/verify" || fail 'binary rehearsal replaced the blocking file'
rm "$binary_output/verify"
mkdir "$binary_output/verify"
chmod 500 "$binary_output/verify"
if [[ ! -w "$binary_output/verify" ]]; then
  : >"$TRACE"
  if make --no-print-directory -C "$checkout" package-verify LQL_BINARY_PACKAGE_DIR="$binary_output" \
    >"$work/make.log" 2>&1; then
    fail 'binary rehearsal accepted a read-only verification directory'
  fi
  grep -Fq 'need a writable, searchable directory' "$work/make.log" ||
    fail 'missing read-only verification directory diagnostic'
  [[ $(count package.sh) == 0 ]] || fail 'binary rehearsal staged archives before rejecting read-only verification'
  cmp "$work/blocked-binary-checksums" "$binary_output/liblql-0.4.1-BINARY-SHA256"
  (cd "$binary_output" && sha256sum -c liblql-0.4.1-BINARY-SHA256) >/dev/null
fi
chmod 700 "$binary_output/verify"
cp "$root/scripts/check_owned_path.sh" "$checkout/scripts/"
cp "$root/scripts/check_development_runtime.sh" "$checkout/scripts/"
cp "$root/scripts/"{build_lua_rock.sh,package_matrix.sh,package_source.sh,package_lua.sh} "$checkout/scripts/"
cp "$root/scripts/"{check_source_manifest_exactness.sh,stage_release_sources.sh} "$checkout/scripts/"
cp "$root/scripts/package.sh" "$checkout/scripts/package-release.sh"
cp "$work/step" "$checkout/scripts/cross_build.sh"
printf '#!/bin/sh\nprintf "%%s\\n" 0.4.1\n' >"$checkout/scripts/print_release_version.sh"
cat >"$checkout/scripts/cpkt-toolchains.sh" <<'TOOLCHAIN'
#!/bin/sh
set -eu
printf '%s %s\n' "$1" "$2" >>"$TRACE.toolchains"
[ "$1" = discover ] || exit 91
if [ "${ERROR_TOOLCHAIN:-}" = "$2" ]; then
  printf 'status=missing\n'
  exit 78
fi
if [ "${MISSING_TOOLCHAIN:-}" = "$2" ]; then
  printf 'status=missing\n'
else
  printf 'status=ready\n'
  if [ "$2" = x86_64-linux-gnu ]; then
    root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
    printf 'cc=%s/cc\nreadelf=%s/readelf\nsysroot=%s/sysroot\n' \
      "$root/build/native-toolchain" "$root/build/native-toolchain" "$root/build/native-toolchain"
  fi
fi
TOOLCHAIN
chmod +x "$checkout/scripts/cpkt-toolchains.sh"
cat >>"$checkout/scripts/package_output.sh" <<'RUNNER'
lql_lua_runner_uses_sdk() {
  grep -Fxq "$2/lib/liblql.so.0" "$1"
}
RUNNER
(
  cd "$checkout"
  root=$checkout
  unset LQL_PACKAGE_VERIFY_DIR LQL_SOURCE_PACKAGE_BUILD_DIR LQL_LUA_PACKAGE_BUILD_DIR
  unset LQL_SOURCE_REHEARSAL_DIR LQL_LUA_REHEARSAL_DIR
  export LQL_DIST_DIR=dist LQL_BINARY_PACKAGE_DIR=build/rehearsal
  ln -s ../dist build/final-release-link
  printf 'prior release inventory\n' >dist/retained
  : >"$TRACE"
  if make --no-print-directory release LQL_DIST_DIR=build/final-release-link LQL_RELEASE_TARGETS= \
    LQL_BINARY_PACKAGE_DIR=dist >"$work/overlap.log" 2>&1; then
    fail 'final release accepted a binary rehearsal in dist'
  fi
  grep -Fq 'overlaps release output dist' "$work/overlap.log" || fail 'missing final release output diagnostic'
  [[ ! -s "$TRACE" && -L build/final-release-link ]] || fail 'final release started its gates or cleaned before path validation'
  grep -Fxq 'prior release inventory' dist/retained || fail 'final release discarded its previous inventory'
  rm build/final-release-link dist/retained
  : >"$TRACE"
  if make --no-print-directory -k lua-rock LQL_LUA_SDK_PREFIX=build/luarocks/sdk \
    LQL_LUAROCKS_TREE=build/luarocks >"$work/overlap.log" 2>&1; then
    fail 'Lua rock target accepted overlapping installation paths'
  fi
  grep -Fq 'SDK prefix and LuaRocks tree overlap' "$work/overlap.log" || fail 'missing Lua rock preflight diagnostic'
  [[ ! -s "$TRACE" && ! -e build/luarocks ]] || fail 'Lua rock target started prerequisites before preflight'
  : >"$TRACE"
  if make --no-print-directory -k lua-artifact-smoke LQL_LUA_REHEARSAL_DIR=dist \
    >"$work/overlap.log" 2>&1; then
    fail 'Lua artifact smoke accepted release dist'
  fi
  grep -Fq 'standalone source packaging requires LQL_DIST_DIR under build/' "$work/overlap.log" ||
    fail 'missing Lua artifact output diagnostic'
  [[ ! -s "$TRACE" ]] || fail 'Lua artifact smoke started prerequisites before validating its output'
  lua_candidate=build/lua-candidate
  mkdir "$lua_candidate"
  printf 'retained Lua archive\n' >"$lua_candidate/liblql-lua-0.4.0.tar.gz"
  (cd "$lua_candidate" && sha256sum liblql-lua-0.4.0.tar.gz >liblql-0.4.0-CHECKSUMS)
  for operation in lua-artifact-smoke test-all; do
    if make --no-print-directory -k "$operation" TEST_ALL_GATES=lua-artifact-smoke \
      LQL_LUA_REHEARSAL_DIR="$lua_candidate" LQL_PACKAGE_VERIFY_DIR="$lua_candidate" \
      >"$work/overlap.log" 2>&1; then
      fail "$operation accepted overlapping Lua verification workspace"
    fi
    grep -Fq 'scratch overlaps package output' "$work/overlap.log" ||
      fail "missing $operation Lua artifact workspace diagnostic"
    [[ ! -s "$TRACE" ]] || fail "$operation started Lua prerequisites before workspace validation"
    (cd "$lua_candidate" && sha256sum --strict -c liblql-0.4.0-CHECKSUMS) >/dev/null
    [[ $(find "$lua_candidate" -mindepth 1 | wc -l) == 2 ]] || fail "$operation published Lua artifacts after rejection"
  done
  . scripts/package_output.sh
  lql_package_output binary
  release_manifest=$dist_dir/liblql-0.4.1-CHECKSUMS
  sdk=liblql-0.4.1-x86_64-linux-gnu.tar.gz
  printf 'release artifact\n' >"$dist_dir/$sdk"
  printf 'release manifest\n' >"$release_manifest"
  if lql_package_output binary; then fail 'accepted previous release output'; fi
  grep -Fx 'release artifact' "$dist_dir/$sdk" >/dev/null
  grep -Fx 'release manifest' "$release_manifest" >/dev/null
  rm "$release_manifest"
  if lql_package_output binary; then fail 'accepted artifact without manifest ownership'; fi
  printf 'invalid  %s\n' "$sdk" >"$dist_dir/liblql-0.4.1-BINARY-SHA256"
  if lql_package_output binary; then fail 'malformed checksum record authorizes rehearsal cleanup'; fi
  grep -Fxq 'release artifact' "$dist_dir/$sdk" || fail 'malformed inventory removed its existing archive'
  (cd "$dist_dir" && sha256sum "$sdk" >liblql-0.4.1-BINARY-SHA256)
  printf 'unrelated output\n' >"$dist_dir/keep"
  lql_package_output binary
  lql_reset_rehearsal_inventory
  [[ ! -e "$dist_dir/$sdk" && ! -e "$rehearsal_manifest" ]] || fail 'left owned artifacts after reset'
  grep -Fx 'unrelated output' "$dist_dir/keep" >/dev/null

  mkdir -p "$package_stage/payload" "$work/fail-gzip"
  printf 'test bytes\n' >"$package_stage/payload/file"
  printf '#!/bin/sh\nexit 87\n' >"$work/fail-gzip/gzip"
  chmod +x "$work/fail-gzip/gzip"
  archive=$dist_dir/$sdk
  checksums=$dist_dir/liblql-0.4.1-BINARY-SHA256
  if PATH="$work/fail-gzip:$PATH" lql_write_package "$archive" "$checksums" payload reset; then
    fail 'accepted failed archive compression'
  fi
  [[ ! -e "$archive" && ! -e "$checksums" ]] || fail 'published a partial archive'
  [[ -z $(find "$dist_dir" -maxdepth 1 -name '.package.*' -print) ]] ||
    fail 'left pending archive scratch'
  lql_package_output binary
  lql_write_package "$archive" "$checksums" payload reset
  (cd "$dist_dir" && sha256sum -c "${checksums##*/}") >/dev/null
  mkdir "$dist_dir/blocked-directory"
  ln -s blocked-directory "$dist_dir/blocked-link"
  cp "$checksums" "$work/original-checksums"
  for destination in "$dist_dir/blocked-directory" "$dist_dir/blocked-link"; do
    if lql_write_package "$destination" "$checksums" payload append ||
       lql_write_package "$dist_dir/unpublished" "$destination" payload append; then
      fail 'published a package with a directory destination'
    fi
    cmp "$checksums" "$work/original-checksums" || fail 'changed manifest after rejecting a destination'
    [[ ! -e "$dist_dir/unpublished" && -z $(ls -A "$dist_dir/blocked-directory") ]] ||
      fail 'wrote an archive after rejecting a destination'
  done
  if LQL_DIST_DIR=build/rehearsal lql_package_output release; then
    fail 'release output overlapped the selected rehearsal'
  fi
  if LQL_DIST_DIR=build/rehearsal LQL_BINARY_PACKAGE_DIR=build/another lql_package_output release; then
    fail 'release output overwrote an earlier rehearsal'
  fi
  (cd build/rehearsal && sha256sum -c "${checksums##*/}") >/dev/null
  mkdir "$dist_dir/verify"
  printf 'locally maintained\n' >"$dist_dir/verify/notes.txt"
  if sh scripts/package_verify.sh binary >"$work/overlap.log" 2>&1; then
    fail 'verified an SDK-only manifest as a complete binary rehearsal'
  fi
  grep -Fq 'binary rehearsal requires exactly the native SDK and CLI' "$work/overlap.log" ||
    fail 'binary verification did not reach the inventory check'
  grep -Fxq 'locally maintained' "$dist_dir/verify/notes.txt" || fail 'binary verification removed unrelated notes'
  [[ -z $(find "$dist_dir/verify" -maxdepth 1 -name 'run.*' -print) ]] ||
    fail 'binary verification left scratch after failure'
  cli=clql-0.4.1-x86_64-linux-gnu.tar.gz
  printf 'unchecked CLI payload\n' >"$dist_dir/$cli"
  printf 'invalid  %s\n' "$cli" >>"$checksums"
  if sh scripts/package_verify.sh binary >"$work/overlap.log" 2>&1; then
    fail 'verified a binary manifest with a malformed checksum record'
  fi
  grep -Fq 'invalid inventory' "$work/overlap.log" || fail 'missing malformed checksum diagnostic'
  rm "$dist_dir/$cli"
  cp "$work/original-checksums" "$checksums"
  printf 'release artifact\n' >"dist/$sdk"
  (cd dist && sha256sum "$sdk" >liblql-0.4.1-CHECKSUMS)
  if LQL_RELEASE_TARGETS=x86_64-linux-gnu sh scripts/package_matrix.sh >"$work/overlap.log" 2>&1; then
    fail 'selected matrix accepted release dist'
  fi
  grep -Fq 'selected targets need a dedicated LQL_DIST_DIR' "$work/overlap.log" ||
    fail 'missing diagnostic for selected matrix output'
  for targets in 'x86_64-linux-gnu unknown' 'x86_64-linux-gnu x86_64-linux-gnu'; do
    if LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS="$targets" \
      sh scripts/package_matrix.sh >"$work/overlap.log" 2>&1; then
      fail "accepted invalid matrix targets: $targets"
    fi
    grep -Eq 'unknown target|repeated target' "$work/overlap.log" || fail 'missing target diagnostic'
    [[ ! -e build/selected ]] || fail 'matrix created outputs before rejecting its targets'
  done
  for operation in release-matrix cross-build; do
    : >"$TRACE"
    if make --no-print-directory "$operation" LQL_RELEASE_TARGETS=x86_64-linux-gnu \
      LQL_DIST_DIR=dist >"$work/overlap.log" 2>&1; then
      fail "$operation used dist for a selected matrix"
    fi
    grep -Fq 'selected targets need a dedicated LQL_DIST_DIR' "$work/overlap.log" ||
      fail "missing $operation output diagnostic"
    [[ ! -s "$TRACE" ]] || fail "$operation started prerequisites before rejecting its output"
  done
  : >"$TRACE"
  if make --no-print-directory release-matrix LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu \
    >"$work/overlap.log" 2>&1; then
    fail 'selected matrix accepted missing native Lua prerequisites'
  fi
  grep -Fq 'prepare native Lua prerequisites with make build-debug-lua' "$work/overlap.log" ||
    fail 'missing native Lua prerequisite diagnostic'
  [[ ! -s "$TRACE" && ! -e build/selected ]] || fail 'selected matrix wrote outputs before checking prerequisites'
  mkdir -p build/lua-sdk/include/lql build/lua-sdk/lib build/debug-lua/lua-5.5.1/src
  touch build/lua-sdk/include/lql/lql.h build/lua-sdk/lib/liblql.so.0 build/debug-lua/lua-5.5.1/src/lua.h
  ln -s liblql.so.0 build/lua-sdk/lib/liblql.so
  printf '#define LQL_VERSION "0.4.1"\n' >build/lua-sdk/include/lql/version.h
  printf '%s\n' "$checkout/build/alternate-sdk/lib/liblql.so.0" >build/debug-lua/lql_lua_runner
  chmod +x build/debug-lua/lql_lua_runner
  if make --no-print-directory release-matrix LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu \
    >"$work/overlap.log" 2>&1; then
    fail 'selected matrix accepted a Lua runner loading a different SDK'
  fi
  grep -Fq 'Lua runner does not load the prepared native SDK' "$work/overlap.log" ||
    fail 'missing mismatched runner prerequisite diagnostic'
  [[ ! -s "$TRACE" && ! -e build/selected ]] || fail 'selected matrix wrote outputs before checking the Lua runner'
  printf '%s\n' "$checkout/build/lua-sdk/lib/liblql.so.0" >build/debug-lua/lql_lua_runner
  rm build/lua-sdk/lib/liblql.so
  for linker_entry in missing wrong; do
    if [[ "$linker_entry" == wrong ]]; then touch build/lua-sdk/lib/liblql.so; fi
    if make --no-print-directory -k release-matrix LQL_DIST_DIR=build/selected \
      LQL_RELEASE_TARGETS=x86_64-linux-gnu >"$work/overlap.log" 2>&1; then
      fail "selected matrix accepted a $linker_entry SDK linker entry"
    fi
    grep -Fq 'Lua SDK linker entry liblql.so must resolve to liblql.so.0' "$work/overlap.log" ||
      fail "missing diagnostic for a $linker_entry SDK linker entry"
    [[ ! -s "$TRACE" && ! -e build/selected ]] || fail 'selected matrix wrote outputs before checking the linker entry'
  done
  rm build/lua-sdk/lib/liblql.so
  ln -s liblql.so.0 build/lua-sdk/lib/liblql.so
  # A real Ninja dependency graph can distinguish fresh and stale inputs even
  # when the SDK, runner and archives all retain the same version.
  mkdir -p include/lql build/release/generated/include/lql
  cp build/lua-sdk/include/lql/lql.h include/lql/lql.h
  cp build/lua-sdk/include/lql/version.h build/release/generated/include/lql/version.h
  cp build/lua-sdk/lib/liblql.so.0 build/native-input
  cp build/debug-lua/lql_lua_runner build/runner-input
  native_toolchain=$checkout/build/native-toolchain
  mkdir -p "$native_toolchain/sysroot/lib"
  touch "$native_toolchain/cc" "$native_toolchain/sysroot/lib/ld-linux-x86-64.so.2"
  cat >"$native_toolchain/readelf" <<'READELF'
#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
sysroot=$root/build/native-toolchain/sysroot
case "$1" in
  -l) printf '    [Requesting program interpreter: %s]\n' "${FIXTURE_RUNNER_INTERPRETER:-$sysroot/lib/ld-linux-x86-64.so.2}" ;;
  -d) printf '(RPATH) Library rpath: [%s/lib:%s/usr/lib:%s/build/lua-sdk/lib]\n' "$sysroot" "$sysroot" "$root" ;;
  *) exit 91 ;;
esac
READELF
  chmod +x "$native_toolchain/cc" "$native_toolchain/readelf"
  for directory in build/release build/debug-lua; do
    printf 'CMAKE_C_COMPILER:FILEPATH=%s/cc\nCMAKE_SYSROOT:PATH=%s/sysroot\n' \
      "$native_toolchain" "$native_toolchain" >"$directory/CMakeCache.txt"
  done
  cat >build/release/build.ninja <<'NINJA'
rule copy
  command = cp $in $out
build liblql.so.0: copy ../native-input
build lql_shared: phony liblql.so.0
NINJA
  cat >build/debug-lua/build.ninja <<'NINJA'
rule copy
  command = cp $in $out && chmod u+x $out
build lql_lua_runner: copy ../runner-input
NINJA
  ninja -C build/release lql_shared
  ninja -C build/debug-lua lql_lua_runner
  for input in build/native-input build/runner-input; do
    cp "$input" "$work/current-input"
    printf 'changed input at the same version\n' >>"$input"
    if make --no-print-directory release-matrix LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu \
      >"$work/overlap.log" 2>&1; then
      fail "selected matrix accepted stale build input $input"
    fi
    grep -Fq 'native Lua prerequisites are stale' "$work/overlap.log" ||
      fail "missing stale Lua input diagnostic for $input"
    [[ ! -s "$TRACE" && ! -e build/selected ]] || fail 'selected matrix staged with stale Lua prerequisites'
    mv "$work/current-input" "$input"
    ninja -C build/release lql_shared
    ninja -C build/debug-lua lql_lua_runner
  done
  for directory in build/release build/debug-lua; do
    cp "$directory/CMakeCache.txt" "$work/current-cache"
    sed -i 's|^CMAKE_C_COMPILER:FILEPATH=.*|CMAKE_C_COMPILER:FILEPATH=/usr/bin/cc|' "$directory/CMakeCache.txt"
    if make --no-print-directory release-matrix LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu \
      >"$work/overlap.log" 2>&1; then
      fail "selected matrix accepted a different compiler in $directory"
    fi
    grep -Fq 'requires the selected Bootlin compiler and sysroot' "$work/overlap.log" ||
      fail "missing compiler identity diagnostic for $directory"
    [[ ! -s "$TRACE" && ! -e build/selected ]] || fail 'selected matrix staged with a different compiler'
    mv "$work/current-cache" "$directory/CMakeCache.txt"
  done
  if FIXTURE_RUNNER_INTERPRETER=/lib64/ld-linux-x86-64.so.2 make --no-print-directory release-matrix \
    LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu >"$work/overlap.log" 2>&1; then
    fail 'selected matrix accepted a runner with a different ELF interpreter'
  fi
  grep -Fq 'wrong interpreter' "$work/overlap.log" || fail 'missing interpreter identity diagnostic'
  [[ ! -s "$TRACE" && ! -e build/selected ]] || fail 'selected matrix staged with a different interpreter'

  for operation in release-matrix cross-build; do
    : >"$TRACE"
    make --no-print-directory "$operation" LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu \
      >"$work/overlap.log" 2>&1 || { cat "$work/overlap.log"; fail "$operation failed with prepared Lua prerequisites"; }
    [[ $(wc -l <"$TRACE") == 1 ]] || fail "$operation refreshed a borrowed prerequisite"
  done
  for directory in build/package-source-rehearsal build/package-lua-rehearsal build/custom-rehearsal; do
    mkdir "$directory"
    (
      cd "$directory"
      artifact=liblql-0.4.1.tar.gz
      if [[ ${directory##*/} == package-lua-rehearsal ]]; then artifact=liblql-lua-0.4.1.tar.gz; fi
      printf 'standalone artifact\n' >"$artifact"
      sha256sum "$artifact" >liblql-0.4.1-CHECKSUMS
    )
    ln -s "${directory##*/}" build/rehearsal-output-alias
    for output in "$directory" build/rehearsal-output-alias; do
      : >"$TRACE"
      if make --no-print-directory release-matrix LQL_RELEASE_TARGETS= LQL_DIST_DIR="$output" \
        >"$work/overlap.log" 2>&1; then
        fail "full matrix accepted a standalone rehearsal output: $output"
      fi
      grep -Eq 'overlaps standalone rehearsal|contains a standalone rehearsal manifest' "$work/overlap.log" ||
        fail 'missing standalone rehearsal diagnostic'
      [[ ! -s "$TRACE" ]] || fail 'matrix started prerequisites before rejecting a standalone rehearsal'
      if LQL_DIST_DIR="$output" sh scripts/package-release.sh x86_64-linux-gnu \
        >"$work/overlap.log" 2>&1; then
        fail "direct release packaging accepted standalone rehearsal output: $output"
      fi
      grep -Eq 'overlaps standalone rehearsal|contains a standalone rehearsal manifest' "$work/overlap.log" ||
        fail 'missing direct release packaging rehearsal diagnostic'
      [[ ! -s "$TRACE" ]] || fail 'direct release packaging started before validating the rehearsal'
      for packager in package_source package_lua; do
        if LQL_DIST_DIR="$output" LQL_PACKAGE_CHECKSUM_MODE=append \
          sh "scripts/$packager.sh" >"$work/overlap.log" 2>&1; then
          fail "$packager appended release artifacts to a standalone rehearsal"
        fi
        grep -Eq 'overlaps standalone rehearsal|contains a standalone rehearsal manifest' "$work/overlap.log" ||
          fail "missing $packager release append diagnostic"
      done
    done
    rm build/rehearsal-output-alias
    (cd "$directory" && sha256sum -c liblql-0.4.1-CHECKSUMS) >/dev/null
    [[ $(find "$directory" -mindepth 1 | wc -l) == 2 ]] || fail 'release append changed the standalone inventory'
  done
  source_output=build/package-source-rehearsal
  for workspace in dist/rehearsal .cache/rehearsal; do
    if LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu LQL_PACKAGE_VERIFY_DIR="$workspace" \
      sh scripts/package_matrix.sh --check-inputs >"$work/overlap.log" 2>&1; then
      fail "matrix preflight accepted workspace $workspace outside build/"
    fi
    grep -Fq 'workspace must be under build/' "$work/overlap.log" || fail 'missing matrix scratch boundary diagnostic'
    if LQL_DIST_DIR="$source_output" LQL_PACKAGE_VERIFY_DIR="$workspace" \
      sh scripts/package_verify.sh source >"$work/overlap.log" 2>&1; then
      fail "direct verification accepted workspace $workspace outside build/"
    fi
    grep -Fq 'workspace must be under build/' "$work/overlap.log" || fail 'missing verification scratch boundary diagnostic'
    [[ ! -e "$workspace" ]] || fail "packaging wrote to $workspace outside build/"
  done
  ln -s package-source-rehearsal build/source-extraction-alias
  for work_path in "$source_output" build/source-extraction-alias; do
    : >"$TRACE"
    for operation in package-source-smoke source-manifest-exactness; do
      if make --no-print-directory -k "$operation" LQL_SOURCE_REHEARSAL_DIR="$source_output" \
        LQL_SOURCE_MANIFEST_EXACTNESS_DIR="$work_path" LQL_PACKAGE_VERIFY_DIR="$work_path" \
        >"$work/overlap.log" 2>&1; then
        fail "$operation accepted overlapping extraction paths"
      fi
      grep -Eq 'scratch overlaps package output|symlinked workspace' "$work/overlap.log" ||
        fail "missing $operation workspace diagnostic"
      [[ ! -s "$TRACE" ]] || fail "$operation staged packages before validating extraction paths"
    done
    if make --no-print-directory -k package-source-smoke source-manifest-exactness \
      LQL_SOURCE_REHEARSAL_DIR="$source_output" LQL_SOURCE_MANIFEST_EXACTNESS_DIR="$work_path" \
      >"$work/overlap.log" 2>&1; then
      fail 'combined source checks accepted an overlapping extraction path'
    fi
    grep -Eq 'scratch overlaps package output|symlinked workspace' "$work/overlap.log" ||
      fail 'missing combined source checks workspace diagnostic'
    [[ ! -s "$TRACE" ]] || fail 'combined source checks staged packages before validating extraction paths'
    if make --no-print-directory -k test-all TEST_ALL_GATES='package-source-smoke source-manifest-exactness' \
      LQL_SOURCE_REHEARSAL_DIR="$source_output" LQL_PACKAGE_VERIFY_DIR="$work_path" \
      >"$work/overlap.log" 2>&1; then
      fail 'test-all source checks accepted an overlapping verification path'
    fi
    grep -Eq 'scratch overlaps package output|symlinked workspace' "$work/overlap.log" ||
      fail 'missing test-all source verification workspace diagnostic'
    [[ ! -s "$TRACE" ]] || fail 'test-all staged packages before validating source verification paths'
    (cd "$source_output" && sha256sum -c liblql-0.4.1-CHECKSUMS) >/dev/null
  done
  for workspace in build/release build/lua-sdk build/debug-lua; do
    : >"$TRACE"
    ln -s "${workspace#build/}" build/borrowed-lua
    for output in "$workspace" build/borrowed-lua "$workspace/rehearsal" build/borrowed-lua/rehearsal; do
      if make --no-print-directory release-matrix LQL_RELEASE_TARGETS=x86_64-linux-gnu \
        LQL_DIST_DIR="$output" >"$work/overlap.log" 2>&1; then
        fail 'matrix accepted output in a borrowed Lua workspace'
      fi
      grep -Fq "path overlaps a native SDK or Lua workspace ($checkout/$workspace)" "$work/overlap.log" ||
        fail 'missing borrowed SDK or Lua output diagnostic'
      [[ ! -s "$TRACE" && ! -e "$workspace/rehearsal" ]] || fail 'matrix touched a borrowed workspace'
    done
    rm build/borrowed-lua
    for setting in LQL_SOURCE_PACKAGE_BUILD_DIR LQL_LUA_PACKAGE_BUILD_DIR LQL_PACKAGE_VERIFY_DIR; do
      if env "$setting=$workspace/rehearsal" LQL_RELEASE_TARGETS=x86_64-linux-gnu LQL_DIST_DIR=build/selected \
        sh scripts/package_matrix.sh --check-inputs >"$work/overlap.log" 2>&1; then
        fail "matrix accepted a borrowed Lua workspace through $setting"
      fi
      grep -Fq "path overlaps a native SDK or Lua workspace ($checkout/$workspace)" "$work/overlap.log" ||
        fail "missing borrowed SDK or Lua workspace diagnostic for $setting"
      [[ ! -s "$TRACE" && ! -e "$workspace/rehearsal" ]] || fail 'preflight touched a borrowed workspace'
    done
    if LQL_DIST_DIR="$source_output" LQL_PACKAGE_VERIFY_DIR="$workspace/rehearsal" \
      sh scripts/package_verify.sh source >"$work/overlap.log" 2>&1; then
      fail 'direct verification accepted a borrowed workspace'
    fi
    grep -Fq "path overlaps a native SDK or Lua workspace ($checkout/$workspace)" "$work/overlap.log" ||
      fail 'missing direct verification workspace diagnostic'
    [[ ! -e "$workspace/rehearsal" ]] || fail 'verification touched a borrowed workspace'
  done
  for output in build/package-source build/package-lua build/package-verify; do
    : >"$TRACE"
    if make --no-print-directory release-matrix LQL_RELEASE_TARGETS=x86_64-linux-gnu \
      LQL_DIST_DIR="$output" >"$work/overlap.log" 2>&1; then
      fail "matrix accepted output in a staging workspace: $output"
    fi
    grep -Fq 'scratch overlaps package output' "$work/overlap.log" || fail 'missing matrix overlap diagnostic'
    [[ ! -s "$TRACE" && ! -e "$output" ]] || fail 'matrix touched output before rejecting overlap'
  done
  for setting in LQL_SOURCE_PACKAGE_BUILD_DIR LQL_LUA_PACKAGE_BUILD_DIR LQL_PACKAGE_VERIFY_DIR; do
    if env "$setting=build/selected" LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu \
      sh scripts/package_matrix.sh --check-inputs >"$work/overlap.log" 2>&1; then
      fail "matrix accepted output overlapping $setting"
    fi
    grep -Fq 'scratch overlaps package output' "$work/overlap.log" || fail 'missing matrix override diagnostic'
  done
  printf 'preserve this file\n' >build/blocked-workspace
  for operation in release-matrix cross-build release-pipeline prerelease; do
    for path in build/blocked-workspace build/blocked-workspace/subdir; do
      : >"$TRACE"
      if make --no-print-directory -k "$operation" LQL_RELEASE_TARGETS= LQL_DIST_DIR=build/selected \
        LQL_PACKAGE_VERIFY_DIR="$path" >"$work/overlap.log" 2>&1; then
        fail "$operation accepted a verification path blocked by a file"
      fi
      grep -Fq 'expected a directory' "$work/overlap.log" || fail 'missing blocked workspace diagnostic'
      [[ ! -s "$TRACE" && ! -e build/selected ]] || fail "$operation started before validating verification path"
    done
  done
  grep -Fxq 'preserve this file' build/blocked-workspace || fail 'matrix replaced the blocking file'
  readonly_output=build/readonly-artifacts
  mkdir "$readonly_output"
  (
    cd "$readonly_output"
    archive=liblql-0.4.1-x86_64-linux-gnu.tar.gz
    printf 'existing artifact\n' >"$archive"
    sha256sum "$archive" >liblql-0.4.1-CHECKSUMS
  )
  chmod 500 "$readonly_output"
  if [[ ! -w "$readonly_output" ]]; then
    for path in "$readonly_output" "$readonly_output/subdir"; do
      : >"$TRACE"
      if make --no-print-directory prerelease LQL_RELEASE_TARGETS= LQL_DIST_DIR="$path" \
        >"$work/overlap.log" 2>&1; then
        fail "prerelease accepted an unwritable artifact destination: $path"
      fi
      grep -Fq 'need a writable, searchable directory' "$work/overlap.log" ||
        fail 'missing unwritable artifact destination diagnostic'
      [[ ! -s "$TRACE" && ! -e "$readonly_output/subdir" ]] ||
        fail 'prerelease started before validating its artifact destination'
    done
    LQL_DIST_DIR="$readonly_output" sh scripts/package_verify.sh checksums
  fi
  chmod 700 "$readonly_output"
  for product in SOURCE LUA; do
    if env LQL_DIST_DIR=build/selected "LQL_${product}_PACKAGE_BUILD_DIR=build/selected" \
      sh "scripts/package_${product,,}.sh" >"$work/overlap.log" 2>&1; then
      fail "accepted $product package scratch in dist"
    fi
    grep -Fq 'scratch overlaps package output' "$work/overlap.log" ||
      fail "missing $product package scratch diagnostic"
    if LQL_DIST_DIR=dist sh "scripts/package_${product,,}.sh" >"$work/overlap.log" 2>&1; then
      fail "standalone $product packaging accepted release dist"
    fi
    grep -Fq 'standalone source packaging requires LQL_DIST_DIR under build/' "$work/overlap.log" ||
      fail "missing $product rehearsal diagnostic"
    mkdir -p build/foreign-output
    cp "dist/$sdk" "build/foreign-output/$sdk"
    if LQL_DIST_DIR=build/foreign-output sh "scripts/package_${product,,}.sh" >"$work/overlap.log" 2>&1; then
      fail "standalone $product packaging accepted another product's output"
    fi
    grep -Fq 'rehearsal: output contains an artifact outside its inventory' "$work/overlap.log" ||
      fail "missing $product output ownership diagnostic"
    cmp "dist/$sdk" "build/foreign-output/$sdk" || fail 'rehearsal changed an unowned archive'
    case "$product" in
      SOURCE) retained_archive=liblql-0.4.0.tar.gz ;;
      LUA) retained_archive=liblql-lua-0.4.0.tar.gz ;;
    esac
    output=build/unlisted-${product,,}
    mkdir "$output"
    printf 'retained standalone archive\n' >"$output/$retained_archive"
    if LQL_DIST_DIR="$output" sh "scripts/package_${product,,}.sh" >"$work/overlap.log" 2>&1; then
      fail "standalone $product packaging accepted an unlisted archive of the same product"
    fi
    grep -Fq 'rehearsal: output contains an artifact outside its inventory' "$work/overlap.log" ||
      fail "missing $product unlisted archive diagnostic"
    grep -Fxq 'retained standalone archive' "$output/$retained_archive" || fail 'rehearsal changed a retained archive'
    [[ $(find "$output" -mindepth 1 | wc -l) == 1 ]] || fail 'rehearsal staged over an unowned archive'
  done
  if sh scripts/print_release_uploads.sh --complete >"$work/overlap.log" 2>&1; then
    fail 'partial inventory accepted for release upload'
  fi
  grep -Fq 'expected the complete release artifact set' "$work/overlap.log" ||
    fail 'missing diagnostic for partial upload inventory'
  (cd dist && sha256sum -c liblql-0.4.1-CHECKSUMS) >/dev/null
  mkdir -p build/rehearsal/verify/previous-release
  cp "dist/$sdk" dist/liblql-0.4.1-CHECKSUMS build/rehearsal/verify/previous-release/
  if sh scripts/package_verify.sh binary >"$work/overlap.log" 2>&1; then
    fail 'verified a rehearsal over previous release output'
  fi
  grep -Fq 'workspace contains a package manifest' "$work/overlap.log" ||
    fail 'missing binary workspace manifest diagnostic'
  (cd build/rehearsal/verify/previous-release && sha256sum -c liblql-0.4.1-CHECKSUMS) >/dev/null
  LQL_PACKAGE_VERIFY_DIR=build/rehearsal sh scripts/package_verify.sh checksums
  literal_output="$checkout/build/package#candidate&one"
  mkdir "$literal_output"
  cp "dist/$sdk" dist/liblql-0.4.1-CHECKSUMS "$literal_output/"
  LQL_DIST_DIR="$literal_output" sh scripts/package_verify.sh checksums
  mv "$literal_output" build/liblql-rehearsal.tar.gz
  LQL_DIST_DIR=build/liblql-rehearsal.tar.gz sh scripts/package_verify.sh checksums
  mkdir build/other-workspace
  printf 'preserve this workspace\n' >build/other-workspace/keep
  ln -s other-workspace build/verification-link
  for verification_workspace in build/verification-link build/verification-link/nested; do
    if LQL_PACKAGE_VERIFY_DIR="$verification_workspace" sh scripts/package_verify.sh all \
      >"$work/overlap.log" 2>&1; then
      fail "verified packages through a workspace alias: $verification_workspace"
    fi
    grep -Fq 'symlinked workspace' "$work/overlap.log" || fail 'missing symlink diagnostic'
  done
  grep -Fx 'preserve this workspace' build/other-workspace/keep >/dev/null
  [[ ! -e build/other-workspace/nested ]] || fail 'verified from a redirected parent directory'
  for verification_workspace in build/rehearsal build/rehearsal-link build dist; do
    if LQL_PACKAGE_VERIFY_DIR="$verification_workspace" sh scripts/package_verify.sh all \
      >"$work/overlap.log" 2>&1; then
      fail "verified packages with an overlapping workspace: $verification_workspace"
    fi
    grep -Fq 'workspace overlaps package output' "$work/overlap.log" || fail 'missing workspace diagnostic'
  done
  if LQL_PACKAGE_VERIFY_DIR=build/rehearsal LQL_BINARY_PACKAGE_DIR=build/another \
    sh scripts/package_verify.sh all >"$work/overlap.log" 2>&1; then
    fail 'verified packages over a previous rehearsal'
  fi
  grep -Fq 'workspace contains a package manifest' "$work/overlap.log" || fail 'missing workspace manifest diagnostic'
  (cd build/rehearsal && sha256sum -c "${checksums##*/}") >/dev/null
  mkdir build/previous
  mv build/rehearsal build/previous/
  if LQL_PACKAGE_VERIFY_DIR=build/previous LQL_BINARY_PACKAGE_DIR=build/another \
    sh scripts/package_verify.sh all >"$work/overlap.log" 2>&1; then
    fail 'verified packages over a previous nested rehearsal'
  fi
  grep -Fq 'workspace contains a package manifest' "$work/overlap.log" || fail 'missing nested manifest diagnostic'
  (cd build/previous/rehearsal && sha256sum -c "${checksums##*/}") >/dev/null
  if LQL_PACKAGE_VERIFY_DIR=build/previous LQL_BINARY_PACKAGE_DIR=build/another \
    LQL_DIST_DIR=build/selected LQL_RELEASE_TARGETS=x86_64-linux-gnu \
    sh scripts/package_matrix.sh --check-inputs >"$work/overlap.log" 2>&1; then
    fail 'matrix preflight accepted a previous inventory in its verification workspace'
  fi
  grep -Fq 'workspace contains a package manifest' "$work/overlap.log" || fail 'missing matrix workspace diagnostic'

  # A Linux-only matrix has the same filenames as a release prepared without
  # Darwin. Its location determines whether it can be listed for upload.
  linux_inventory=build/linux-matrix
  manifest=liblql-0.4.1-CHECKSUMS
  linux_artifacts=(liblql-0.4.1.tar.gz liblql-lua-0.4.1.tar.gz
    liblql-0.4.1-1.rockspec liblql-0.4.1-1.src.rock)
  for target in $lql_linux_release_targets; do
    linux_artifacts+=("liblql-0.4.1-$target.tar.gz" "clql-0.4.1-$target.tar.gz")
  done
  mkdir "$linux_inventory"
  (
    cd "$linux_inventory"
    for artifact in "${linux_artifacts[@]}"; do printf '%s\n' "$artifact" >"$artifact"; done
    sha256sum "${linux_artifacts[@]}" >"$manifest"
  )
  ln -s linux-matrix build/linux-matrix-alias
  for output in "$linux_inventory" build/linux-matrix-alias; do
    if make --no-print-directory release-upload-list LQL_DIST_DIR="$output" >"$work/upload.log" 2>&1; then
      fail "accepted rehearsal for release upload: $output"
    fi
    grep -Fq 'requires the release inventory in dist/' "$work/upload.log" ||
      fail 'missing release output diagnostic'
    : >"$TRACE"
    if make --no-print-directory release-matrix LQL_RELEASE_TARGETS=x86_64-linux-gnu \
      LQL_DIST_DIR="$output" >"$work/overlap.log" 2>&1; then
      fail "selected matrix accepted a complete inventory: $output"
    fi
    grep -Fq 'output contains an artifact outside its inventory' "$work/overlap.log" ||
      fail 'missing complete inventory diagnostic'
    [[ ! -s "$TRACE" ]] || fail 'selected matrix started producers before rejecting its output'
  done
  (cd "$linux_inventory" && sha256sum -c "$manifest") >/dev/null
  LQL_DIST_DIR="$linux_inventory" sh scripts/print_release_uploads.sh --verify-inventory >"$work/inventory"
  [[ $(wc -l <"$work/inventory") == 17 ]] || fail 'rehearsal verification lost its inventory'
  cp "$linux_inventory/"* dist/
  mkdir -p "$work/foreign-root/dist"
  cp "$linux_inventory/"* "$work/foreign-root/dist/"
  if make --no-print-directory release-upload-list LQL_DIST_DIR=dist >"$work/upload.log" 2>&1; then
    fail 'listed a Linux-only release with the Darwin toolchain ready'
  fi
  grep -Fq 'expected the complete release artifact set' "$work/upload.log" || fail 'missing Darwin inventory diagnostic'
  if ERROR_TOOLCHAIN=arm64-apple-darwin make --no-print-directory release-upload-list LQL_DIST_DIR=dist \
    >"$work/upload-error.log" 2>&1; then
    fail 'listed a Linux-only release after Darwin discovery failed'
  fi
  grep -Fq 'toolchain discovery failed for arm64-apple-darwin' "$work/upload-error.log" ||
    fail 'missing Darwin discovery error'
  if ERROR_TOOLCHAIN=arm64-apple-darwin LQL_RELEASE_TARGETS= \
    sh scripts/package_matrix.sh --check-inputs >"$work/matrix-error.log" 2>&1; then
    fail 'the full matrix accepted a Darwin discovery failure'
  fi
  grep -Fq 'toolchain discovery failed for arm64-apple-darwin' "$work/matrix-error.log" ||
    fail 'missing matrix Darwin discovery error'
  MISSING_TOOLCHAIN=arm64-apple-darwin CDPATH="$work/foreign-root" \
    make --no-print-directory release-upload-list LQL_DIST_DIR=dist >"$work/upload-list"
  [[ $(wc -l <"$work/upload-list") == 17 ]] || fail 'complete release upload list lost artifacts'
  [[ -z $(grep -v '^dist/' "$work/upload-list") ]] || fail 'release upload listed paths outside dist'
  printf 'locally corrupted archive\n' >"dist/$sdk"
  if CDPATH="$work/foreign-root" make --no-print-directory release-upload-list LQL_DIST_DIR=dist \
    >"$work/upload.log" 2>&1; then
    fail 'release upload verified the foreign copy instead of the local archive'
  fi
  grep -Fq "$sdk: FAILED" "$work/upload.log" || fail 'missing local release checksum failure'
  cp "$linux_inventory/$sdk" "dist/$sdk"
  sed -i '1s/^[^ ]*/invalid/' "dist/$manifest"
  if make --no-print-directory release-upload-list LQL_DIST_DIR=dist >"$work/upload.log" 2>&1; then
    fail 'listed a release manifest with a malformed checksum record'
  fi
  grep -Fq 'improperly formatted' "$work/upload.log" || fail 'missing malformed release checksum diagnostic'
  printf 'other bytes\n' >"dist/$sdk notes"
  (
    cd dist
    awk -v artifact="$sdk" '$2 != artifact' "../$linux_inventory/$manifest" >"$manifest"
    sha256sum "$sdk notes" >>"$manifest"
    sha256sum --strict --quiet -c "$manifest"
  )
  if MISSING_TOOLCHAIN=arm64-apple-darwin make --no-print-directory release-upload-list LQL_DIST_DIR=dist \
    >"$work/upload.log" 2>&1; then
    fail 'upload selected a different filename than the checksum verifier'
  fi
  grep -Fq 'improperly formatted' "$work/upload.log" || fail 'missing ambiguous checksum filename diagnostic'
  rm "dist/$sdk notes"
  cp "$linux_inventory/$manifest" "dist/$manifest"
  : >dist/liblql-0.4.0.tar.gz
  if make --no-print-directory release-upload-list LQL_DIST_DIR=dist >"$work/upload.log" 2>&1; then
    fail 'listed a release with unlisted artifacts'
  fi
  grep -Fq 'checksum manifest does not match release artifacts' "$work/upload.log" ||
    fail 'missing stale release artifact diagnostic'
  rm dist/liblql-0.4.0.tar.gz
  (
    cd dist
    : >liblql-0.4.1-arm64-apple-darwin.tar.gz
    : >clql-0.4.1-arm64-apple-darwin.tar.gz
    sha256sum liblql-0.4.1-arm64-apple-darwin.tar.gz clql-0.4.1-arm64-apple-darwin.tar.gz >>"$manifest"
  )
  make --no-print-directory release-upload-list LQL_DIST_DIR=dist >"$work/upload-list"
  [[ $(wc -l <"$work/upload-list") == 19 ]] || fail 'complete Darwin release lost artifacts'
  MISSING_TOOLCHAIN=arm64-apple-darwin make --no-print-directory release-upload-list LQL_DIST_DIR=dist >"$work/upload-offline"
  cmp "$work/upload-list" "$work/upload-offline" || fail 'a verified Darwin set changed when the toolchain became unavailable'
  rm dist/liblql-0.4.1-arm64-apple-darwin.tar.gz dist/clql-0.4.1-arm64-apple-darwin.tar.gz
  cp "$linux_inventory/$manifest" "dist/$manifest"

  mv "$linux_inventory/$manifest" "$linux_inventory/liblql-0.4.1-SELECTED-SHA256"
  mkdir build/incomplete-selection
  (
    cd build/incomplete-selection
    cp "../linux-matrix/clql-0.4.1-x86_64-linux-gnu.tar.gz" .
    sha256sum clql-0.4.1-x86_64-linux-gnu.tar.gz >liblql-0.4.1-SELECTED-SHA256
  )
  if LQL_DIST_DIR=build/incomplete-selection sh scripts/package_verify.sh selected x86_64-linux-gnu \
    >"$work/overlap.log" 2>&1; then
    fail 'verified an incomplete selected matrix'
  fi
  grep -Fq 'manifest must cover the requested matrix targets and source artifacts' "$work/overlap.log" ||
    fail 'missing incomplete matrix diagnostic'
  : >"$TRACE"
  : >"$TRACE.toolchains"
  if MISSING_TOOLCHAIN=armhf-linux-musl LQL_DIST_DIR=build/linux-matrix-alias \
    LQL_RELEASE_TARGETS="$lql_linux_release_targets" sh scripts/package_matrix.sh \
    >"$work/overlap.log" 2>&1; then
    fail 'selected matrix accepted a missing final Linux toolchain'
  fi
  grep -Fq 'prepare the toolchain for armhf-linux-musl' "$work/overlap.log" ||
    fail 'missing selected toolchain preparation diagnostic'
  [[ ! -s "$TRACE" ]] || fail 'selected matrix started before discovering all toolchains'
  [[ $(grep -c '^discover ' "$TRACE.toolchains") == 6 ]] || fail 'selected toolchain discovery omitted targets'
  (cd "$linux_inventory" && sha256sum -c liblql-0.4.1-SELECTED-SHA256) >/dev/null
  if MISSING_TOOLCHAIN=x86_64-linux-gnu LQL_DIST_DIR=build/selected \
    LQL_RELEASE_TARGETS=x86_64-linux-musl sh scripts/package_matrix.sh --check-inputs \
    >"$work/overlap.log" 2>&1; then
    fail 'selected matrix accepted a missing native verification toolchain'
  fi
  grep -Fq 'prepare the toolchain for x86_64-linux-gnu' "$work/overlap.log" ||
    fail 'missing native verification toolchain diagnostic'
  if grep -qv '^discover ' "$TRACE.toolchains"; then fail 'selected matrix provisioned a toolchain'; fi
  LQL_DIST_DIR=build/linux-matrix-alias LQL_RELEASE_TARGETS="$lql_linux_release_targets" \
    sh scripts/package_matrix.sh --check-inputs || fail 'Linux-only matrix could not refresh its inventory'
  if LQL_DIST_DIR="$linux_inventory" sh scripts/package_matrix.sh --check-inputs >"$work/overlap.log" 2>&1; then
    fail 'full release matrix accepted an existing selected inventory'
  fi
  grep -Fq 'release output contains a rehearsal manifest' "$work/overlap.log" || fail 'missing matrix scope diagnostic'
  mkdir build/invalid-manifest
  : >build/invalid-manifest/liblql-unknown-SELECTED-SHA256
  if LQL_DIST_DIR=build/invalid-manifest LQL_RELEASE_TARGETS=x86_64-linux-gnu \
    sh scripts/package_matrix.sh --check-inputs >"$work/overlap.log" 2>&1; then
    fail 'selected matrix accepted a manifest without a release version'
  fi
  grep -Fq 'invalid manifest version' "$work/overlap.log" || fail 'missing invalid manifest version diagnostic'
)

# Keep every heap scenario, the reused pass, and the eight-repeat sentinel.
mkdir -p "$checkout/build/direct-probe"
for fixture in status-100k large-4x25m project-mutate-status-100k realworld-100k large-100m; do
  : >"$checkout/build/direct-probe/$fixture.ndjson"
done
cp "$work/step" "$checkout/scripts/ensure_direct_parity_fixtures.sh"
cp "$root/scripts/check_direct_live_heap.sh" "$checkout/scripts/"
cp "$work/step" "$checkout/bin/bench"
chmod +x "$checkout/bin/bench"
cat >"$checkout/bin/valgrind" <<'MASSIF'
#!/bin/sh
printf 'massif %s %s\n' "$LQL_BENCH_SAMPLES" "$*" >>"$TRACE"
for arg; do
  case "$arg" in
    --massif-out-file=*) printf 'mem_heap_B=%s\n' "${MASSIF_PEAK:-4096}" >"${arg#*=}" ;;
  esac
done
MASSIF
chmod +x "$checkout/bin/valgrind"
export LQL_DIRECT_BENCH_PATH=$checkout/bin/bench
: >"$TRACE"
(cd "$checkout" && sh scripts/check_direct_live_heap.sh) >"$work/heap.log" 2>&1 || {
  cat "$work/heap.log"; fail 'heap inventory failed';
}
[[ $(count massif) == 24 ]] || fail 'heap cases omitted'
[[ $(awk '$1 == "massif" && $2 == 1 { n++ } END { print n+0 }' "$TRACE") == 23 ]] || fail 'ordinary heap sample policy changed'
[[ $(awk '$1 == "massif" && $2 == 8 { n++ } END { print n+0 }' "$TRACE") == 1 ]] || fail 'retention sentinel omitted'
[[ $(grep -c -- '--submode steady_state' "$TRACE") == 24 ]] || fail 'cold/reused heap coverage omitted'
: >"$TRACE"
if (cd "$checkout" && MASSIF_PEAK=262145 sh scripts/check_direct_live_heap.sh) >"$work/heap-fail.log" 2>&1; then
  fail 'accepted peak above 256 KiB'
fi
grep -F 'direct live heap exceeded' "$work/heap-fail.log" >/dev/null || fail 'heap failure was not actionable'
[[ $(count massif) == 1 ]] || fail 'heap gate continued after failure'
printf 'feedback contract: prerequisite reuse, serial stages, failure stops and all 24 heap cases passed\n'
