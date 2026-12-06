#!/bin/sh

lql_linux_release_targets='x86_64-linux-gnu x86_64-linux-musl aarch64-linux-gnu aarch64-linux-musl armhf-linux-gnu armhf-linux-musl'
lql_darwin_release_target=arm64-apple-darwin
lql_source_stage=${LQL_SOURCE_PACKAGE_BUILD_DIR:-build/package-source}
lql_source_rehearsal=${LQL_SOURCE_REHEARSAL_DIR:-build/package-source-rehearsal}
lql_lua_stage=${LQL_LUA_PACKAGE_BUILD_DIR:-build/package-lua}
lql_lua_rehearsal=${LQL_LUA_REHEARSAL_DIR:-build/package-lua-rehearsal}

# Select the output contract before a packager prepares tools or stages files.
lql_package_output() {
  CDPATH= cd -P -- "$root" || return 1
  root=$PWD
  release_output=${LQL_DIST_DIR:-dist}
  release_dir=$(realpath -m -- "$release_output") || return 1
  dist_dir=$release_dir
  binary_output=${LQL_BINARY_PACKAGE_DIR:-build/package-binary}
  binary_dir=$(realpath -m -- "$binary_output")
  package_stage=build/package
  release_stage=$(realpath -m -- "$package_stage")
  package_scope=$1
  checksum_suffix=CHECKSUMS
  if lql_paths_overlap "$binary_dir" "$release_dir"; then
    printf 'binary rehearsal: %s overlaps release output %s\n' "$binary_output" "$release_output" >&2
    return 1
  fi
  if lql_paths_overlap "$binary_dir" "$release_stage"; then
    printf 'binary rehearsal: %s overlaps release staging %s\n' "$binary_output" "$release_stage" >&2
    return 1
  fi
  if lql_paths_overlap "$release_dir" "$release_stage"; then
    printf 'package: release output %s overlaps staging %s\n' "$release_output" "$release_stage" >&2
    return 1
  fi
  case "$1" in
    release)
      for manifest in "$dist_dir"/liblql-*-BINARY-SHA256 "$dist_dir"/liblql-*-SELECTED-SHA256; do
        if [ -e "$manifest" ] || [ -L "$manifest" ]; then
          printf 'package: release output contains a rehearsal manifest: %s\n' "$manifest" >&2
          return 1
        fi
      done
      ;;
    selected)
      case "$release_dir" in
        "$root/build/"*) ;;
        *) printf '%s\n' 'package matrix: selected targets need a dedicated LQL_DIST_DIR under build/' >&2; return 1 ;;
      esac
      checksum_suffix=SELECTED-SHA256
      lql_check_rehearsal_inventory selected || return 1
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
      package_stage=$dist_dir/stage
      if [ "${2:-}" = writable ]; then
        lql_check_package_workspace "$package_stage" || return 1
      fi
      lql_check_package_workspace "$dist_dir/verify" || return 1
      checksum_suffix=BINARY-SHA256
      lql_check_rehearsal_inventory binary || return 1
      ;;
    *) printf 'package: unknown output scope: %s\n' "$1" >&2; return 1 ;;
  esac
  sh "$root/scripts/check_owned_path.sh" "$dist_dir" || return 1
  lql_check_package_native_workspaces "$dist_dir" || return 1
  lql_check_package_directory "$dist_dir" "${2:-}"
}

lql_paths_overlap() {
  case "$1/" in "$2/"*) return 0 ;; esac
  case "$2/" in "$1/"*) return 0 ;; esac
  return 1
}

lql_check_package_native_workspaces() (
  workspace=$(realpath -m -- "$1") || exit 1
  for directory in release lua-sdk debug-lua; do
    native=$(realpath -m -- "$root/build/$directory") || exit 1
    if lql_paths_overlap "$workspace" "$native"; then
      printf 'package: path overlaps a native SDK or Lua workspace (%s): %s\n' "$native" "$1" >&2
      exit 1
    fi
  done
)

lql_release_artifact_names() (
  version=$1
  shift
  lql_source_artifact_names source "$version"
  lql_source_artifact_names lua "$version"
  for target do
    printf '%s\n' "liblql-$version-$target.tar.gz" "clql-$version-$target.tar.gz"
  done
)

