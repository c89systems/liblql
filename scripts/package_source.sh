#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

project=liblql
. scripts/package_output.sh
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
lql_source_package_output build/package-source-rehearsal source
build_dir=${LQL_SOURCE_PACKAGE_BUILD_DIR:-build/package-source}
version_build=build/package-source-version
lql_check_package_scratch "$build_dir" "$version_build"
version_header=$version_build/generated/include/lql/version.h

lql_reset_package_workspace "$version_build"
cmake -DLQL_VERSION_HEADER="$version_header" \
  -P cmake/PrintLqlVersion.cmake >/dev/null

if [ ! -f "$version_header" ]; then
  printf 'package source: missing generated version header: %s\n' "$version_header" >&2
  exit 1
fi
version=$(sed -n 's/^#define LQL_VERSION "\(.*\)"/\1/p' "$version_header")
if [ -z "$version" ]; then
  printf 'package source: unable to resolve version from %s\n' "$version_header" >&2
  exit 1
fi

root_name=$project-$version
stage=$build_dir/$root_name
archive=$dist_dir/$root_name.tar.gz
checksums=$dist_dir/$project-$version-CHECKSUMS
lql_check_package_destinations "$archive" "$checksums"
manifest_tmp=$build_dir/source-files.txt

git_root=$(git rev-parse --show-toplevel 2>/dev/null) || git_root=
if [ -n "$git_root" ]; then
  git_root=$(CDPATH= cd -- "$git_root" && pwd -P)
fi
if [ "$git_root" = "$(pwd -P)" ]; then
  # Version selection and ambiguity checks already ran through LqlVersion.cmake.
  # Apply the clean-tree rule only when that version is an exact release tag.
  tag=refs/tags/v$version
  if ! git symbolic-ref --quiet "$tag" >/dev/null 2>&1 &&
     [ "$(git cat-file -t "$tag" 2>/dev/null)" = commit ] &&
     [ "$(git rev-parse "$tag")" = "$(git rev-parse HEAD)" ] &&
     ! git diff-index --quiet HEAD --; then
    printf 'package source: exact tagged release v%s requires a clean tracked worktree\n' \
      "$version" >&2
    exit 1
  fi
elif [ ! -f VERSION ] || [ ! -f RELEASE_MANIFEST ]; then
  printf '%s\n' 'package source: extracted sources require VERSION and RELEASE_MANIFEST' >&2
  exit 1
fi

lql_reset_package_workspace "$stage"
mkdir -p "$stage" "$dist_dir" "$build_dir"
if [ "$checksum_mode" != "append" ]; then
  lql_reset_release_inventory
fi

if [ "$git_root" = "$(pwd -P)" ]; then
  git ls-files --cached --modified
else
  cat RELEASE_MANIFEST
fi |
  sed '/^dist\//d;/^build\//d;/^VERSION$/d;/^RELEASE_MANIFEST$/d' |
  sort -u |
  while IFS= read -r path; do
    if [ -n "$path" ] && [ -f "$path" ]; then
      printf '%s\n' "$path"
    fi
  done >"$manifest_tmp"

while IFS= read -r path; do
  if [ -z "$path" ] || [ ! -f "$path" ]; then
    continue
  fi
  mkdir -p "$stage/$(dirname "$path")"
  cp "$path" "$stage/$path"
done <"$manifest_tmp"

printf '%s\n' "$version" >"$stage/VERSION"
{
  cat "$manifest_tmp"
  printf '%s\n' VERSION RELEASE_MANIFEST
} | sort -u >"$stage/RELEASE_MANIFEST"

sh scripts/create_tar_gz.sh "$build_dir" "$archive" "$root_name"

(
  cd "$dist_dir"
  if [ "$checksum_mode" = "append" ]; then
    sha256sum "$(basename "$archive")" >>"$(basename "$checksums")"
  else
    sha256sum "$(basename "$archive")" >"$(basename "$checksums")"
  fi
)

printf 'package source: wrote %s\n' "$archive"
