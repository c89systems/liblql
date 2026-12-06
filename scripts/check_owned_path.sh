#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
no_symlinks=0
if [ "${1:-}" = --no-symlinks ]; then
  no_symlinks=1
  shift
fi
for path in "$@"; do
  [ -n "$path" ] || { printf '%s\n' 'output path: empty path' >&2; exit 1; }
  absolute=$(realpath -m -- "$path")
  if [ "$no_symlinks" = 1 ] && [ "$(realpath -ms -- "$path")" != "$absolute" ]; then
    printf 'output path: symlinked workspace: %s\n' "$path" >&2
    exit 1
  fi
  case "$absolute" in
    "$root/build"|"$root/build/"*|"$root/dist"|"$root/dist/"*|"$root/.cache"|"$root/.cache/"*) ;;
    *) printf 'output path: outside this checkout generated directories: %s\n' "$path" >&2; exit 1 ;;
  esac
done