lql_source_artifact_names() {
  case "$1" in
    source) printf '%s\n' "liblql-$2.tar.gz" ;;
    lua) printf '%s\n' "liblql-lua-$2.tar.gz" "liblql-$2-1.rockspec" "liblql-$2-1.src.rock" ;;
  esac
}

lql_package_toolchain_status() (
  if ! description=$("$root/scripts/cpkt-toolchains.sh" discover "$1"); then
    printf 'package: toolchain discovery failed for %s\n' "$1" >&2
    exit 1
  fi
  status=$(printf '%s\n' "$description" | sed -n 's/^status=//p')
  case "$status" in
    ready|missing) printf '%s\n' "$status" ;;
    *) printf 'package: invalid toolchain discovery status for %s\n' "$1" >&2; exit 1 ;;
  esac
)

lql_release_manifest_is_complete() (
  manifest=$1
  version=${manifest##*/liblql-}
  version=${version%-CHECKSUMS}
  printf '%s\n' "$version" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || exit 1
  listed=$(awk '{print $2}' "$manifest" | LC_ALL=C sort)
  if [ "$listed" = "$(lql_release_artifact_names "$version" $lql_linux_release_targets \
    "$lql_darwin_release_target" | LC_ALL=C sort)" ]; then
    exit 0
  fi
  [ "$listed" = "$(lql_release_artifact_names "$version" $lql_linux_release_targets | LC_ALL=C sort)" ] || exit 1
  status=$(lql_package_toolchain_status "$lql_darwin_release_target") || exit 1
  [ "$status" = missing ]
)

lql_package_manifest() (
  set -- "$dist_dir"/liblql-*-"$checksum_suffix"
  if [ "$#" -ne 1 ] || [ ! -f "$1" ] || [ -L "$1" ]; then
    printf 'package: expected exactly one %s manifest in %s\n' "$checksum_suffix" "$dist_dir" >&2
    exit 1
  fi
  printf '%s\n' "$1"
)

lql_validate_checksum_records() {
  if ! awk '
    length($1) != 64 || $1 !~ /^[[:xdigit:]]+$/ || $2 !~ /^[a-zA-Z0-9][a-zA-Z0-9._-]*$/ ||
      NF != 2 || $0 != $1 "  " $2 || seen[$2]++ { exit 1 }
    END { if (NR == 0) exit 1 }
  ' "$1"; then
    printf 'package: improperly formatted checksum record in %s\n' "$1" >&2
    return 1
  fi
}

lql_verify_package_manifest() (
  manifest=$1
  lql_validate_checksum_records "$manifest" || exit 1
  listed=$({ printf 'f %s\n' "${manifest##*/}"; awk '{print "f " $2}' "$manifest"; } | LC_ALL=C sort)
  artifacts=$(find "$dist_dir" -mindepth 1 -maxdepth 1 \
    \( -name 'liblql-*.tar.gz' -o -name 'clql-*.tar.gz' -o \
       -name 'liblql-*-1.rockspec' -o -name 'liblql-*-1.src.rock' -o \
       -name 'liblql-*-CHECKSUMS' -o -name 'liblql-*-BINARY-SHA256' -o \
       -name 'liblql-*-SELECTED-SHA256' \) \
    -printf '%y %f\n' | LC_ALL=C sort)
  if [ "$listed" != "$artifacts" ]; then
    printf 'package verify: checksum manifest does not match release artifacts\n' >&2
    printf 'listed:\n%s\nartifacts:\n%s\n' "$listed" "$artifacts" >&2
    exit 1
  fi
  CDPATH= cd -- "$dist_dir" || exit 1
  sha256sum --strict --quiet -c -- "${manifest##*/}" >&2
)

lql_lua_runner_uses_sdk() {
  lql_lua_runner_trace=
  [ -x "$1" ] || return 1
  lql_requested_library=$(readlink -e -- "$2/lib/liblql.so.0") || return 1
  lql_lua_runner_trace=$(LD_TRACE_LOADED_OBJECTS=1 "$1") || return 1
  lql_loaded_library=$(printf '%s\n' "$lql_lua_runner_trace" |
    sed -n 's/^[[:space:]]*liblql\.so\.0 => \(.*\) (0x[[:xdigit:]]*)$/\1/p' | sed -n '1p')
  [ -n "$lql_loaded_library" ] && [ "$(readlink -e -- "$lql_loaded_library")" = "$lql_requested_library" ]
}

lql_check_lua_package_prerequisites() {
  sdk_prefix=$1/build/lua-sdk
  lua_include=$(sed -n 's/^LQL_LUA_INCLUDE_DIR:INTERNAL=//p' "$1/build/debug-lua/CMakeCache.txt" 2>/dev/null) ||
    lua_include=
  lua_runner=$1/build/debug-lua/lql_lua_runner
  if [ ! -f "$lua_include/lua.h" ] || [ ! -x "$lua_runner" ] ||
     [ ! -f "$sdk_prefix/lib/liblql.so.0" ] || [ ! -f "$sdk_prefix/include/lql/lql.h" ]; then
    printf '%s\n' 'package verify: prepare native Lua prerequisites with make build-debug-lua' >&2
    return 1
  fi
  lql_link_library=$(readlink -e -- "$sdk_prefix/lib/liblql.so") || lql_link_library=
  if [ "$lql_link_library" != "$(readlink -e -- "$sdk_prefix/lib/liblql.so.0")" ]; then
    printf '%s\n' 'package verify: Lua SDK linker entry liblql.so must resolve to liblql.so.0. Run make build-debug-lua.' >&2
    return 1
  fi
  if ! grep -Fxq "#define LQL_VERSION \"$2\"" "$sdk_prefix/include/lql/version.h"; then
    printf 'package verify: prepare the native Lua SDK for %s with make build-debug-lua\n' "$2" >&2
    return 1
  fi
  if ! lql_lua_runner_uses_sdk "$lua_runner" "$sdk_prefix"; then
    printf '%s\n' 'package verify: Lua runner does not load the prepared native SDK. Run make build-debug-lua.' >&2
    return 1
  fi
}

lql_ninja_target_is_current() (
  plan=$(LC_ALL=C ninja -C "$1" -n "$2") || exit 1
  printf '%s\n' "$plan" | grep -Fxq 'ninja: no work to do.'
)

lql_check_selected_lua_freshness() (
  release="$1/build/release"
  debug_lua="$1/build/debug-lua"
  sdk="$1/build/lua-sdk"
  if ! lql_ninja_target_is_current "$release" lql_shared ||
     ! cmp -s "$release/liblql.so.0" "$sdk/lib/liblql.so.0" ||
     ! cmp -s "$release/generated/include/lql/version.h" "$sdk/include/lql/version.h" ||
     ! cmp -s "$1/include/lql/lql.h" "$sdk/include/lql/lql.h" ||
     ! lql_ninja_target_is_current "$debug_lua" lql_lua_runner; then
    printf '%s\n' 'package verify: native Lua prerequisites are stale. Run make build-debug-lua before selecting targets.' >&2
    exit 1
  fi
  if ! sh "$1/scripts/check_development_runtime.sh" --lua-runner; then
    printf '%s\n' 'package verify: prepare the SDK and runner with make build-debug-lua using the pinned Bootlin toolchain.' >&2
    exit 1
  fi
)

lql_check_release_package_output() (
  for rehearsal in "$lql_source_rehearsal" "$lql_lua_rehearsal"; do
    if lql_paths_overlap "$release_dir" "$(realpath -m -- "$rehearsal")"; then
      printf 'package: output overlaps standalone rehearsal: %s\n' "$rehearsal" >&2
      exit 1
    fi
  done
  # Standalone manifests in custom build directories contain source payloads
  # alone. A partial matrix starts with a binary package in its manifest.
  case "$release_dir" in
    "$root/build/"*) ;;
    *) exit 0 ;;
  esac
  for manifest in "$release_dir"/liblql-*-CHECKSUMS; do
    [ -f "$manifest" ] || continue
    if awk '
      $2 ~ /^(liblql|clql)-[0-9]+\.[0-9]+\.[0-9]+-[[:alnum:]_-]+\.tar\.gz$/ { binary = 1 }
      END { exit !binary }
    ' "$manifest"; then
      continue
    fi
    printf 'package: output contains a standalone rehearsal manifest: %s\n' "$manifest" >&2
    exit 1
  done
)

