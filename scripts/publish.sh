#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2027 Orgwide Contributors

set -euo pipefail

source scripts/platforms.sh
export GH_HOST=github.com LC_ALL=C
repo=orgwide/orgwide
api=repos/$repo
GH=${GH:-gh}
NODE=${NODE:-node}
CARGO=${CARGO:-cargo}

die() {
  printf 'publish: %s\n' "$1" >&2
  exit 1
}

for tool in git shasum cmp mktemp jq tar "$GH" "$NODE" "$CARGO" "${NPM:-npm}"; do
  command -v "$tool" >/dev/null || die "missing command: $tool"
done
status=$(git status --porcelain)
[[ -z $status ]] || die 'working tree is not clean'
package=$("$CARGO" pkgid --locked -p orgwide)
current=${package##*[@#]}
version=${VERSION:-$current}
[[ $version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die 'expected VERSION=X.Y.Z'
ref=refs/tags/$version
tag=$(git rev-parse --verify "$ref")
git verify-tag "$tag"
commit=$(git rev-parse "$tag^{commit}")
mode=check
if [[ $version == 0.1.0 ]]; then
  [[ $tag == 006af618ffcd36cbc5cc5c1e0674e717abe6c2f1 ]] || die 'wrong 0.1.0 tag'
  mode=legacy
else
  [[ $current == "$version" && $(git rev-parse HEAD) == "$commit" ]] ||
    die "expected a checkout of $version"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/orgwide-publish.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
assets=()
stage() {
  local name=$1 src=artifacts/$1
  [[ -f $src && -s $src && ! -L $src ]] || die "missing or invalid $src"
  cp "$src" "$work/"
  assets+=("$name")
}

for platform in "${platforms[@]}"; do
  suffix=tar.gz
  if [[ $platform == linux-* ]]; then suffix=AppImage; fi
  file=orgwide-$version-$platform.$suffix
  stage "$file"
  stage "$file.sha256"
  stage "$file.commit"
  printf '%s\n' "$commit" | cmp -s - "$work/$file.commit" || die "wrong commit: $file"
  (cd "$work" && shasum -a 256 "$file" | cmp -s - "$file.sha256") || die "wrong checksum: $file"
done
if [[ $mode == legacy ]]; then
  # Pin the five original archives, including the files not shipped through npm.
  digest=$(cat "$work/"*.sha256 | shasum -a 256)
  [[ ${digest%% *} == d4d393305b45f5951ce28e7a6542d5347a86852e83e4827e94cfa40c5638a703 ]] ||
    die 'expected the original 0.1.0 artifacts'
fi
for platform in "${platforms[@]}" ''; do
  file=orgwide-orgwide${platform:+-$platform}-$version.tgz
  stage "$file"
  if [[ $mode == legacy ]]; then
    # The original npm pack step did not write checksum files.
    (cd "$work" && shasum -a 256 "$file" >"$file.sha256")
    assets+=("$file.sha256")
  else
    stage "$file.sha256"
  fi
done
(cd "$work" && shasum -a 256 "${assets[@]}") | jq -Rn '
  [inputs | split("  ") | {key: .[1], value: ("sha256:" + .[0])}] | from_entries
' >"$work/expected.json"

check_tag() {
  local remote
  remote=$("$GH" api "$api/git/ref/tags/$version" --jq .object.sha)
  [[ $remote == "$tag" ]] || die "GitHub tag $version differs from the signed tag"
}

release_id() {
  "$GH" api --paginate --slurp "$api/releases?per_page=100" |
    jq -er --arg v "$version" 'add | map(select(.tag_name == $v)) |
      if length > 1 then error("multiple releases for " + $v)
      elif length == 0 then 0 else .[0].id end'
}

inspect_release() {
  "$GH" api "$api/releases/$id" | jq -e --arg v "$version" \
    --slurpfile expected "$work/expected.json" '
    if .tag_name != $v or .prerelease != false or (.draft | type) != "boolean" then
      error("unexpected release for " + $v)
    elif any(.assets[]; .state != "uploaded" or .digest == null or
                         .digest != $expected[0][.name]) then
      error("unexpected, incomplete or mismatched release asset")
    else {draft, missing: (($expected[0] | keys) - [.assets[].name])} end
  ' >"$work/state.json"
}

check_tag
pending=false
"$NODE" scripts/publish-npm.mjs "$mode" "$version" "$work" "$commit" || {
  rc=$?
  [[ $mode == check && $rc == 2 ]] || exit "$rc"
  pending=true
}

id=$(release_id)
if [[ $id == 0 ]]; then
  git for-each-ref --format='%(contents:subject)%0a%0a%(contents:body)' "$ref" >"$work/notes"
  "$GH" release create "$version" --repo "$repo" --verify-tag --draft \
    --notes-file "$work/notes" --title "Orgwide $version"
  id=$(release_id)
fi
[[ $id =~ ^[1-9][0-9]*$ ]] || die 'invalid GitHub release ID'
inspect_release
if jq -e '.draft == false' "$work/state.json" >/dev/null; then
  [[ $pending == false ]] || die 'published release is missing npm packages'
  jq -e '.missing == []' "$work/state.json" >/dev/null || die 'incomplete published release'
  exit 0
fi
missing=$(jq -r '.missing[]' "$work/state.json")
if [[ -n $missing ]]; then
  upload=()
  while IFS= read -r name; do upload+=("$work/$name"); done <<<"$missing"
  "$GH" release upload "$version" --repo "$repo" "${upload[@]}"
  inspect_release
  jq -e '.draft and .missing == []' "$work/state.json" >/dev/null || die 'incomplete draft'
fi

check_tag
if [[ $pending == true ]]; then
  digest=$(cat "$work/"*.tgz.sha256 | shasum -a 256)
  run=$("$GH" api "$api/actions/workflows/publish-npm.yml/dispatches" \
    -f "ref=$version" -f "inputs[digest]=${digest%% *}" -F return_run_details=true --jq .workflow_run_id)
  [[ $run =~ ^[1-9][0-9]*$ ]] || die 'invalid GitHub Actions run ID'
  "$GH" run watch "$run" --repo "$repo" --exit-status
  "$NODE" scripts/publish-npm.mjs check "$version" "$work" "$commit"
fi
inspect_release
jq -e '.draft and .missing == []' "$work/state.json" >/dev/null || die 'incomplete draft'
check_tag
"$GH" api --method PATCH "$api/releases/$id" -F draft=false --jq .html_url
