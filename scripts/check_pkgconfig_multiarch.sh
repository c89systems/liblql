#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
build_root=${LQL_PKGCONFIG_MULTIARCH_BUILD_DIR:-"$root/build/pkgconfig-multiarch"}
toolchain_override=${LIBLQL_TOOLCHAIN_OVERRIDE:-}

toolchain_value() {
  printf '%s\n' "$toolchain" | sed -n "s/^$1=//p"
}

if [ "$toolchain_override" = "1" ]; then
  build_root=$build_root/override
  cc_name=${CC:-cc}
  cc=$(command -v "$cc_name" 2>/dev/null || :)
else
  toolchain=$("$root/scripts/cpkt-toolchains.sh" discover x86_64-linux-gnu)
  cc=$(toolchain_value cc)
  sysroot=$(toolchain_value sysroot)
  runtime_loader=$sysroot/lib/ld-linux-x86-64.so.2
  runtime_dirs=$sysroot/lib:$sysroot/usr/lib
  readelf_tool=$(toolchain_value readelf)
fi
if [ ! -x "$cc" ]; then
  printf 'pkg-config multiarch: missing C compiler: %s\n' "${cc_name:-$cc}" >&2
  exit 1
fi
cc=$(realpath -ms -- "$cc")
if [ "$toolchain_override" != "1" ] && \
   { [ -z "$runtime_loader" ] || [ -z "$runtime_dirs" ] || [ ! -x "$readelf_tool" ]; }; then
  printf '%s\n' 'pkg-config multiarch: incomplete Bootlin runtime metadata' >&2
  exit 1
fi