lql_source_package_output() {
  check_only=0
  source_scope=$3
  case "$3" in
    --check-inputs) check_only=1; source_scope=release ;;
    release|selected) ;;
    *) printf 'package: unsupported source package scope: %s\n' "$3" >&2; return 1 ;;
  esac
  if [ "$source_scope" = selected ] && [ "$checksum_mode" != append ]; then
    printf '%s\n' 'selected rehearsal: stage the matrix before appending source artifacts' >&2
    return 1
  fi
  if [ "$checksum_mode" != append ]; then
    LQL_DIST_DIR=${LQL_DIST_DIR:-$1}
  fi
  lql_package_output "$source_scope" writable || return 1
  if [ "$source_scope" = selected ] && [ -z "$rehearsal_manifest" ]; then
    printf '%s\n' 'selected rehearsal: stage the matrix before appending source artifacts' >&2
    return 1
  fi
  if [ "$checksum_mode" = append ]; then
    if [ "$source_scope" = release ]; then
      lql_check_release_package_output
    fi
  else
    case "$release_dir" in
      "$root/build/"*) ;;
      *) printf '%s\n' 'package: standalone source packaging requires LQL_DIST_DIR under build/' >&2; return 1 ;;
    esac
    package_scope=$2
    lql_check_rehearsal_inventory "$package_scope"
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
    lql_check_package_directory "$scratch" writable || exit 1
  done
)

