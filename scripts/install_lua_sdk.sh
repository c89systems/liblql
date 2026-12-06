#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
sh "$root/scripts/check_owned_path.sh" --no-symlinks "$1" "$2" "$root/build/tmp"
build_dir=$(realpath -m -- "$1")
prefix=$(realpath -m -- "$2")
. "$root/scripts/package_output.sh"
if lql_paths_overlap "$build_dir" "$prefix"; then
  printf 'Lua SDK: output overlaps its build directory: %s\n' "$prefix" >&2
  exit 1
fi
case "$root/build/tmp/" in
  "$prefix/"*) printf 'Lua SDK: output contains its staging directory: %s\n' "$prefix" >&2; exit 1 ;;
esac

if [ ! -f "$build_dir/check-sdk-stage.cmake" ]; then
  printf 'Lua SDK: configure the SDK producer before staging: %s\n' "$build_dir" >&2
  exit 1
fi
cmake -P "$build_dir/check-sdk-stage.cmake"

mkdir -p "$root/build/tmp"
stage=$(mktemp -d "$root/build/tmp/lua-sdk-install.XXXXXXXX")
cleanup() {
  trap '' HUP INT TERM
  if [ -d "$stage/previous" ] && [ ! -e "$prefix" ]; then
    mv -T -- "$stage/previous" "$prefix" || return
  fi
  sh "$root/scripts/remove_path.sh" "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
inventory=.liblql-sdk-files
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
elif [ -e "$prefix" ]; then
  # Recognize the conventional layouts created before inventories were recorded.
  [ -d "$prefix" ] || { printf 'Lua SDK: expected an installation directory: %s\n' "$prefix" >&2; exit 1; }
  find "$prefix" -mindepth 1 -exec sh -c '
    prefix=$1
    shift
    for path do
      relative=${path#"$prefix/"}
      case $relative in
        lib/x86_64-linux-gnu|lib64) relative=lib ;;
        lib/x86_64-linux-gnu/*) relative=lib/${relative#lib/x86_64-linux-gnu/} ;;
        lib64/*) relative=lib/${relative#lib64/} ;;
      esac
      case $relative in
        include|include/lql|share|share/doc|share/doc/liblql|share/doc/liblql/docs|\
        lib|lib/cmake|lib/cmake/liblql|lib/pkgconfig)
          [ -d "$path" ] && [ ! -L "$path" ] && continue ;;
        include/lql/lql.h|include/lql/version.h|\
        share/doc/liblql/LICENSE|share/doc/liblql/README.md|\
        share/doc/liblql/docs/liblql-self-contained-execution-spec.md|\
        lib/cmake/liblql/liblqlConfig.cmake|lib/cmake/liblql/liblqlConfigVersion.cmake|\
        lib/cmake/liblql/liblqlTargets.cmake|lib/cmake/liblql/liblqlTargets-release.cmake|\
        lib/cmake/liblql/liblqlTargets-debug.cmake|lib/cmake/liblql/liblqlTargets-relwithdebinfo.cmake|\
        lib/cmake/liblql/liblqlTargets-minsizerel.cmake|lib/cmake/liblql/liblqlTargets-noconfig.cmake|\
        lib/pkgconfig/liblql.pc|lib/liblql.a|lib/liblql.so|lib/liblql.so.0)
          { [ -f "$path" ] || [ -L "$path" ]; } && continue ;;
      esac
      printf "Lua SDK: unexpected entry in installation prefix: %s\n" "$path" >&2
      exit 1
    done
  ' sh "$prefix" {} +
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
libdir=$(sed -n 's/^CMAKE_INSTALL_LIBDIR:[^=]*=//p' "$build_dir/CMakeCache.txt")
if ! cmake -S "$root/cmake/lua-sdk-check" -B "$stage/check" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE= -DCMAKE_INSTALL_LIBDIR="$libdir" \
  -DLQL_LUA_SDK_PREFIX="$staged_sdk" -DLQL_RESOLVED_VERSION="$version"; then
  printf '%s\n' 'Lua SDK: staged install did not form a complete SDK prefix' >&2
  exit 1
fi
list_sdk_entries "$staged_sdk" >"$staged_sdk/$inventory"
mkdir -p "$(dirname -- "$prefix")"
if [ -d "$prefix" ]; then
  chmod --reference="$prefix" "$staged_sdk"
  mv -T -- "$prefix" "$stage/previous"
fi
mv -T -- "$staged_sdk" "$prefix"
