#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
target=${1:-x86_64-linux-gnu}
prefix=${LQL_INSTALL_PREFIX:-build/lua-sdk}
work=${LQL_INSTALL_CONSUMER_DIR:-build/install-consumer}
prefix_abs=$(CDPATH= cd -- "$prefix" && pwd -P)

version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$prefix_abs/include/lql/version.h")
expected_version=${2-$version}
if [ "$version" != "$expected_version" ]; then
  printf 'install-tree check: SDK %s reports version %s, expected %s\n' \
    "$prefix_abs" "$version" "$expected_version" >&2
  exit 1
fi
sh "$root/scripts/check_owned_path.sh" --no-symlinks "$work"
mkdir -p "$work"
work=$(mktemp -d "$work/run.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$work"' EXIT

# Inherited flags can strip symbols or redirect linkage to another SDK.
unset CFLAGS LDFLAGS
cmake -S "$root/tests/installed-sdk" -B "$work" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" \
  -DLQL_TARGET_ID="$target" -DSDK_PREFIX="$prefix_abs" -DSDK_VERSION="$expected_version"
cmake --build "$work"

tools=$("$root/scripts/discover_target_tools.sh" "$work" "$target")
nm_tool=$(printf '%s\n' "$tools" | sed -n 's/^NM=//p')
case "$target" in
  *-linux-*)
    inspector=$(printf '%s\n' "$tools" | sed -n 's/^READELF=//p')
    inspect_flag=-d
    shared_dependency='\(NEEDED\)[[:space:]]+Shared library: \[liblql\.so\.0\][[:space:]]*$'
    api_symbol=lql_new
    ;;
  arm64-apple-darwin)
    inspector=$(printf '%s\n' "$tools" | sed -n 's/^OTOOL=//p')
    inspect_flag=-L
    shared_dependency='^[[:space:]]+@rpath/liblql\.0\.dylib[[:space:]]'
    api_symbol=_lql_new
    ;;
esac
set -- cmake_shared pkgconfig_shared
if [ -f "$prefix_abs/lib/liblql.a" ]; then
  set -- "$@" cmake_static pkgconfig_static
fi
for consumer do
  dependencies=$(LC_ALL=C "$inspector" "$inspect_flag" "$work/$consumer")
  expected=${consumer##*_}
  actual=static
  if printf '%s\n' "$dependencies" | grep -Eq "$shared_dependency"; then
    actual=shared
  fi
  if [ "$actual" != "$expected" ]; then
    printf 'install-tree check: %s on %s expected %s liblql linkage, found %s\n' \
      "$consumer" "$target" "$expected" "$actual" >&2
    exit 1
  fi
  if [ "$expected" = static ]; then
    symbols=$(LC_ALL=C "$nm_tool" -g "$work/$consumer")
    if ! printf '%s\n' "$symbols" | awk -v symbol="$api_symbol" '
      $2 == "T" && $3 == symbol { found = 1 }
      END { exit !found }'; then
      printf 'install-tree check: %s on %s does not define lql_new\n' "$consumer" "$target" >&2
      exit 1
    fi
  fi
done

case "$target" in
  *-linux-*)
    ctest --test-dir "$work" --stop-on-failure --output-on-failure --no-tests=error
    printf 'install-tree check: CMake and pkg-config consumers ran on %s\n' "$target"
    ;;
  arm64-apple-darwin)
    printf 'install-tree check: CMake and pkg-config consumers linked for %s (execution deferred)\n' "$target"
    ;;
esac
