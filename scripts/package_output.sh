#!/bin/sh

# Select the output contract before a packager prepares tools or stages files.
lql_package_output() {
  dist_dir=${LQL_DIST_DIR:-dist}
  package_stage=build/package
  checksum_suffix=CHECKSUMS
  case "$1" in
    release) ;;
    binary)
      release_dir=$(realpath -m -- "$dist_dir")
      dist_dir=${LQL_BINARY_PACKAGE_DIR:-build/package-binary}
      binary_dir=$(realpath -m -- "$dist_dir")
      case "$binary_dir" in
        "$root/build/"*) ;;
        *)
          printf 'binary rehearsal: output must be under build/: %s\n' "$dist_dir" >&2
          return 1
          ;;
      esac
      case "$binary_dir/" in
        "$release_dir/"*) lql_package_overlap "$release_dir"; return 1 ;;
      esac
      case "$release_dir/" in
        "$binary_dir/"*) lql_package_overlap "$release_dir"; return 1 ;;
      esac
      if [ -L "$dist_dir/stage" ] || [ -L "$dist_dir/verify" ]; then
        printf 'binary rehearsal: stage and verify must be local directories in %s\n' "$dist_dir" >&2
        return 1
      fi
      package_stage=$dist_dir/stage
      checksum_suffix=BINARY-SHA256
      ;;
    *) printf 'package: unknown output scope: %s\n' "$1" >&2; return 1 ;;
  esac
  sh "$root/scripts/check_owned_path.sh" "$dist_dir"
}

lql_package_overlap() {
  printf 'binary rehearsal: %s overlaps release output %s\n' "$dist_dir" "$1" >&2
}
