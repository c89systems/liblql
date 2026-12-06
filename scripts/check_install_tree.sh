#!/bin/sh
set -eu

prefix=${LQL_INSTALL_PREFIX:-build/lua-sdk}
work=${LQL_INSTALL_CONSUMER_DIR:-build/install-consumer}
prefix_abs=$(CDPATH= cd -- "$prefix" && pwd -P)

if [ ! -f "$prefix/include/lql/lql.h" ] ||
   [ ! -f "$prefix/include/lql/version.h" ] ||
   [ ! -f "$prefix/lib/cmake/liblql/liblqlConfig.cmake" ] ||
   [ ! -f "$prefix/lib/cmake/liblql/liblqlConfigVersion.cmake" ] ||
   [ ! -f "$prefix/lib/pkgconfig/liblql.pc" ]; then
  printf 'install-tree check: incomplete install prefix: %s\n' "$prefix" >&2
  exit 1
fi
version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$prefix/include/lql/version.h")
[ -n "$version" ]
baseline=0.4.1
if [ "$version" = 0.0.0 ]; then
  baseline=$version
fi
export PKG_CONFIG_PATH=
export PKG_CONFIG_LIBDIR="$prefix_abs/lib/pkgconfig"
export PKG_CONFIG_SYSROOT_DIR=

toolchain_override=OFF
runtime_loader=
runtime_dirs=
if [ "${LIBLQL_TOOLCHAIN_OVERRIDE:-}" = "1" ]; then
  toolchain_override=ON
  cc_name=${CC:-cc}
  cc=$(command -v "$cc_name" 2>/dev/null || :)
else
  toolchain_description=$(scripts/cpkt-toolchains.sh discover x86_64-linux-gnu)
  toolchain_value() {
    printf '%s\n' "$toolchain_description" | sed -n "s/^$1=//p"
  }
  cc=$(toolchain_value cc)
  sysroot=$(toolchain_value sysroot)
  runtime_loader=$sysroot/lib/ld-linux-x86-64.so.2
  runtime_dirs=$sysroot/lib:$sysroot/usr/lib
  if [ -z "$runtime_loader" ] || [ -z "$runtime_dirs" ]; then
    printf '%s\n' 'install-tree check: selected Bootlin runtime metadata is incomplete' >&2
    exit 1
  fi
fi
if [ ! -x "$cc" ]; then
  printf 'install-tree check: missing C compiler: %s\n' "${cc_name:-$cc}" >&2
  exit 1
fi

