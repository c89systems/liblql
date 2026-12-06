#!/bin/sh

lql_linux_release_targets='x86_64-linux-gnu x86_64-linux-musl aarch64-linux-gnu aarch64-linux-musl armhf-linux-gnu armhf-linux-musl'
lql_darwin_release_target=arm64-apple-darwin

# Select the output contract before a packager prepares tools or stages files.
lql_package_output() {
  CDPATH= cd -P -- "$root" || return 1
  root=$PWD
  dist_dir=${LQL_DIST_DIR:-dist}
  release_dir=$(realpath -m -- "$dist_dir")
  binary_output=${LQL_BINARY_PACKAGE_DIR:-build/package-binary}
  binary_dir=$(realpath -m -- "$binary_output")
  package_stage=build/package
  release_stage=$(realpath -m -- "$package_stage")
  checksum_suffix=CHECKSUMS
  if lql_paths_overlap "$binary_dir" "$release_dir"; then
    printf 'binary rehearsal: %s overlaps release output %s\n' "$binary_output" "$dist_dir" >&2
    return 1
  fi
  if lql_paths_overlap "$binary_dir" "$release_stage"; then
    printf 'binary rehearsal: %s overlaps release staging %s\n' "$binary_output" "$release_stage" >&2
    return 1
  fi
  if lql_paths_overlap "$release_dir" "$release_stage"; then
    printf 'package: release output %s overlaps staging %s\n' "$dist_dir" "$release_stage" >&2
    return 1
  fi
  case "$1" in
    release)
      for manifest in "$dist_dir"/liblql-*-BINARY-SHA256; do
        if [ -e "$manifest" ] || [ -L "$manifest" ]; then
          printf 'package: release output contains a binary rehearsal manifest: %s\n' "$manifest" >&2
          return 1
        fi
      done
      ;;
    binary)
      case "$binary_dir" in
        "$root/build/"*) ;;
        *)
          printf 'binary rehearsal: output must be under build/: %s\n' "$binary_output" >&2
          return 1
          ;;
      esac
      dist_dir=$binary_dir
      if [ -L "$dist_dir/stage" ] || [ -L "$dist_dir/verify" ]; then
        printf 'binary rehearsal: stage and verify must be local directories in %s\n' "$dist_dir" >&2
        return 1
      fi
      package_stage=$dist_dir/stage
      checksum_suffix=BINARY-SHA256
      lql_check_binary_inventory || return 1
      ;;
    *) printf 'package: unknown output scope: %s\n' "$1" >&2; return 1 ;;
  esac
  sh "$root/scripts/check_owned_path.sh" "$dist_dir"
}

lql_paths_overlap() {
  case "$1/" in "$2/"*) return 0 ;; esac
  case "$2/" in "$1/"*) return 0 ;; esac
  return 1
}

lql_release_manifest_is_complete() (
  manifest=$1
  version=${manifest##*/liblql-}
  version=${version%-CHECKSUMS}
  listed=$(awk '{print $2}' "$manifest" | LC_ALL=C sort)
  targets=$lql_linux_release_targets
  if printf '%s\n' "$listed" | grep -q -- "-$lql_darwin_release_target\.tar\.gz\$"; then
    targets="$targets $lql_darwin_release_target"
  fi
  expected=$(
    printf '%s\n' "liblql-$version.tar.gz" "liblql-lua-$version.tar.gz" \
      "liblql-$version-1.rockspec" "liblql-$version-1.src.rock"
    for target in $targets; do
      printf '%s\n' "liblql-$version-$target.tar.gz" "clql-$version-$target.tar.gz"
    done
  )
  [ "$listed" = "$(printf '%s\n' "$expected" | LC_ALL=C sort)" ]
)

lql_source_package_output() {
  if [ "$checksum_mode" != append ]; then
    LQL_DIST_DIR=${LQL_DIST_DIR:-$1}
  fi
  lql_package_output release || return 1
  if [ "$checksum_mode" != append ]; then
    case "$release_dir" in
      "$root/build/"*) ;;
      *) printf '%s\n' 'package: standalone source packaging requires LQL_DIST_DIR under build/' >&2; return 1 ;;
    esac
    semver='[0-9]+\.[0-9]+\.[0-9]+'
    case "$2" in
      source) allowed="liblql-$semver\.tar\.gz" ;;
      lua) allowed="liblql-(lua-$semver\.tar\.gz|$semver-1\.(rockspec|src\.rock))" ;;
    esac
    for path in "$dist_dir"/liblql-*.tar.gz "$dist_dir"/clql-*.tar.gz \
      "$dist_dir"/liblql-*-1.rockspec "$dist_dir"/liblql-*-1.src.rock; do
      [ -e "$path" ] || [ -L "$path" ] || continue
      if ! printf '%s\n' "${path##*/}" | grep -Exq "$allowed"; then
        printf 'package: %s rehearsal contains an unowned artifact: %s\n' "$2" "$path" >&2
        return 1
      fi
    done
  fi
}

