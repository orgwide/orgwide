#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2026 Orgwide Contributors

set -euo pipefail

fail() {
  printf 'orgwide: %s: %s\n' "$dir" "$1" >&2
  exit 1
}

check_operations() {
  local marker
  for marker in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-apply \
                rebase-merge sequencer BISECT_START; do
    if [[ -e .git/$marker || -L .git/$marker ]]; then
      fail "operation in progress (.git/$marker)"
    fi
  done
}

dir=$1
cd -P -- "$dir"
if (($# == 1)); then
  check_operations
  exit 0
fi

branch=$2 base=$3 head=$4 number=$5 expected=$6 work=$7
git fetch --quiet --no-tags --no-prune --no-recurse-submodules --refmap= \
  origin "refs/pull/$number/head"
sha=$(git rev-parse --verify 'FETCH_HEAD^{commit}')
[[ $sha == "$expected" ]] || fail 'pull request head changed'
commits=$(git rev-list --parents --max-count=2 "$base..$sha")
[[ $commits =~ ^[0-9a-f]+[[:blank:]][0-9a-f]+$ ]] || exit 0

tree=$(git merge-tree --write-tree --no-messages --merge-base="$sha^" "$head" "$sha") || {
  status=$?
  ((status == 1)) || exit "$status"
  echo conflict
  exit 0
}

# Check the actual merge result, including ignored paths and symlink ancestors.
git diff-tree -r -z --name-only --no-renames --diff-filter=A "$head" "$tree" -- >"$work/added"
while IFS= read -r -d '' path; do
  current=.
  rest=$path
  while :; do
    current=$current/${rest%%/*}
    [[ -e $current || -L $current ]] || break
    if [[ -L $current || ! -d $current || ! -x $current || $rest != */* ]]; then
      printf -v quoted '%q' "$path"
      fail "local path would be overwritten: $quoted"
    fi
    rest=${rest#*/}
  done
done <"$work/added"

current=$(git rev-parse HEAD)
ref=$(git symbolic-ref HEAD)
changes=$(git status --porcelain --untracked-files=normal --ignore-submodules=none)
[[ $current == "$head" && $ref == "refs/heads/$branch" && -z $changes ]] ||
  fail 'checkout changed during automerge'
check_operations
before=$(git rev-parse 'HEAD^{tree}')
if [[ $tree == "$before" ]]; then
  echo empty
  exit 0
fi

if git -c rerere.enabled=false cherry-pick --signoff --empty=drop "$sha" >"$work/log" 2>&1; then
  after=$(git rev-parse HEAD)
  if [[ $after == "$head" ]]; then echo empty; else echo "$after"; fi
else
  status=$?
  if [[ -f .git/CHERRY_PICK_HEAD ]]; then
    pending=$(git rev-parse CHERRY_PICK_HEAD)
    after=$(git rev-parse HEAD)
    if [[ $pending == "$sha" && $after == "$head" ]]; then
      conflicts=$(git ls-files --unmerged)
      git cherry-pick --abort >&2
      if [[ $status == 1 && -n $conflicts ]]; then
        echo conflict
        exit 0
      fi
    fi
  fi
  cat "$work/log" >&2
  exit "$status"
fi
