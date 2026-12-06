#!/bin/sh
set -eu

if [ "$#" -ne 4 ]; then
  printf 'usage: %s <stage-dir> <version> <version-header> <rockspec>\n' "$0" >&2
  exit 2
fi

stage=$1
version=$2
version_header=$3
rockspec=$4
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)

sh "$root/scripts/remove_path.sh" "$stage"
set -- LICENSE README.md docs/liblql-self-contained-execution-spec.md \
  liblql-dev-1.rockspec.in include/lql/lql.h lua/bin/lql.lua lua/lql_core.c \
  lua/lql_lifetime.h lua/lql_callbacks.h lua/lql/init.lua
for path do
  mkdir -p "$(dirname -- "$stage/$path")"
  cp "$root/$path" "$stage/$path"
done
cp "$version_header" "$stage/include/lql/version.h"
cp "$rockspec" "$stage/liblql-$version-1.rockspec"
printf '%s\n' "$version" >"$stage/VERSION"
printf '%s\n' "$@" VERSION RELEASE_MANIFEST include/lql/version.h \
  "liblql-$version-1.rockspec" | LC_ALL=C sort >"$stage/RELEASE_MANIFEST"
