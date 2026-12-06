#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"
. scripts/package_output.sh
export LQL_DIST_DIR=${LQL_DIST_DIR:-$lql_source_rehearsal}
sh scripts/package_source.sh
sh scripts/package-verify.sh source
