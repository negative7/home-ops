#!/usr/bin/env bash
# shellcheck disable=SC2016 # jq programs are single-quoted on purpose
# Blocking step of the Image Scan workflow. Fail when a PR introduces a container image that its registry doesn't have: a tag a chart's
# appVersion points at before the mirror publishes it (1Password Connect 1.8.5 on ghcr.io,
# 2026-12-16), a typo, or a digest that doesn't belong to the repository.
# Only "the registry says it doesn't exist" fails the check; rate limits and network errors warn.
# On failure it also posts a sticky PR comment naming each missing image and
# suggesting the fix: the same path on another registry when it exists there
# (e.g. on ghcr.io), else the tags that do exist on the same repository.
# Images hosted on Docker Hub (docker.io) that also exist on ghcr.io get a
# switch suggestion too (advisory only; never fails the check).
set -euo pipefail

BASE_REF="${BASE_REF:-main}"
DRY_RUN="${DRY_RUN:-false}" # true = print the comment, don't post it
MARKER="<!-- image-exists -->"
# The PR's base commit from the event (see image-scan.sh)
BASE_SHA="${BASE_SHA:-origin/${BASE_REF}}"

FLATE="$(mise which flate)"
CRANE="$(mise which crane)"
JQ="$(mise which jq)"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

base="$(git merge-base "$BASE_SHA" HEAD)"

if [[ -z "$(git diff --name-only "$base" HEAD -- kubernetes docker)" ]]; then
  echo "No kubernetes/ or docker/ changes."
  exit 0
fi

"$FLATE" diff images -p ./kubernetes/flux/cluster --base "$base" -o json >"$WORK/flate.json"

# Compose stacks under docker/ aren't rendered by flate; read their image: lines from git
compose_images() {
  git ls-tree -r --name-only "$1" -- docker | grep -E '(^|/)docker-compose[^/]*\.ya?ml$' |
    while read -r f; do git show "$1:$f"; done |
    sed -nE "s/^[[:space:]]*image:[[:space:]]*[\"']?([^\"'[:space:]#]+).*/\1/p" | sort -u || true
}
compose_images "$base" >"$WORK/compose-base.txt"
compose_images HEAD >"$WORK/compose-head.txt"

{
  "$JQ" -r '.[]' "$WORK/flate.json"
  comm -13 "$WORK/compose-base.txt" "$WORK/compose-head.txt"
} | grep -v '\${' | sort -u >"$WORK/images.txt" || true

if [[ ! -s "$WORK/images.txt" ]]; then
  echo "No new container images."
  exit 0
fi

# Prints "ok", "missing: <error>" or "error: <error>" for one reference
check_ref() {
  local ref="$1" out attempt
  for attempt in 1 2 3; do
    if out="$("$CRANE" digest "$ref" 2>&1)"; then
      echo "ok"
      return
    fi
    out="$(tail -n1 <<<"$out")"
    # DENIED/UNAUTHORIZED: anonymous pulls of a repository that doesn't exist (ghcr.io, Docker Hub)
    if grep -qE 'MANIFEST_UNKNOWN|NAME_UNKNOWN|DENIED|UNAUTHORIZED|status code 404' <<<"$out"; then
      echo "missing: $out"
      return
    fi
    [[ "$attempt" -lt 3 ]] && sleep $((attempt * 10))
  done
  echo "error: $out"
}

# repository without tag/digest (keeps registry ports like host:5000)
repo_of() {
  local base="${1%%@*}"
  if [[ "${base##*/}" == *:* ]]; then echo "${base%:*}"; else echo "$base"; fi
}
tag_of() {
  local base="${1%%@*}"
  if [[ "${base##*/}" == *:* ]]; then echo "${base##*:}"; fi
}

# Best-effort fix suggestion for a missing reference
suggest() {
  local ref="$1" repo tag host path alt tags
  repo="$(repo_of "$ref")"
  tag="$(tag_of "$ref")"
  if [[ -n "$tag" ]]; then
    host="${repo%%/*}"
    path="${repo#*/}"
    if [[ "$host" != "ghcr.io" ]]; then alt="ghcr.io/$path:$tag"; else alt="docker.io/$path:$tag"; fi
    if [[ "$alt" != "$ref" ]] && "$CRANE" digest "$alt" >/dev/null 2>&1; then
      echo "the same path exists as \`$alt\` — maybe switch to that"
      return
    fi
  fi
  if tags="$("$CRANE" ls "$repo" 2>/dev/null | grep -v '^sha256-' | sort -V | tail -n 5)" && [[ -n "$tags" ]]; then
    echo "tags that exist on \`$repo\`: $(echo "$tags" | sed 's/^/`/;s/$/`/' | paste -sd' ' -) — maybe switch to one of those"
  fi
}