sh "$root/scripts/check_owned_path.sh" --no-symlinks "$build_root" "$root/build/tmp"
build_root=$(realpath -m -- "$build_root")
mkdir -p "$root/build/tmp"
scratch=$(mktemp -d "$root/build/tmp/pkgconfig-multiarch.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$scratch"' EXIT

installed_directory() {
  case "$1" in
    /*) printf '%s\n' "$destdir$1" ;;
    *) printf '%s\n' "$destdir$install_prefix/$1" ;;
  esac
}

configured_compiler() {
  cache_cc=$(sed -n 's/^CMAKE_C_COMPILER:[^=]*=//p' "$build_dir/CMakeCache.txt")
  if [ -n "$cache_cc" ]; then
    realpath -ms -- "$cache_cc"
  fi
}

check_case() {
  name=$1
  libdir=$2
  install_prefix=$3
  includedir=${4:-include}
  destdir=${5:-}
  build_dir=$build_root/$name/build
  # Only the SDK build persists across runs. Verify this run's install and
  # generate the consumer in fresh scratch.
  consumer_dir=$scratch/$name/consumer
  install_libdir=$(installed_directory "$libdir")
  sh "$root/scripts/check_owned_path.sh" --no-symlinks "$build_dir"
  mkdir -p "$consumer_dir"

  if [ -f "$build_dir/CMakeCache.txt" ]; then
    if [ "$(configured_compiler)" != "$cc" ]; then
      sh "$root/scripts/remove_path.sh" "$build_dir"
    fi
  fi
  cmake -S "$root" -B "$build_dir" -G Ninja \
    -DCMAKE_TOOLCHAIN_FILE="$root/cmake/cpkt-toolchain.cmake" \
    -DCMAKE_C_COMPILER:FILEPATH="$cc" \
    -DCMAKE_C_FLAGS:STRING="${CFLAGS:-}" \
    -DCMAKE_EXE_LINKER_FLAGS:STRING="${LDFLAGS:-}" \
    -DCMAKE_SHARED_LINKER_FLAGS:STRING="${LDFLAGS:-}" \
    -DCMAKE_MODULE_LINKER_FLAGS:STRING="${LDFLAGS:-}" \
    -DLQL_TARGET_ID=x86_64-linux-gnu \
    -DCMAKE_INSTALL_PREFIX="$install_prefix" \
    -DCMAKE_INSTALL_LIBDIR="$libdir" \
    -DCMAKE_INSTALL_INCLUDEDIR="$includedir" \
    -DCMAKE_INSTALL_DATADIR:PATH=share \
    -DLQL_INSTALL=ON \
    -DLQL_BUILD_LUA=OFF \
    -DBUILD_TESTING=OFF \
    -DLQL_BUILD_BINARY=OFF \
    -DLQL_BUILD_DIRECT_PROBE=OFF >/dev/null
  if [ "$(configured_compiler)" != "$cc" ]; then
    printf 'pkg-config multiarch: %s did not configure with %s\n' "$name" "$cc" >&2
    exit 1
  fi
  cmake --build "$build_dir" >/dev/null
  CMAKE_INSTALL_MODE=COPY DESTDIR="$destdir" cmake --install "$build_dir" >/dev/null

  pc_dir=$(realpath -m -- "$install_libdir/pkgconfig")
  pc_path=$pc_dir/liblql.pc
  if [ ! -f "$pc_path" ]; then
    printf 'pkg-config multiarch: missing generated pc file: %s\n' "$pc_path" >&2
    exit 1
  fi

  cat >"$consumer_dir/smoke.c" <<'SMOKE'
#include <lql/lql.h>

int main(void) {
  lql *ctx;
  lql_error error;
  lql_error_init(&error);
  ctx = 0;
  if (lql_new(&ctx, &error) != LQL_STATUS_OK) {
    return 1;
  }
  ctx->destroy(ctx);
  return 0;
}
SMOKE

  PKG_CONFIG_PATH="$pc_dir" PKG_CONFIG_SYSROOT_DIR="$destdir" \
    pkg-config --exists liblql
  cflags=$(PKG_CONFIG_PATH="$pc_dir" PKG_CONFIG_SYSROOT_DIR="$destdir" \
    pkg-config --cflags liblql)
  libs=$(PKG_CONFIG_PATH="$pc_dir" PKG_CONFIG_SYSROOT_DIR="$destdir" \
    pkg-config --libs liblql)
  loader_libdir=$(PKG_CONFIG_PATH="$pc_dir" pkg-config --variable=libdir liblql)
  case $loader_libdir in
    "$destdir"/* | "")
      ;;
    /*)
      loader_libdir=$destdir$loader_libdir
      ;;
  esac
  runtime_flags=
  if [ "$toolchain_override" = "1" ]; then
    runtime_flags="-Wl,-rpath,$loader_libdir"
  else
    runtime_flags="-Wl,--dynamic-linker=$runtime_loader"
    old_ifs=$IFS
    IFS=:
    set -- $runtime_dirs
    IFS=$old_ifs
    for runtime_dir
    do
      runtime_flags="$runtime_flags -Wl,--disable-new-dtags -Wl,-rpath,$runtime_dir"
    done
    runtime_flags="$runtime_flags -Wl,--disable-new-dtags -Wl,-rpath,$loader_libdir"
  fi
  "$cc" $cflags "$consumer_dir/smoke.c" $libs $runtime_flags \
    -o "$consumer_dir/smoke"
  if [ "$toolchain_override" != "1" ]; then
    if ! "$readelf_tool" -l "$consumer_dir/smoke" | \
      grep -F "Requesting program interpreter: $runtime_loader]" >/dev/null; then
      printf 'pkg-config multiarch: consumer has wrong Bootlin interpreter: %s\n' \
        "$consumer_dir/smoke" >&2
      exit 1
    fi
    dynamic=$($readelf_tool -d "$consumer_dir/smoke")
    if printf '%s\n' "$dynamic" | grep 'RUNPATH' >/dev/null; then
      printf 'pkg-config multiarch: consumer uses RUNPATH: %s\n' \
        "$consumer_dir/smoke" >&2
      exit 1
    fi
    old_ifs=$IFS
    IFS=:
    set -- $runtime_dirs "$loader_libdir"
    IFS=$old_ifs
    for runtime_dir
    do
      if ! printf '%s\n' "$dynamic" | grep -F "$runtime_dir" >/dev/null; then
        printf 'pkg-config multiarch: consumer is missing RPATH %s\n' \
          "$runtime_dir" >&2
        exit 1
      fi
    done
  fi
  "$consumer_dir/smoke"

  printf 'pkg-config multiarch: %s consumer built from %s\n' "$name" "$pc_path"
}

check_case relative \
  lib/x86_64-linux-gnu \
  "$scratch/relative/install"
check_case dot-libdir \
  . \
  "$scratch/dot-libdir/install"
check_case normalized-relative \
  lib/../lib64 \
  "$scratch/normalized-relative/install"
check_case absolute-prefix \
  "$scratch/absolute-prefix/install/lib/x86_64-linux-gnu" \
  "$scratch/absolute-prefix/install"
check_case absolute-outside-prefix \
  "$scratch/absolute-outside/lib/x86_64-linux-gnu" \
  "$scratch/absolute-outside/prefix"
check_case absolute-include-outside-prefix \
  lib/x86_64-linux-gnu \
  /opt/liblql-absolute-include \
  /opt/liblql-absolute-headers \
  "$scratch/absolute-include/rootfs"
