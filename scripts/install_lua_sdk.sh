#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
prefix=$1
sh "$root/scripts/check_owned_path.sh" --no-symlinks "$prefix"

# A warm CMake install may keep a destination symlink to its source. Prepare
# a clean payload and replace the owned entries without following old links.
mkdir -p "$root/build/tmp"
stage=$(mktemp -d "$root/build/tmp/lua-sdk-install.XXXXXXXX")
trap 'sh "$root/scripts/remove_path.sh" "$stage"' EXIT
CMAKE_INSTALL_MODE=COPY DESTDIR="$stage" cmake --install "$root/build/release" --prefix /sdk
mkdir -p "$prefix"
cp -a --remove-destination "$stage/sdk"/* "$prefix/"