lql_check_package_scratch() (
  sh "$root/scripts/check_owned_path.sh" --no-symlinks "$@" || exit 1
  for path do
    scratch=$(realpath -m -- "$path")
    for output in "$release_dir" "$binary_dir" "$release_stage"; do
      if lql_paths_overlap "$scratch" "$output"; then
        printf 'package: scratch overlaps package output: %s\n' "$path" >&2
        exit 1
      fi
    done
  done
)

lql_check_package_workspace() (
  workspace=$(realpath -m -- "$1")
  sh "$root/scripts/check_owned_path.sh" --no-symlinks "$1" || exit 1
  if [ -d "$workspace" ]; then
    existing_manifest=$(find "$workspace" \
      \( -name 'liblql-*-CHECKSUMS' -o -name 'liblql-*-BINARY-SHA256' \) -print -quit) || exit 1
    if [ -n "$existing_manifest" ]; then
      printf 'package: workspace contains a package manifest: %s\n' "$existing_manifest" >&2
      exit 1
    fi
  fi
)

lql_reset_package_workspace() {
  lql_check_package_workspace "$1" || return 1
  sh "$root/scripts/remove_path.sh" "$1"
}

lql_binary_owns() {
  [ -n "$binary_manifest" ] &&
    awk -v name="$1" '$2 == name { found = 1 } END { exit !found }' "$binary_manifest"
}

lql_check_binary_inventory() {
  binary_manifest=
  binary_sdk=
  binary_cli=
  set -- "$dist_dir"/liblql-*-BINARY-SHA256
  if [ -e "$1" ] || [ -L "$1" ]; then
    if [ "$#" -ne 1 ] || [ ! -f "$1" ] || [ -L "$1" ]; then
      printf 'binary rehearsal: invalid manifest in %s\n' "$dist_dir" >&2
      return 1
    fi
    binary_manifest=$1
    binary_version=${1##*/liblql-}
    binary_version=${binary_version%-BINARY-SHA256}
    binary_sdk=liblql-$binary_version-x86_64-linux-gnu.tar.gz
    binary_cli=clql-$binary_version-x86_64-linux-gnu.tar.gz
    if ! awk -v sdk="$binary_sdk" -v cli="$binary_cli" \
      '$2 != sdk && $2 != cli { exit 1 }' "$binary_manifest"; then
      printf 'binary rehearsal: invalid inventory in %s\n' "$binary_manifest" >&2
      return 1
    fi
  fi

  for payload in "$dist_dir"/liblql-*.tar.gz "$dist_dir"/clql-*.tar.gz \
    "$dist_dir"/liblql-*-CHECKSUMS "$dist_dir"/liblql-*-1.rockspec \
    "$dist_dir"/liblql-*-1.src.rock; do
    [ -e "$payload" ] || [ -L "$payload" ] || continue
    if [ -f "$payload" ] && [ ! -L "$payload" ] && lql_binary_owns "${payload##*/}"; then
      continue
    fi
    printf 'binary rehearsal: output contains an artifact outside the binary inventory: %s\n' \
      "$payload" >&2
    return 1
  done
}

lql_reset_binary_inventory() {
  for payload in "$binary_sdk" "$binary_cli"; do
    if [ -n "$payload" ] && lql_binary_owns "$payload"; then
      sh scripts/remove_path.sh "$dist_dir/$payload" || return 1
    fi
  done
  if [ -n "$binary_manifest" ]; then
    sh scripts/remove_path.sh "$binary_manifest"
  fi
}

lql_check_package_destinations() (
  for path do
    if [ -L "$path" ] || { [ -e "$path" ] && [ ! -f "$path" ]; }; then
      printf 'package: expected a regular file destination: %s\n' "$path" >&2
      exit 1
    fi
  done
)

lql_reset_release_inventory() {
  set -- "$dist_dir"/liblql-*.tar.gz "$dist_dir"/clql-*.tar.gz \
    "$dist_dir"/liblql-*-1.rockspec "$dist_dir"/liblql-*-1.src.rock \
    "$dist_dir"/liblql-*-CHECKSUMS
  lql_check_package_destinations "$@" || return 1
  rm -f -- "$@"
}

lql_write_package() (
  archive=$1
  checksums=$2
  archive_name=${archive##*/}
  lql_check_package_destinations "$archive" "$checksums" || exit 1
  pending=$(mktemp -d "$dist_dir/.package.XXXXXXXX")
  trap 'sh scripts/remove_path.sh "$pending"' EXIT

  sh scripts/create_tar_gz.sh "$package_stage" "$pending/$archive_name" "$3" || exit $?
  if [ "$4" = append ] && [ -f "$checksums" ]; then
    awk -v file="$archive_name" '$2 != file' "$checksums" >"$pending/checksums"
  fi
  (cd "$pending" && sha256sum "$archive_name") >>"$pending/checksums"

  # Record ownership before the archive becomes visible. A retry can reset
  # the inventory even if publishing the archive fails.
  mv -fT -- "$pending/checksums" "$checksums" || exit $?
  mv -fT -- "$pending/$archive_name" "$archive"
)
