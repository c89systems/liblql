#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

operation=${1:-}
case "$operation" in
  ''|--check-inputs|--inputs-checked) ;;
  *) printf 'package matrix: unknown option: %s\n' "$operation" >&2; exit 1 ;;
esac
. scripts/package_output.sh
scope=release
if [ -n "${LQL_RELEASE_TARGETS:-}" ]; then
  scope=selected
  if [ -z "${LQL_DIST_DIR:-}" ]; then
    printf 'package matrix: selected targets need a dedicated LQL_DIST_DIR under build/\n' >&2
    exit 1
  fi
else
  LQL_DIST_DIR=${LQL_DIST_DIR:-build/prerelease}
fi
lql_package_output "$scope" writable
lql_check_release_package_output
# Resolve output and validate the staging inputs before starting any producer.
export LQL_DIST_DIR="$release_dir"
lql_check_package_workspace "$package_stage"
lql_check_package_staging "$lql_source_stage" "$lql_lua_stage"
lql_check_package_verification_workspace
version=$(sh scripts/print_release_version.sh)
linux_targets=$lql_linux_release_targets
targets=${LQL_RELEASE_TARGETS:-$linux_targets}
darwin=$lql_darwin_release_target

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

require_toolchain() {
  status=$(lql_package_toolchain_status "$1") || return 1
  [ "$status" = ready ] || {
    printf 'package matrix: prepare the toolchain for %s with scripts/cpkt-toolchains.sh ensure %s\n' \
      "$1" "$1" >&2
    return 1
  }
}

if [ "$scope" = selected ]; then
  lql_check_lua_package_prerequisites "$root" "$version"
  lql_check_selected_lua_freshness "$root"
  for target do
    # Lua and source reconstruction always check the native toolchain above.
    if [ "$target" != x86_64-linux-gnu ]; then
      require_toolchain "$target"
    fi
  done
else
  darwin_status=$(lql_package_toolchain_status "$darwin")
  if [ "$darwin_status" = ready ]; then
    set -- "$@" "$darwin"
  else
    printf 'package matrix: skipping arm64-apple-darwin; osxcross is not ready\n'
  fi
fi
for target do
  lql_check_package_scratch "build/$target-release"
  # Make's release-matrix-inputs prerequisite already ran the smoke check.
  if [ "$target" = "$darwin" ] && [ "$operation" != --inputs-checked ]; then
    scratch=$root/build/tmp
    sh scripts/check_owned_path.sh --no-symlinks "$scratch"
    mkdir -p "$scratch"
    scripts/cpkt-toolchains.sh smoke "$darwin" "$scratch"
  fi
done
[ "$operation" != --check-inputs ] || exit 0

export LQL_VERSION_OVERRIDE="$version"
mode=reset
for target do
  printf 'package matrix: building %s\n' "$target"
  LQL_PACKAGE_CHECKSUM_MODE=$mode sh scripts/package.sh "$target" "$scope"
  mode=append
done

LQL_PACKAGE_CHECKSUM_MODE=append sh scripts/package_source.sh "$scope"
LQL_PACKAGE_CHECKSUM_MODE=append sh scripts/package_lua.sh "$scope"

if [ "$scope" = selected ]; then
  sh scripts/package-verify.sh selected "$@"
else
  sh scripts/package-verify.sh all "$@"
fi
