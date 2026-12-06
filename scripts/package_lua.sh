#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

project=liblql
. scripts/package_output.sh
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
lql_source_package_output "$lql_lua_rehearsal" lua "${1:-release}"
lql_check_package_staging "$lql_lua_stage"
if [ "$check_only" = 1 ]; then
  lql_check_package_verification_workspace
  exit 0
fi

mkdir -p "$lql_lua_stage"
build_dir=$(mktemp -d "$lql_lua_stage/run.XXXXXXXX")
pending=
cleanup() {
  sh scripts/remove_path.sh "$build_dir"
  if [ -n "$pending" ]; then sh scripts/remove_path.sh "$pending"; fi
}
trap cleanup EXIT
version_header=$build_dir/version.h
version=$(cmake -DLQL_VERSION_HEADER="$version_header" -P cmake/PrintLqlVersion.cmake)
root_name=$project-lua-$version
stage=$build_dir/$root_name
source_archive=$dist_dir/$root_name.tar.gz
rockspec=$dist_dir/$project-$version-1.rockspec
src_rock=$dist_dir/$project-$version-1.src.rock
checksums=$dist_dir/$project-$version-$checksum_suffix
lql_check_package_destinations "$source_archive" "$rockspec" "$src_rock" "$checksums"

mkdir -p "$dist_dir"

pending=$(mktemp -d "$dist_dir/.package.XXXXXXXX")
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
