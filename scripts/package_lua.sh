#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

project=liblql
. scripts/package_output.sh
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
scope=${1:-release}
check_only=0
if [ "$scope" = --check-inputs ]; then
  scope=release
  check_only=1
fi
lql_source_package_output "$lql_lua_rehearsal" lua "$scope"
build_dir=$lql_lua_stage
version_build=$lql_lua_version_stage
lql_check_package_scratch "$build_dir" "$version_build"
if [ "$check_only" = 1 ]; then
  verify_dir=${LQL_PACKAGE_VERIFY_DIR:-build/package-verify}
  lql_check_package_scratch "$verify_dir"
  lql_check_package_workspace "$verify_dir"
  exit 0
fi
version_header=$version_build/generated/include/lql/version.h

lql_reset_package_workspace "$version_build"
cmake -DLQL_VERSION_HEADER="$version_header" \
  -P cmake/PrintLqlVersion.cmake >/dev/null

if [ ! -f "$version_header" ]; then
  printf 'package lua: missing generated version header: %s\n' "$version_header" >&2
  exit 1
fi
version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$version_header")
if [ -z "$version" ]; then
  printf 'package lua: unable to resolve version from %s\n' "$version_header" >&2
  exit 1
fi

root_name=$project-lua-$version
stage=$build_dir/$root_name
source_archive=$dist_dir/$root_name.tar.gz
rockspec=$dist_dir/$project-$version-1.rockspec
src_rock=$dist_dir/$project-$version-1.src.rock
checksums=$dist_dir/$project-$version-$checksum_suffix
lql_check_package_destinations "$source_archive" "$rockspec" "$src_rock" "$checksums"

lql_reset_package_workspace "$stage"
lql_reset_package_workspace "$build_dir/rockpack"
mkdir -p "$dist_dir"

pending=$(mktemp -d "$(realpath -m -- "$dist_dir")/.package.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$pending"' EXIT
sh scripts/render_release_rockspec.sh \
  "$version" "$root_name.tar.gz" "$root_name" "$pending/${rockspec##*/}"
sh scripts/stage_lua_rock_sources.sh \
  "$stage" "$version" "$version_header" "$pending/${rockspec##*/}"

sh scripts/create_tar_gz.sh "$build_dir" "$pending/${source_archive##*/}" "$root_name"

mkdir -p "$build_dir/rockpack"
cp "$pending/${rockspec##*/}" "$pending/${source_archive##*/}" "$build_dir/rockpack/"
chmod 644 "$build_dir/rockpack/"*
TZ=UTC touch -t 198001010000.00 "$build_dir/rockpack/"*
(
  cd "$build_dir/rockpack"
  zip -X -q "$pending/${src_rock##*/}" "${rockspec##*/}" "${source_archive##*/}"
)
lql_publish_package_files "$pending" "$checksums" "$checksum_mode" \
  "${source_archive##*/}" "${rockspec##*/}" "${src_rock##*/}"

printf 'package lua: wrote %s, %s, and %s\n' \
  "$source_archive" "$rockspec" "$src_rock"
