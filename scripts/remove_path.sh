#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
sh "$root/scripts/check_owned_path.sh" "$@"

for path in "$@"; do
  if [ ! -e "$path" ] && [ ! -L "$path" ]; then
    continue
  fi
  if [ -d "$path" ] && [ ! -L "$path" ]; then
    find "$path" -depth -delete
  else
    rm -- "$path"
  fi
done
