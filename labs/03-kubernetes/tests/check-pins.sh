#!/usr/bin/env bash
# Checks that every Lab 3 tool and image is pinned (run by the lab3-checks CI job and locally):
#   - every <TOOL>_VERSION in cluster/versions.env has a <TOOL>_SHA256 of 64 hex characters;
#   - every *_IMAGE is pinned by digest (@sha256: + 64 hex characters);
#   - kind-config.yaml sets no node image (the pinned one comes from versions.env).
# Lists every problem and exits non-zero if there is any. Usage: labs/03-kubernetes/tests/check-pins.sh [versions.env]
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
env_file="${1:-${here}/../cluster/versions.env}"
kind_config="$(dirname "${env_file}")/kind-config.yaml"
problems=0

bad() { echo "FAIL  $*"; problems=$((problems + 1)); }

# Read KEY=VALUE lines only (comments and blank lines ignored); never executes the file.
declare -A pin=()
while IFS='=' read -r key value; do
  [[ "${key}" =~ ^[A-Z0-9_]+$ ]] && pin["${key}"]="${value}"
done < <(grep -E '^[A-Z0-9_]+=' "${env_file}")

mapfile -t keys < <(printf '%s\n' "${!pin[@]}" | sort)
for key in "${keys[@]}"; do
  case "${key}" in
    *_VERSION)
      tool="${key%_VERSION}"
      sha="${pin[${tool}_SHA256]:-}"
      if [[ "${sha}" =~ ^[0-9a-f]{64}$ ]]; then echo "ok    ${tool} ${pin[${key}]} has a SHA-256"
      else bad "${tool} ${pin[${key}]}: missing or malformed ${tool}_SHA256"; fi ;;
    *_IMAGE)
      if [[ "${pin[${key}]}" =~ @sha256:[0-9a-f]{64}$ ]]; then echo "ok    ${key} pinned by digest"
      else bad "${key}: not pinned by digest (${pin[${key}]})"; fi ;;
  esac
done

if grep -qE '^\s*image:' "${kind_config}"; then
  bad "kind-config.yaml sets a node image; it must come from versions.env (KIND_NODE_IMAGE)"
else
  echo "ok    kind-config.yaml sets no node image"
fi

if (( problems > 0 )); then echo "${problems} pin problem(s)"; exit 1; fi
echo "All pins OK"