lql_check_package_directory() (
  existing=$1
  while [ ! -e "$existing" ]; do
    existing=$(dirname -- "$existing")
  done
  if [ ! -d "$existing" ]; then
    printf 'package: expected a directory at %s for %s\n' "$existing" "$1" >&2
    exit 1
  fi
  if [ "${2:-}" = writable ] && { [ ! -w "$existing" ] || [ ! -x "$existing" ]; }; then
    printf 'package: need a writable, searchable directory at %s for %s\n' "$existing" "$1" >&2
    exit 1
  fi
)

lql_check_package_workspace() (
  workspace=$(realpath -m -- "$1")
  sh "$root/scripts/check_owned_path.sh" --no-symlinks "$1" || exit 1
  case "$workspace" in
    "$root/build/"*) ;;
    *) printf 'package: workspace must be under build/: %s\n' "$1" >&2; exit 1 ;;
  esac
  lql_check_package_native_workspaces "$workspace" || exit 1
  lql_check_package_directory "$workspace" writable || exit 1
  if [ -d "$workspace" ]; then
    existing_manifest=$(find "$workspace" \
      \( -name 'liblql-*-CHECKSUMS' -o -name 'liblql-*-BINARY-SHA256' \
         -o -name 'liblql-*-SELECTED-SHA256' \) -print -quit) || exit 1
    if [ -n "$existing_manifest" ]; then
      printf 'package: workspace contains a package manifest: %s\n' "$existing_manifest" >&2
      exit 1
    fi
  fi
)

lql_check_package_verification_workspace() (
  lql_check_package_staging "${LQL_PACKAGE_VERIFY_DIR:-build/package-verify}"
)

lql_check_package_staging() {
  lql_check_package_scratch "$@" || return 1
  for workspace do
    lql_check_package_workspace "$workspace" || return 1
  done
}

lql_rehearsal_owns() {
  [ -n "$rehearsal_manifest" ] &&
    awk -v name="$1" '$2 == name { found = 1 } END { exit !found }' "$rehearsal_manifest"
}

