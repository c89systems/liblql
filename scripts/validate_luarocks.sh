#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
. "$root/scripts/package_output.sh"
export LQL_DIST_DIR=${LQL_DIST_DIR:-$lql_lua_rehearsal}
exec "$root/scripts/package-verify.sh" lua
