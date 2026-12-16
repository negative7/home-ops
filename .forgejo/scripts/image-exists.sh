#!/usr/bin/env bash
# shellcheck disable=SC2016 # jq programs are single-quoted on purpose
# Blocking step of the Image Scan workflow. Fail when a PR introduces a container image that its registry doesn't have: a tag a chart's
# appVersion points at before the mirror publishes it (1Password Connect 1.8.5 on ghcr.io,
# 2026-12-16), a typo, or a digest that doesn't belong to the repository.
# Only "the registry says it doesn't exist" fails the check; rate limits and network errors warn.
set -euo pipefail

BASE_REF="${BASE_REF:-main}"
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

missing=0
warned=0
while read -r img; do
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
[[ "$missing" -eq 0 ]]
