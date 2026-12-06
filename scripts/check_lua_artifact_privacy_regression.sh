#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"
work=${LQL_LUA_PRIVACY_REGRESSION_DIR:-"$root/build/lua-privacy-regression"}
sh scripts/check_owned_path.sh --no-symlinks "$work"
mkdir -p "$work"
work=$(mktemp -d "$work/run.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$work"' EXIT

baseline=$work/baseline
LQL_DIST_DIR="$baseline" sh scripts/package_lua.sh >/dev/null
manifest=$(basename "$baseline"/liblql-*-CHECKSUMS)
version=${manifest#liblql-}
version=${version%-CHECKSUMS}
source_root=liblql-lua-$version
archive=$source_root.tar.gz
rockspec=liblql-$version-1.rockspec
rock=liblql-$version-1.src.rock

prepare_case() {
  name=$1
  case_dir=$work/$name
  dist=$case_dir/dist
  mutate=$case_dir/mutate
  mkdir -p "$dist" "$mutate"
  cp "$baseline/"* "$dist/"
}

repack_rock() (
  cd "$dist"
  rm -- "$rock"
  zip -X -q "$rock" "$rockspec" "$archive"
)

repack_source() {
  sh scripts/create_tar_gz.sh "$mutate" "$dist/$archive" "$source_root"
  repack_rock
}

expect_verify_failure() {
  (
    cd "$dist"
    sha256sum "$archive" "$rockspec" "$rock" >"$manifest"
  )
  log=$case_dir/verify.log
  if LQL_DIST_DIR="$dist" sh scripts/package-verify.sh lua >"$log" 2>&1 ||
    ! grep -Fq "$1" "$log"; then
    cat "$log" >&2
    printf 'lua privacy regression: expected %s to report %s\n' "$name" "$1" >&2
    exit 1
  fi
  printf 'lua privacy regression: %s rejected as expected\n' "$name"
}

prepare_case rockspec-home-file-url
printf '%s\n' "-- file://${HOME:-/home}/liblql-leak" >>"$dist/$rockspec"
repack_rock
expect_verify_failure 'local path leaked into Lua rockspec'

prepare_case lua-source-repo-file-url
tar -xzf "$dist/$archive" -C "$mutate"
printf 'file://%s/lua/lql_core.c\n' "$root" >"$mutate/$source_root/LEAK"
printf 'LEAK\n' >>"$mutate/$source_root/RELEASE_MANIFEST"
repack_source
expect_verify_failure 'repository path leaked into'

prepare_case lua-source-package-manager-temp
tar -xzf "$dist/$archive" -C "$mutate"
printf '/tmp/luarocks-build-liblql\n' >"$mutate/$source_root/LEAK"
printf 'LEAK\n' >>"$mutate/$source_root/RELEASE_MANIFEST"
repack_source
expect_verify_failure 'local path leaked into Lua source rock'

for kind in symlink hardlink; do
  prepare_case "lua-source-unlisted-$kind"
  tar -xzf "$dist/$archive" -C "$mutate"
  if [ "$kind" = symlink ]; then
    ln -s LICENSE "$mutate/$source_root/UNLISTED"
  else
    ln "$mutate/$source_root/LICENSE" "$mutate/$source_root/UNLISTED"
  fi
  repack_source
  expect_verify_failure 'Lua source archive contains a link or special file'
done

prepare_case src-rock-live-worktree-path
printf '%s/lua/lql_core.c\n' "$root" >"$mutate/LEAK"
(cd "$mutate" && zip -X -q "$dist/$rock" LEAK)
expect_verify_failure 'local path leaked into Lua source rock'

prepare_case src-rock-unlisted-file
: >"$mutate/UNLISTED"
(cd "$mutate" && zip -X -q "$dist/$rock" UNLISTED)
expect_verify_failure 'Lua source rock contains unexpected payload entries'
