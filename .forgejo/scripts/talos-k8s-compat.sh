#!/usr/bin/env bash
# Fail a Talos or Kubernetes upgrade PR when the Kubernetes version falls outside the range the
# target Talos minor supports (Renovate offered Kubernetes 1.38 while Talos 1.14 stops at 1.37,
# 2026-12-16). Talos keeps the range in pkg/machinery/compatibility/talosXY/talosXY.go on its
# release-X.Y branch. Runs only when one of the two tuppr upgrade manifests changes.
set -euo pipefail

BASE_REF="${BASE_REF:-main}"
BASE_SHA="${BASE_SHA:-origin/${BASE_REF}}"
UPGRADES="kubernetes/apps/system-upgrade/tuppr/upgrades"
TALOS_FILE="$UPGRADES/talosupgrade.yaml"
K8S_FILE="$UPGRADES/kubernetesupgrade.yaml"

base="$(git merge-base "$BASE_SHA" HEAD)"
if [[ -z "$(git diff --name-only "$base" HEAD -- "$TALOS_FILE" "$K8S_FILE")" ]]; then
  echo "No Talos or Kubernetes upgrade in this PR."
  exit 0
fi

# First "version: vX.Y.Z" in the file, without the v
version_of() { sed -nE 's/^[[:space:]]*version:[[:space:]]*v?([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' "$1" | head -n1; }
talos="$(version_of "$TALOS_FILE")"
k8s="$(version_of "$K8S_FILE")"
[[ -n "$talos" && -n "$k8s" ]] || {
  echo "::error::could not read versions (talos='$talos' kubernetes='$k8s')"
  exit 1
}

IFS=. read -r tmaj tmin _ <<<"$talos"
pkg="talos${tmaj}${tmin}"
url="https://raw.githubusercontent.com/siderolabs/talos/release-${tmaj}.${tmin}/pkg/machinery/compatibility/${pkg}/${pkg}.go"

src=""
tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
for attempt in 1 2 3; do
  code="$(curl -sS -o "$tmp" -w '%{http_code}' "$url" || true)"
  if [[ "$code" == 200 ]]; then
    src="$(cat "$tmp")"
    break
  fi
  [[ "$code" == 404 ]] && break
  [[ "$attempt" -lt 3 ]] && sleep $((attempt * 10))
done
if [[ -z "$src" ]]; then
  if [[ "$code" == 404 ]]; then
    echo "::error::no compatibility table for Talos ${tmaj}.${tmin} ($url)"
    exit 1
  fi
  echo "::warning::could not fetch the Talos ${tmaj}.${tmin} compatibility table (HTTP $code); not checked"
  exit 0
fi

bound() { sed -nE "s/.*${1}KubernetesVersion = semver\.MustParse\(\"([0-9.]+)\"\).*/\1/p" <<<"$src" | head -n1; }
min="$(bound Minimum)"
max="$(bound Maximum)"
[[ -n "$min" && -n "$max" ]] || {
  echo "::error::could not parse the Kubernetes range from $url"
  exit 1
}

# a <= b in version order
le() { [[ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -n1)" == "$1" ]]; }

echo "Talos $talos supports Kubernetes $min to $max; this PR runs Kubernetes $k8s."
if le "$min" "$k8s" && le "$k8s" "$max"; then
  echo "✓ compatible"
  exit 0
fi
echo "::error::Kubernetes $k8s is not supported by Talos $talos (supported: $min to $max). Upgrade Talos first, or hold this PR."
exit 1
