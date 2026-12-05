#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

project=liblql
. scripts/package_output.sh
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
lql_source_package_output build/package-lua-rehearsal lua
build_dir=${LQL_LUA_PACKAGE_BUILD_DIR:-build/package-lua}
version_build=build/package-lua-version
lql_check_package_scratch "$build_dir" "$version_build"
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
checksums=$dist_dir/$project-$version-CHECKSUMS
lql_check_package_destinations "$source_archive" "$rockspec" "$src_rock" "$checksums"

lql_reset_package_workspace "$stage"
lql_reset_package_workspace "$build_dir/rockpack"
mkdir -p "$dist_dir"
if [ "$checksum_mode" != "append" ]; then
  lql_reset_release_inventory
fi

sh scripts/render_release_rockspec.sh \
  "$version" "$root_name.tar.gz" "$root_name" "$rockspec"
sh scripts/stage_lua_rock_sources.sh \
  "$stage" "$version" "$version_header" "$rockspec"

sh scripts/create_tar_gz.sh "$build_dir" "$source_archive" "$root_name"

mkdir -p "$build_dir/rockpack"
cp "$rockspec" "$source_archive" "$build_dir/rockpack/"
chmod 644 "$build_dir/rockpack/"*
TZ=UTC touch -t 198001010000.00 "$build_dir/rockpack/"*
sh scripts/remove_path.sh "$src_rock"
(
  cd "$build_dir/rockpack"
  zip -X -q "../$(basename "$src_rock")" \
    "$(basename "$rockspec")" "$(basename "$source_archive")"
)
cp "$build_dir/$(basename "$src_rock")" "$src_rock"

(
  cd "$dist_dir"
  if [ "$checksum_mode" = "append" ]; then
    sha256sum "$(basename "$source_archive")" "$(basename "$rockspec")" \
      "$(basename "$src_rock")" >>"$(basename "$checksums")"
  else
    sha256sum "$(basename "$source_archive")" "$(basename "$rockspec")" \
      "$(basename "$src_rock")" >"$(basename "$checksums")"
  fi
)

printf 'package lua: wrote %s, %s, and %s\n' \
  "$source_archive" "$rockspec" "$src_rock"
