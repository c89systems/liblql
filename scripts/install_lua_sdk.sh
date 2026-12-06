#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
sh "$root/scripts/check_owned_path.sh" --no-symlinks "$1" "$2"
build_dir=$(realpath -m -- "$1")
prefix=$(realpath -m -- "$2")
. "$root/scripts/package_output.sh"
lql_check_package_directory "$prefix"
if lql_paths_overlap "$build_dir" "$prefix"; then
  printf 'Lua SDK: output overlaps its build directory: %s\n' "$prefix" >&2
  exit 1
fi
case "$prefix" in
  "$root/build/tmp") printf 'Lua SDK: output must be separate from the shared temporary directory: %s\n' "$prefix" >&2; exit 1 ;;
  "$root/build/"*|"$root/.cache/"*) ;;
  *) printf 'Lua SDK: expected a dedicated prefix under build/ or .cache/: %s\n' "$prefix" >&2; exit 1 ;;
esac

inventory=.liblql-sdk-files
if [ -d "$prefix" ]; then
  first_entry=$(find "$prefix" -mindepth 1 -maxdepth 1 -print -quit)
  if [ -n "$first_entry" ] && { [ ! -f "$prefix/$inventory" ] || [ -L "$prefix/$inventory" ]; }; then
    printf 'Lua SDK: no ownership inventory in %s. Restage into an empty prefix.\n' "$prefix" >&2
    exit 1
  fi
  blocked=$(find "$prefix" -type d \( ! -writable -o ! -executable \) -print -quit)
  if [ -n "$blocked" ]; then
    printf 'Lua SDK: cannot retire the installation directory: %s\n' "$blocked" >&2
    exit 1
  fi
fi

if [ ! -f "$build_dir/check-sdk-stage.cmake" ] || [ ! -f "$build_dir/sdk-stage-libdir.txt" ] ||
   [ ! -f "$build_dir/sdk-stage-readelf.txt" ]; then
  printf 'Lua SDK: configure the SDK producer before staging: %s\n' "$build_dir" >&2
  exit 1
fi
cmake -P "$build_dir/check-sdk-stage.cmake"
libdir=$(cat "$build_dir/sdk-stage-libdir.txt")
readelf=$(cat "$build_dir/sdk-stage-readelf.txt")

# Keep the staged tree and rollback copy on the prefix's filesystem.
parent=$(dirname -- "$prefix")
lql_check_package_directory "$parent" writable
mkdir -p "$parent"
stage=$(mktemp -d "$parent/.lua-sdk-install.XXXXXXXX")
cleanup() {
  status=$?
  trap - EXIT
  trap '' HUP INT TERM
  if [ -d "$stage/previous" ] && [ ! -e "$prefix" ]; then
    mv -T -- "$stage/previous" "$prefix" || {
      printf 'Lua SDK: rollback failed. Previous SDK retained in %s/previous\n' "$stage" >&2
      exit 1
    }
  fi
  if ! sh "$root/scripts/remove_path.sh" "$stage"; then
    if [ "$status" -eq 0 ]; then
      printf 'Lua SDK: installed SDK %s at %s. Staging cleanup failed at %s\n' "$version" "$prefix" "$stage" >&2
    else
      printf 'Lua SDK: failed to remove staging workspace: %s\n' "$stage" >&2
    fi
  fi
  exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
if [ -d "$prefix" ] && [ "$(stat -c %d -- "$prefix")" != "$(stat -c %d -- "$stage")" ]; then
  printf 'Lua SDK: prefix must be on the same filesystem as its parent: %s\n' "$prefix" >&2
  exit 1
fi

list_sdk_entries() {
  find "$1" -mindepth 1 -printf '%y %P\0' >"$stage/entries" || return
  LC_ALL=C sort -z "$stage/entries"
}

# An SDK owns its installation prefix. Reject paths with unrelated payloads
# before discarding old exports, libraries, and links from that installation.
if [ -f "$prefix/$inventory" ] && [ ! -L "$prefix/$inventory" ]; then
  if ! grep -zFxq "f $inventory" "$prefix/$inventory"; then
    printf 'Lua SDK: unsupported inventory in %s. Restage into an empty prefix.\n' "$prefix" >&2
    exit 1
  fi
  list_sdk_entries "$prefix" >"$stage/current"
  LC_ALL=C comm -z -23 "$stage/current" "$prefix/$inventory" >"$stage/unowned"
  if [ -s "$stage/unowned" ]; then
    printf 'Lua SDK: unexpected entry in installation prefix: %s\n' "$prefix" >&2
    tr '\0' '\n' <"$stage/unowned" >&2
    exit 1
  fi
fi

install_root=$stage/install
staged_sdk=$install_root/sdk
mkdir "$install_root"
CMAKE_INSTALL_MODE=COPY DESTDIR="$install_root" cmake --install "$build_dir" --prefix /sdk
displaced=$(find "$install_root" -mindepth 1 -maxdepth 1 ! -name sdk -print -quit)
if [ -n "$displaced" ]; then
  printf 'Lua SDK: CMake staged files outside the SDK prefix: %s\n' "$displaced" >&2
  exit 1
fi
version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$build_dir/generated/include/lql/version.h")
if ! cmake -S "$root/cmake/lua-sdk-check" -B "$stage/check" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE= -DCMAKE_INSTALL_LIBDIR="$libdir" -DCMAKE_READELF="$readelf" \
  -DLQL_LUA_SDK_PREFIX="$staged_sdk" -DLQL_RESOLVED_VERSION="$version"; then
  printf '%s\n' 'Lua SDK: staged install did not form a complete SDK prefix' >&2
  exit 1
fi
list_sdk_entries "$staged_sdk" >"$staged_sdk/$inventory"
if [ -d "$prefix" ]; then
  chmod --reference="$prefix" "$staged_sdk"
  mv -T -- "$prefix" "$stage/previous"
fi
mv -T -- "$staged_sdk" "$prefix"