missing=0
warned=0
missing_lines=""
switch_lines=""
while read -r img; do
  # Advisory: does the same path:tag also exist on ghcr.io? (digest pins differ per
  # registry, so a switch means re-pinning). Implicit docker.io refs have no host part.
  repo="$(repo_of "$img")"
  tag="$(tag_of "$img")"
  host="${repo%%/*}"
  path="$repo"
  case "$host" in
    *.* | *:* | localhost) path="${repo#*/}" ;;
    *) host="docker.io" ;;
  esac
  if [[ -n "$tag" && ( "$host" == "docker.io" || "$host" == "index.docker.io" ) ]]; then
    alt="ghcr.io/$path:$tag"
    if "$CRANE" digest "$alt" >/dev/null 2>&1; then
      switch_lines+="- \`$img\` also exists as \`$alt\` — maybe switch to GHCR before merging (re-pin the digest if you pin one)"$'\n'
    fi
  fi
  # tag@digest: crane resolves only the digest, so check the tag and the digest separately
  refs=("$img")
  name="${img%@*}"
  if [[ "$img" == *@* && "${name##*/}" == *:* ]]; then
    refs=("$name" "${name%:*}@${img#*@}")
  fi
  for ref in "${refs[@]}"; do
    result="$(check_ref "$ref")"
    case "$result" in
      ok) echo "✓ $ref" ;;
      missing:*)
        echo "::error::$ref does not exist in its registry (${result#missing: })"
        suggestion="$(suggest "$ref")"
        missing_lines+="- \`$ref\` does not exist in its registry${suggestion:+ — $suggestion}"$'\n'
        missing=$((missing + 1))
        ;;
      *)
        echo "::warning::could not check $ref (${result#error: })"
        warned=$((warned + 1))
        ;;
    esac
  done
done <"$WORK/images.txt"

echo "$(wc -l <"$WORK/images.txt") image(s) checked: $missing missing, $warned unchecked."

switch_section=""
if [[ -n "$switch_lines" ]]; then
  switch_section="
Also available on GHCR — maybe switch before merging (advisory only, this check allows it either way):

${switch_lines}"
fi

if [[ "$missing" -gt 0 ]]; then
  comment="$MARKER
### 📦 Image existence check

These images were introduced by this PR but don't exist in their registry:

${missing_lines}
Fix the reference (or wait for the image to be published) — this check blocks merge until every image resolves.${switch_section}"
else
  comment="$MARKER
### 📦 Image existence check

All images introduced by this PR exist in their registries. ✅${switch_section}"
fi
echo "$comment"

# Sticky comment, best-effort: a comment-API failure must never mask the gate result.
post_comment() {
  [[ -n "${PR_NUMBER:-}" && -n "${FORGEJO_API_URL:-}" && -n "${FORGEJO_REPOSITORY:-}" && -n "${FORGEJO_TOKEN:-}" ]] || return 1
  local api="$FORGEJO_API_URL/repos/$FORGEJO_REPOSITORY/issues"
  local auth=(-H "Authorization: token $FORGEJO_TOKEN" -H "Content-Type: application/json")
  local me existing payload
  me="$(curl -fsS "${auth[@]}" "$FORGEJO_API_URL/user" 2>/dev/null | "$JQ" -r '.login // empty' || true)"
  existing="$(curl -fsS "${auth[@]}" "$api/$PR_NUMBER/comments?limit=50" |
    "$JQ" -r --arg m "$MARKER" --arg me "$me" \
      '[.[] | select((.body | startswith($m)) and ($me == "" or .user.login == $me))] | first | .id // empty')"
  payload="$("$JQ" -n --arg b "$comment" '{body: $b}')"
  if [[ -n "$existing" ]]; then
    curl -fsS -X PATCH "${auth[@]}" -d "$payload" "$api/comments/$existing" >/dev/null
  elif [[ "$missing" -gt 0 || -n "$switch_lines" ]]; then
    curl -fsS -X POST "${auth[@]}" -d "$payload" "$api/$PR_NUMBER/comments" >/dev/null
  fi
}
if [[ "$DRY_RUN" != "true" ]]; then
  post_comment || echo "::warning::could not post the image-exists comment"
fi

[[ "$missing" -eq 0 ]]
