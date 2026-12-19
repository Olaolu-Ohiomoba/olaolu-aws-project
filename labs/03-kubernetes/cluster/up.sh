#!/usr/bin/env bash
# Creates the Lab 3 kind cluster from code and waits until every node is Ready (ADR-001).
# Prints the time taken and memory use, for the session log.
# Usage: labs/03-kubernetes/cluster/up.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/versions.env
source "${here}/versions.env"
cluster=lab3
ctx="kind-${cluster}"

fail() { echo "ERROR: $*" >&2; exit 1; }

# --- pre-flight ----------------------------------------------------------
docker info >/dev/null 2>&1 || fail "Docker engine not reachable: start Docker Desktop"
grep -q "kind ${KIND_VERSION} " <<<"$(kind version)" \
  || fail "kind is not ${KIND_VERSION}: run install-tools.sh"
grep -q "Client Version: ${KUBECTL_VERSION}$" <<<"$(kubectl version --client)" \
  || fail "kubectl is not ${KUBECTL_VERSION}: run install-tools.sh"
if grep -qx "${cluster}" <<<"$(kind get clusters 2>/dev/null)"; then
  fail "cluster '${cluster}' already exists: run down.sh first (every session starts from code)"
fi

echo "Memory before (MiB):"; free -m | awk 'NR<=2'

# --- create --------------------------------------------------------------
start=$(date +%s)
kind create cluster --config "${here}/kind-config.yaml" --image "${KIND_NODE_IMAGE}" --wait 5m
kubectl --context "${ctx}" wait --for=condition=Ready nodes --all --timeout=300s
end=$(date +%s)
echo "Cluster '${cluster}' ready in $((end - start)) s"

# --- what was built ------------------------------------------------------
kubectl --context "${ctx}" get nodes -o wide
# kind names the containers with the tag only; the image ID shows the real digest.
want="${KIND_NODE_IMAGE##*@}"
echo "Node image digest (expected ${want}):"
for node in $(kind get nodes --name "${cluster}"); do
  got="$(docker inspect "${node}" --format '{{.Image}}')"
  [[ "${got}" == "${want}" ]] || fail "${node} runs ${got}, not the pinned ${want}"
  echo "  ${node}: ${got} OK"
done

echo "Memory after (MiB):"; free -m | awk 'NR<=2'
echo "Node containers:"
mapfile -t ids < <(docker ps -q --filter "label=io.x-k8s.kind.cluster=${cluster}")
docker stats --no-stream --format '{{.Name}}  {{.MemUsage}}  {{.CPUPerc}}' "${ids[@]}"
