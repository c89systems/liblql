#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)
cd "$root"
fail() { printf 'release commit: %s\n' "$*" >&2; exit 1; }
[ -z "${LQL_VERSION_OVERRIDE:-}" ] || fail 'unset LQL_VERSION_OVERRIDE before release'
[ -z "${LQL_RELEASE_TARGETS:-}" ] || fail 'unset LQL_RELEASE_TARGETS before release'
[ "$(realpath -m -- "${LQL_DIST_DIR:-dist}")" = "$root/dist" ] ||
  fail 'final release output must be dist in this checkout'
branch=$(git symbolic-ref --quiet --short HEAD) || fail 'check out the default branch before release'
default=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD) || default=origin/trunk
default=${default#origin/}
[ "$branch" = "$default" ] || fail "release must run on $default, not $branch"
status=$(git status --porcelain=v1 -uall) || fail 'cannot inspect worktree status'
[ -z "$status" ] || fail 'worktree must be clean, including untracked files'
version=$(sh "$root/scripts/print_release_version.sh") || fail 'cannot resolve an unambiguous release version'
tag=v$version
git symbolic-ref --quiet "refs/tags/$tag" >/dev/null 2>&1 && fail 'release tag must not be symbolic'
[ "$(git cat-file -t "refs/tags/$tag" 2>/dev/null)" = commit ] || fail 'HEAD requires an exact lightweight vX.Y.Z release tag'
[ "$(git rev-parse "refs/tags/$tag")" = "$(git rev-parse HEAD)" ] || fail 'release tag must point at HEAD'
git verify-commit HEAD || fail 'HEAD must have a verified signature before release'
printf 'release commit: verified %s on %s\n' "$tag" "$branch"