lql_check_rehearsal_inventory() {
  rehearsal_kind=$1
  rehearsal_manifest=
  set -- "$dist_dir"/liblql-*-$checksum_suffix
  if [ -e "$1" ] || [ -L "$1" ]; then
    if [ "$#" -ne 1 ] || [ ! -f "$1" ] || [ -L "$1" ]; then
      printf '%s rehearsal: invalid manifest in %s\n' "$rehearsal_kind" "$dist_dir" >&2
      return 1
    fi
    rehearsal_manifest=$1
    rehearsal_version=${1##*/liblql-}
    rehearsal_version=${rehearsal_version%-"$checksum_suffix"}
    if ! expr "$rehearsal_version" : '[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*$' >/dev/null; then
      printf '%s rehearsal: invalid manifest version: %s\n' "$rehearsal_kind" "$rehearsal_manifest" >&2
      return 1
    fi
    case "$rehearsal_kind" in
      binary)
        allowed=$(printf '%s\n' "liblql-$rehearsal_version-x86_64-linux-gnu.tar.gz" \
          "clql-$rehearsal_version-x86_64-linux-gnu.tar.gz")
        ;;
      selected)
        allowed=$(lql_release_artifact_names "$rehearsal_version" \
          $lql_linux_release_targets "$lql_darwin_release_target")
        ;;
      source|lua) allowed=$(lql_source_artifact_names "$rehearsal_kind" "$rehearsal_version") ;;
    esac
    if ! lql_validate_checksum_records "$rehearsal_manifest" || ! awk -v allowed="$allowed" '
      BEGIN { n = split(allowed, names, "\n"); for (i = 1; i <= n; i++) owned[names[i]] = 1 }
      !($2 in owned) { exit 1 }
    ' "$rehearsal_manifest"; then
      printf '%s rehearsal: invalid inventory in %s\n' "$rehearsal_kind" "$rehearsal_manifest" >&2
      return 1
    fi
  fi

  for payload in "$dist_dir"/liblql-*.tar.gz "$dist_dir"/clql-*.tar.gz \
    "$dist_dir"/liblql-*-BINARY-SHA256 "$dist_dir"/liblql-*-SELECTED-SHA256 \
    "$dist_dir"/liblql-*-CHECKSUMS "$dist_dir"/liblql-*-1.rockspec \
    "$dist_dir"/liblql-*-1.src.rock; do
    [ -e "$payload" ] || [ -L "$payload" ] || continue
    [ "$payload" != "$rehearsal_manifest" ] || continue
    if [ -f "$payload" ] && [ ! -L "$payload" ] && lql_rehearsal_owns "${payload##*/}"; then
      continue
    fi
    printf '%s rehearsal: output contains an artifact outside its inventory: %s\n' \
      "$rehearsal_kind" "$payload" >&2
    return 1
  done
}

lql_reset_rehearsal_inventory() (
  [ -n "$rehearsal_manifest" ] || exit 0
  awk '{print $2}' "$rehearsal_manifest" | while IFS= read -r payload; do
    rm -f -- "$dist_dir/$payload" || exit 1
  done || exit 1
  rm -f -- "$rehearsal_manifest"
)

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
  checksums=$1
  mode=$2
  shift 2
  pending=$(mktemp -d "$dist_dir/.package.XXXXXXXX")
  trap 'sh scripts/remove_path.sh "$pending"' EXIT

  for archive do
    sh scripts/create_tar_gz.sh "$package_stage" "$pending/$archive" "${archive%.tar.gz}" || exit $?
  done
  lql_publish_package_files "$pending" "$checksums" "$mode" "$@"
)

lql_publish_package_files() (
  pending=$1
  checksums=$2
  mode=$3
  shift 3
  lql_check_package_destinations "$checksums" || exit 1
  if [ "$checksum_suffix" = SELECTED-SHA256 ] && [ "$mode" = append ] && [ ! -f "$checksums" ]; then
    printf 'selected rehearsal: missing matching manifest for append: %s\n' "$checksums" >&2
    exit 1
  fi
  for artifact do
    lql_check_package_destinations "$dist_dir/$artifact" || exit 1
  done
  if [ "$mode" = append ] && [ -f "$checksums" ]; then
    awk -v files="$*" '
      BEGIN { n = split(files, names, " "); for (i = 1; i <= n; i++) replace[names[i]] = 1 }
      !($2 in replace)
    ' "$checksums" >"$pending/checksums" || exit 1
  fi
  (cd "$pending" && sha256sum -- "$@") >>"$pending/checksums" || exit 1

  if [ "$mode" != append ]; then
    if [ "$package_scope" = release ]; then
      lql_reset_release_inventory || exit 1
    else
      lql_reset_rehearsal_inventory || exit 1
    fi
  fi
  # Record ownership before the archive becomes visible. A retry can reset
  # the inventory even if publishing the archive fails.
  mv -fT -- "$pending/checksums" "$checksums" || exit $?
  for artifact do
    mv -fT -- "$pending/$artifact" "$dist_dir/$artifact" || exit $?
  done
)
