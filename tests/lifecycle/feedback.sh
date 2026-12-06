#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd -P)
cd "$root"
work=$(mktemp -d "$root/build/tmp/packaging.XXXXXXXX")
trap 'sh scripts/remove_path.sh "$work"' EXIT
fail() { printf 'packaging contract: %s\n' "$*" >&2; exit 1; }

expect_failure() {
  diagnostic=$1
  shift
  if "$@" >"$work/result" 2>&1 || ! grep -Fq "$diagnostic" "$work/result"; then
    cat "$work/result" >&2
    fail "expected $diagnostic from $*"
  fi
}

source_dist=$work/source
mkdir "$source_dist"
printf 'source fixture\n' >"$source_dist/liblql-0.4.1.tar.gz"
(cd "$source_dist" && sha256sum liblql-0.4.1.tar.gz >liblql-0.4.1-CHECKSUMS)
for producer in package_source package_lua; do
  expect_failure 'standalone rehearsal manifest' env LQL_DIST_DIR="$source_dist" \
    LQL_PACKAGE_CHECKSUM_MODE=append sh "scripts/$producer.sh"
done
test "$(find "$source_dist" -mindepth 1 | wc -l)" -eq 2 || fail 'append changed standalone output'
LQL_DIST_DIR="$source_dist" sh scripts/package-verify.sh checksums
printf 'modified\n' >>"$source_dist/liblql-0.4.1.tar.gz"
expect_failure 'liblql-0.4.1.tar.gz: FAILED' env LQL_DIST_DIR="$source_dist" sh scripts/package-verify.sh checksums

expect_failure 'dedicated LQL_DIST_DIR under build/' env LQL_DIST_DIR=dist \
  LQL_RELEASE_TARGETS=x86_64-linux-gnu sh scripts/package_matrix.sh --check-inputs
expect_failure 'unknown target' env LQL_DIST_DIR="$work/selected" \
  LQL_RELEASE_TARGETS=unknown sh scripts/package_matrix.sh --check-inputs
expect_failure 'requires the release inventory in dist/' env LQL_DIST_DIR="$work/selected" \
  sh scripts/print_release_uploads.sh --complete

binary_dist=$work/binary
mkdir "$binary_dist"
printf 'blocking file\n' >"$binary_dist/verify"
expect_failure 'expected a directory' env LQL_BINARY_PACKAGE_DIR="$binary_dist" \
  sh scripts/package.sh x86_64-linux-gnu binary
test "$(find "$binary_dist" -mindepth 1 | wc -l)" -eq 1 || fail 'preflight created binary output'

readonly_dist=$work/readonly
mkdir -m 500 "$readonly_dist"
if [ ! -w "$readonly_dist" ]; then
  expect_failure 'need a writable, searchable directory' env LQL_DIST_DIR="$readonly_dist" \
    LQL_RELEASE_TARGETS= sh scripts/package_matrix.sh --check-inputs
fi
chmod 700 "$readonly_dist"

cleanup_fixture=$work/cleanup
mkdir -p "$cleanup_fixture/scripts" "$cleanup_fixture/build/go/example@v1" \
  "$cleanup_fixture/dist" "$cleanup_fixture/.cache"
for script in clean check_owned_path remove_path; do
  cp "scripts/$script.sh" "$cleanup_fixture/scripts/"
done
touch "$cleanup_fixture/build/go/example@v1/module.go" "$cleanup_fixture/.cache/.hidden"
chmod 500 "$cleanup_fixture/build/go/example@v1"
sh "$cleanup_fixture/scripts/clean.sh"
for path in build dist .cache; do
  test ! -e "$cleanup_fixture/$path" || fail "clean left $path"
done
printf 'packaging contract: checked ownership, checksums, input failures and full cleanup\n'
