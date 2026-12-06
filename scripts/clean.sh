#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)
case "$root" in
  ""|/|"$HOME")
    printf '%s\n' "clean: refusing unsafe root: $root" >&2
    exit 1
    ;;
esac
case "${1:-all}" in
  all)
    set -- "$root/build" "$root/dist" "$root/.cache"
    ;;
  dist)
    set -- "$root/dist"
    ;;
  *)
    printf '%s\n' "clean: unsupported scope: $1" >&2
    exit 2
    ;;
esac

sh "$root/scripts/check_owned_path.sh" "$@"
owner=$(id -u)
for path do
  if [ -d "$path" ] && [ ! -L "$path" ]; then
    # Go module caches and other generated directories can be read-only.
    # Restore owner access before descending, leaving files and links alone.
    find -P "$path" -type d -uid "$owner" ! -perm -0700 -exec chmod u+rwx -- {} \;
  fi
done
sh "$root/scripts/remove_path.sh" "$@"
