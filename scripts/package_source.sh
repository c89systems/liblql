#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$root"

project=liblql
. scripts/package_output.sh
checksum_mode=${LQL_PACKAGE_CHECKSUM_MODE:-reset}
lql_source_package_output "$lql_source_rehearsal" source "${1:-release}"
lql_check_package_staging "$lql_source_stage"
if [ "$check_only" = 1 ]; then
  lql_check_package_verification_workspace
  exit 0
fi
version=$(sh scripts/print_release_version.sh)
root_name=$project-$version
archive=$dist_dir/$root_name.tar.gz
checksums=$dist_dir/$project-$version-$checksum_suffix
lql_check_package_destinations "$archive" "$checksums"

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

mkdir -p "$lql_source_stage" "$dist_dir"
package_stage=$(mktemp -d "$lql_source_stage/run.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$package_stage"' EXIT
stage=$package_stage/$root_name
manifest_tmp=$package_stage/source-files.txt
mkdir "$stage"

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

lql_write_package "$archive" "$checksums" "$root_name" "$checksum_mode"

printf 'package source: wrote %s\n' "$archive"