sh scripts/check_owned_path.sh --no-symlinks "$work"
mkdir -p "$work"
work=$(mktemp -d "$work/run.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$work"' EXIT
mkdir -p "$work/cmake" "$work/pkgconfig"

cat >"$work/smoke.c" <<'SMOKE'
#include <lql/lql.h>

int main(void) {
  lql *ctx;
  lql_error error;
  lql_error_init(&error);
  ctx = 0;
  if (lql_new(&ctx, &error) != LQL_STATUS_OK) {
    return 1;
  }
  if (ctx == 0 || ctx->destroy == 0 || LQL_VERSION_MAJOR < 0) {
    return 2;
  }
  ctx->destroy(ctx);
  return 0;
}
SMOKE

cat >"$work/cmake/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.20)
project(liblql_cmake_consumer C)
find_package(liblql REQUIRED PATHS "${LQL_SMOKE_PREFIX}" NO_DEFAULT_PATH)
if(NOT liblql_CONFIG STREQUAL "${LQL_SMOKE_PREFIX}/lib/cmake/liblql/liblqlConfig.cmake")
  message(FATAL_ERROR "Unversioned SDK discovery selected an unexpected config: ${liblql_CONFIG}")
endif()
find_package(liblql "${LQL_SMOKE_BASELINE}" CONFIG REQUIRED
  PATHS "${LQL_SMOKE_PREFIX}" NO_DEFAULT_PATH)
if(NOT liblql_VERSION STREQUAL LQL_SMOKE_VERSION)
  message(FATAL_ERROR "SDK version mismatch: found ${liblql_VERSION}, expected ${LQL_SMOKE_VERSION}")
endif()
add_executable(consumer ../smoke.c)
target_link_libraries(consumer PRIVATE liblql::lql_shared)
if(TARGET liblql::lql_static)
  add_executable(consumer_static ../smoke.c)
  target_link_libraries(consumer_static PRIVATE liblql::lql_static)
endif()
if(NOT LQL_SMOKE_TOOLCHAIN_OVERRIDE)
  target_link_options(consumer PRIVATE
    "-Wl,--dynamic-linker=${LQL_SMOKE_DYNAMIC_LOADER}"
    "-Wl,--disable-new-dtags"
    "-Wl,-rpath,${LQL_SMOKE_PREFIX_LIB}")
  string(REPLACE ":" ";" LQL_SMOKE_RUNTIME_DIRS_LIST
    "${LQL_SMOKE_RUNTIME_DIRS}")
  foreach(runtime_dir IN LISTS LQL_SMOKE_RUNTIME_DIRS_LIST)
    target_link_options(consumer PRIVATE
      "-Wl,--disable-new-dtags"
      "-Wl,-rpath,${runtime_dir}")
  endforeach()
  if(TARGET consumer_static)
    target_link_options(consumer_static PRIVATE
      "-Wl,--dynamic-linker=${LQL_SMOKE_DYNAMIC_LOADER}"
      "-Wl,--disable-new-dtags")
    foreach(runtime_dir IN LISTS LQL_SMOKE_RUNTIME_DIRS_LIST)
      target_link_options(consumer_static PRIVATE "-Wl,-rpath,${runtime_dir}")
    endforeach()
  endif()
else()
  target_link_options(consumer PRIVATE "-Wl,-rpath,${LQL_SMOKE_PREFIX_LIB}")
endif()
CMAKE

cmake -S "$work/cmake" -B "$work/cmake-build" -G Ninja \
  -DCMAKE_C_COMPILER="$cc" \
  -DLQL_SMOKE_DYNAMIC_LOADER="$runtime_loader" \
  -DLQL_SMOKE_RUNTIME_DIRS="$runtime_dirs" \
  -DLQL_SMOKE_PREFIX="$prefix_abs" \
  -DLQL_SMOKE_PREFIX_LIB="$prefix_abs/lib" \
  -DLQL_SMOKE_TOOLCHAIN_OVERRIDE="$toolchain_override" \
  -DLQL_SMOKE_BASELINE="$baseline" \
  -DLQL_SMOKE_VERSION="$version" >/dev/null
cmake --build "$work/cmake-build" >/dev/null

mkdir -p "$work/incompatible"
cat >"$work/incompatible/CMakeLists.txt" <<'CMAKE'
cmake_minimum_required(VERSION 3.20)
project(liblql_incompatible_consumer C)
foreach(version IN LISTS REJECT_VERSIONS)
  find_package(liblql "${version}" CONFIG QUIET PATHS "${SDK_PREFIX}" NO_DEFAULT_PATH)
  if(liblql_FOUND)
    message(FATAL_ERROR "Accepted incompatible SDK version request: ${version}")
  endif()
endforeach()
CMAKE
patch=${version##*.}
future=${version%.*}.$((patch + 1))
reject_versions=$future
if [ "$version" != 0.0.0 ]; then
  reject_versions="$reject_versions;0.4.0"
fi
cmake -S "$work/incompatible" -B "$work/incompatible-build" -G Ninja \
  -DCMAKE_C_COMPILER="$cc" -DSDK_PREFIX="$prefix_abs" \
  -DREJECT_VERSIONS="$reject_versions" >/dev/null

test "$(pkg-config --modversion liblql)" = "$version"
pkg-config --exists liblql
pkg-config --static --exists liblql
test -z "$(pkg-config --print-requires liblql)"
test -z "$(pkg-config --print-requires-private liblql)"
if pkg-config --exists "liblql >= $future"; then
  printf 'install-tree check: pkg-config accepted a future SDK version %s\n' "$future" >&2
  exit 1
fi
if [ "$version" != 0.0.0 ]; then
  below_floor=$work/pkgconfig/below-floor
  mkdir "$below_floor"
  sed 's/^Version: .*/Version: 0.4.0/' "$prefix_abs/lib/pkgconfig/liblql.pc" \
    >"$below_floor/liblql.pc"
  test "$(PKG_CONFIG_LIBDIR=$below_floor pkg-config --modversion liblql)" = 0.4.0
  if PKG_CONFIG_LIBDIR=$below_floor pkg-config --exists "liblql >= $baseline" ||
     PKG_CONFIG_LIBDIR=$below_floor pkg-config --static --exists "liblql >= $baseline"; then
    printf 'install-tree check: pkg-config accepted an SDK below %s\n' "$baseline" >&2
    exit 1
  fi
fi
compile_pkg_config_consumer() (
  source_file=$1
  executable=$2
  shift 2
  flags=$(pkg-config "$@" --cflags --libs "liblql >= $baseline") || return 1
  static_mode=${1:-}
  set -- "$cc" "$source_file" -o "$executable" "-Wl,-rpath,$prefix_abs/lib"
  if [ "$toolchain_override" != ON ]; then
    set -- "$@" "-Wl,--dynamic-linker=$runtime_loader" "-Wl,--disable-new-dtags"
    old_ifs=$IFS
    IFS=:
    set -f
    for runtime_dir in $runtime_dirs; do
      set -- "$@" "-Wl,-rpath,$runtime_dir"
    done
    IFS=$old_ifs
  fi
  if [ "$static_mode" = --static ]; then
    set -- "$@" "-Wl,-Bstatic"
  fi
  # pkg-config escapes paths for a command line. xargs decodes that quoting
  # without evaluating the package metadata as shell code.
  printf '%s\n' "$flags" | xargs -x sh -c 'cc=$1; shift; exec "$cc" "$@" -Wl,-Bdynamic' sh "$@"
)

compile_pkg_config_consumer "$work/smoke.c" "$work/pkgconfig/consumer"
if [ -f "$prefix/lib/liblql.a" ]; then
  compile_pkg_config_consumer "$work/smoke.c" "$work/pkgconfig/consumer_static" --static
  "$work/pkgconfig/consumer_static"
fi

"$work/cmake-build/consumer"
"$work/pkgconfig/consumer"
if [ -x "$work/cmake-build/consumer_static" ]; then
  "$work/cmake-build/consumer_static"
fi

# A successful public consumer above establishes the toolchain and link flags;
# a hidden implementation entry point must not become an installed C API.
cat >"$work/private.c" <<'PRIVATE'
extern int lql_json_scan_flat_eq_ndjson(void);
int main(void) { return lql_json_scan_flat_eq_ndjson(); }
PRIVATE
if compile_pkg_config_consumer "$work/private.c" "$work/private-consumer" \
  >"$work/private.log" 2>&1; then
  printf '%s\n' 'install-tree check: private implementation symbol was linkable' >&2
  exit 1
fi
grep 'lql_json_scan_flat_eq_ndjson' "$work/private.log" >/dev/null

printf 'install-tree check: CMake and pkg-config consumers built and ran from %s\n' "$prefix_abs"
