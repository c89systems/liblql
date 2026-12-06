#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

case "${1:-}" in
  '') check_only=0 ;;
  --check-inputs) check_only=1 ;;
  *) printf 'package matrix: unknown option: %s\n' "$1" >&2; exit 1 ;;
esac
project=liblql
. scripts/package_output.sh
lql_package_output release
linux_targets=$lql_linux_release_targets
targets=${LQL_RELEASE_TARGETS:-$linux_targets}
darwin=$lql_darwin_release_target

if [ -n "${LQL_RELEASE_TARGETS:-}" ]; then
  case "$release_dir" in
    "$root/build/"*) ;;
    *) printf '%s\n' 'package matrix: selected targets need a dedicated LQL_DIST_DIR under build/' >&2; exit 1 ;;
  esac
  # Use the same physical directory for inventory checks and every producer.
  export LQL_DIST_DIR="$release_dir"
  for manifest in "$LQL_DIST_DIR"/liblql-*-CHECKSUMS; do
    [ -f "$manifest" ] || continue
    if lql_release_manifest_is_complete "$manifest"; then
      printf '%s\n' 'package matrix: selected targets cannot replace a complete release inventory' >&2
      exit 1
    fi
  done
fi
set -f
set -- $targets
set +f
[ "$#" -gt 0 ] || { printf '%s\n' 'package matrix: no targets selected' >&2; exit 1; }
seen=' '
for target do
  case " $linux_targets $darwin " in
    *" $target "*) ;;
    *) printf 'package matrix: unknown target: %s\n' "$target" >&2; exit 1 ;;
  esac
  case "$seen" in
    *" $target "*) printf 'package matrix: repeated target: %s\n' "$target" >&2; exit 1 ;;
  esac
  seen="$seen$target "
done

case "$seen" in
  *" $darwin "*)
    scripts/cpkt-toolchains.sh discover "$darwin" | grep -q '^status=ready$' || {
      printf '%s\n' 'package matrix: prepare the selected Darwin toolchain first' >&2
      exit 1
    }
    ;;
  *)
    if [ -z "${LQL_RELEASE_TARGETS:-}" ]; then
      if scripts/cpkt-toolchains.sh discover "$darwin" | grep -q '^status=ready$'; then
        set -- "$@" "$darwin"
      else
        printf 'package matrix: skipping arm64-apple-darwin; osxcross is not ready\n'
      fi
    fi
    ;;
esac
[ "$check_only" != 1 ] || exit 0

mode=reset
for target do
  printf 'package matrix: building %s\n' "$target"
  LQL_PACKAGE_CHECKSUM_MODE=$mode sh scripts/package.sh "$target" release sdk-and-cli
  mode=append
done

LQL_PACKAGE_CHECKSUM_MODE=append sh scripts/package_source.sh
LQL_PACKAGE_CHECKSUM_MODE=append sh scripts/package_lua.sh

sh scripts/package-verify.sh all
