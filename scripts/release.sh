#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors

set -euo pipefail

die() {
  printf 'release: %s\n' "$*" >&2
  exit 1
}

clean() {
  local changes
  changes=$(git status --porcelain --untracked-files=normal)
  [[ -z $changes ]] || die 'working tree is not clean'
}

newer() {
  [[ $1 != "$2" && $(printf '%s\n' "$1" "$2" | sort -V | tail -1) == "$1" ]]
}

next=${VERSION:-}
cargo=${CARGO:-cargo}
make=${MAKE:-make}
for tool in git "$cargo" "$make" awk mktemp sort tail; do
  command -v "$tool" >/dev/null || die "missing command: $tool"
done

component='(0|[1-9][0-9]*)'
pattern="^${component}[.]${component}[.]${component}$"
[[ $next =~ $pattern ]] || die 'usage: make release VERSION=X.Y.Z'
git symbolic-ref --quiet HEAD >/dev/null || die 'HEAD is detached'
[[ $(git rev-parse --is-shallow-repository) == false ]] || die 'fetch the full history first'
clean
head=$(git rev-parse HEAD)
[[ -z $(git tag --list "$next") ]] || die "tag $next already exists"
current=$(awk -F '"' '/^version = "/ { print $2 }' Cargo.toml)
[[ $current =~ $pattern ]] || die 'invalid version in Cargo.toml'
previous=$(git tag --list --sort=-v:refname |
  awk -v pattern="$pattern" '!found && $0 ~ pattern { print; found = 1 }')
if [[ -z $previous ]]; then
  [[ $next == 0.1.0 && $current == "$next" ]] ||
    die 'the first release must be 0.1.0, as in Cargo.toml'
  range=$head
else
  git merge-base --is-ancestor "refs/tags/$previous^{commit}" HEAD ||
    die "previous release $previous is not an ancestor of HEAD"
  newer "$next" "$previous" || die "$next must be newer than $previous"
  [[ $next == "$current" ]] || newer "$next" "$current" ||
    die "$next is older than Cargo.toml"
  range="refs/tags/$previous..$head"
fi
history=(git log --no-merges --no-show-signature --no-decorate --no-notes --no-color)
log=$("${history[@]}" --format='- %s (%an)' "$range" --)
[[ -n $log ]] || die 'no changes since the previous release'
authors=$("${history[@]}" --format='- %an' "$range" -- | LC_ALL=C sort -u)

bumped=0
if [[ $next != "$current" ]]; then
  # Check signing before changing either manifest.
  probe="orgwide-signing-check-$$"
  git tag -s "$probe" -m 'signing check'
  git tag -d "$probe" >/dev/null

  tmp=$(mktemp .Cargo.toml.XXXXXXXX)
  cleanup() {
    rm -f "$tmp"
    if ((bumped)) && [[ $(git rev-parse HEAD) == "$head" ]]; then
      git restore --source="$head" --staged --worktree -- Cargo.toml Cargo.lock
    fi
  }
  trap cleanup EXIT
  awk -v ver="$next" '/^version = "/ { $0 = "version = \"" ver "\"" } { print }' Cargo.toml >"$tmp"
  chmod 644 "$tmp"
  mv "$tmp" Cargo.toml
  bumped=1
  "$cargo" update --workspace --offline
fi
"$make" ci
[[ $(git rev-parse HEAD) == "$head" ]] || die 'HEAD changed during validation'
if ((bumped)); then
  git commit -s -m "orgwide: Release $next" -- Cargo.toml Cargo.lock
  bumped=0
fi
clean
git tag -s "$next" -F - <<NOTES
Orgwide $next

$log

Authors

$authors
NOTES
