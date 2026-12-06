#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"
fail() { printf 'lifecycle version contract: %s\n' "$*" >&2; exit 1; }

refs=$(git for-each-ref --points-at HEAD --format='%(refname:short) %(objecttype) %(symref)' refs/tags)
tag=$(printf '%s\n' "$refs" | awk 'NF == 2 && $2 == "commit" && $1 ~ /^v[0-9]+\.[0-9]+\.[0-9]+$/ { print $1 }')
case "$tag" in
  "") expected=0.0.0; candidate=98.97.96 ;;
  *'
'*) fail 'multiple lightweight release tags on HEAD' ;;
  *) expected=${tag#v}; candidate=$expected ;;
esac
resolved=$(LQL_VERSION_OVERRIDE= sh scripts/print_release_version.sh)
[ "$resolved" = "$expected" ] || fail "expected $expected, found $resolved"
header=$(mktemp "$root/build/tmp/version-header.XXXXXXXX")
trap 'rm -- "$header"' EXIT
resolved=$(LQL_VERSION_OVERRIDE=98.97.96 cmake -DLQL_VERSION_HEADER="$header" -P cmake/PrintLqlVersion.cmake)
[ "$resolved" = "$candidate" ] || fail "expected $candidate with an override, found $resolved"
grep -Fxq "#define LQL_VERSION \"$candidate\"" "$header" ||
  fail "generated header did not report $candidate"
printf 'lifecycle version contract: checkout version %s and override result %s verified\n' "$expected" "$candidate"
