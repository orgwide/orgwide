# SPDX-License-Identifier: Apache-2.0 OR MIT
# Copyright (c) 2026 Orgwide Contributors
# shellcheck shell=bash

if [[ $1 == issues ]]; then
  heading=ISSUE
  endpoint=issues
  path=issues
  query='map(select(has("pull_request") | not) | {number,title,labels:[.labels[].name]}) | @json'
else
  heading=PR
  endpoint=pulls
  path=pull
  query='map({number,title,draft,author:.user.login,source:.head.repo.full_name,
              head:.head.sha,base:.base.ref}) | @json'
fi

work=$(cd -P -- "${TMPDIR:-/tmp}" && mktemp -d "$PWD/orgwide.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
jq -nr --arg command "$1" --args '
  def repository:
    ascii_downcase
    | capture("^(?:git@github\\.com:|(?:ssh://git@|https://)github\\.com/)(?<repo>[a-z0-9_-]+/[a-z0-9_.-]+?)(?:\\.git)?/?$").repo
      // error("\($command) requires GitHub.com SSH or HTTPS peer URLs");
  $ARGS.positional | to_entries | map(.value |= repository) | unique_by(.value)
  | if $command == "automerge" and length != ($ARGS.positional | length)
    then error("duplicate automerge repository") else . end
  | (map(.value | split("/")[0]) | unique | length > 1) as $full
  | .[] | [.key, .value, (if $full then .value else .value | split("/")[1] end)] | @tsv
' -- "${urls[@]}" >"$work/repos"

status=0
while read -r i repo name; do
  if ! "${GH:-gh}" api --hostname github.com --paginate \
      "repos/$repo/$endpoint?state=open&per_page=100" --jq "$query" </dev/null |
    jq -esc --arg repo "$repo" --arg name "$name" --argjson peer "$i" \
      --arg branch "${branches[i]}" --arg command "$1" '
      if length == 0 or any(.[]; type != "array") then error("expected pages") else . end
      | add | map(
          if (.number | type != "number" or . < 1 or . > 9007199254740991 or . != floor)
          then error("invalid number") else . end
          | if $command == "automerge" then
              select(.draft == false and .author == "dependabot[bot]" and
                     ((.source // "") | ascii_downcase) == $repo and .base == $branch)
              | if (.head | test("^[0-9a-f]{40}([0-9a-f]{24})?$") | not)
                then error("#\(.number): invalid head") else . end
            else . end
          | .title |= gsub("[\\p{Cc}\\p{Zl}\\p{Zp}]"; " ")
          | . + {peer: $peer, repo: $repo, ref: "\($name)#\(.number)"}
        )
    ' >>"$work/pages"; then
    printf 'orgwide: %s: query failed\n' "$repo" >&2
    status=1
  fi
done <"$work/repos"
((status == 0)) || exit 1

jq -rs --arg command "$1" '
  ["bug","dependencies","documentation","enhancement","question","unclassified"] as $issues
  | ["draft","dependabot","regular"] as $prs
  | (if $command == "issues" then $issues else $prs end) as $classes
  | add | group_by(.ref) | map(last | .kind = (
      if $command == "issues" then
        (.labels | map(ascii_downcase)) as $labels
        | first($issues[] | select(. as $label | $labels | index($label))) // "unclassified"
      elif .draft then "draft"
      elif .author == "dependabot[bot]" then "dependabot"
      else "regular" end))
  | sort_by((.kind as $kind | $classes | index($kind)), .repo, .number)
  | .[] | (if $command == "automerge" then [.peer, .head] else [] end)
    + [.repo, .number, .ref, .kind, .title] | join("\t")
' "$work/pages" >"$work/rows"

column=CLASS
if [[ $1 == automerge ]]; then
  column=RESULT
  heads=("${bases[@]}")
  mv "$work/rows" "$work/picks"
  # A PR's base SHA can be stale, so check live Git tips before any picks.
  for i in "${!names[@]}"; do
    name=${names[i]}
    branch=${branches[i]}
    ref=refs/heads/$branch
    remote=$(git -C "$name" ls-remote --exit-code --refs origin "$ref") ||
      fail "$name: cannot read origin/$branch"
    [[ $remote == "${bases[i]}"$'\t'"$ref" ]] || fail "$name: HEAD does not match origin/$branch"
  done
  while IFS=$'\t' read -r i sha repo number ref kind title; do
    if ! pick=$(bash "$root/scripts/automerge.sh" "${names[i]}" "${branches[i]}" \
        "${bases[i]}" "${heads[i]}" "$number" "$sha" "$work" </dev/null); then
      printf 'orgwide: %s: automerge failed\n' "$ref" >&2
      status=1
      break
    fi
    case $pick in
      '') continue ;;
      conflict|empty) kind=$pick ;;
      *)
        [[ $pick =~ ^[0-9a-f]+$ && ${#pick} == ${#sha} ]] || fail "$ref: invalid pick result"
        heads[i]=$pick
        kind=applied ;;
    esac
    printf '%s\t%s\t%s\t%s\t%s\n' "$repo" "$number" "$ref" "$kind" "$title"
  done <"$work/picks" >"$work/rows"
fi
width=${#heading}
class_width=${#column}
while IFS=$'\t' read -r repo number ref kind title; do
  ((width >= ${#ref})) || width=${#ref}
  ((class_width >= ${#kind})) || class_width=${#kind}
done <"$work/rows"

if [[ -s $work/rows ]]; then
  header=$(printf '%-*s  %-*s  TITLE' "$width" "$heading" "$class_width" "$column")
  [[ ! -t 1 ]] || header=$'\033[1m'$header$'\033[0m'
  printf '%s\n' "$header"
  while IFS=$'\t' read -r repo number ref kind title; do
    gap=$((width - ${#ref} + 2))
    if [[ -t 1 ]]; then
      printf -v ref '\033]8;;https://github.com/%s/%s/%s\033\\%s\033]8;;\033\\' \
        "$repo" "$path" "$number" "$ref"
    fi
    printf '%s%*s%-*s  %s\n' "$ref" "$gap" '' "$class_width" "$kind" "$title"
  done <"$work/rows"
fi
