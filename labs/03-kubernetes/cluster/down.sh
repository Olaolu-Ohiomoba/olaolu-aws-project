#!/usr/bin/env bash
# Deletes the Lab 3 kind cluster at the end of every session (ADR-001) and checks
# that nothing is left: no node containers and no kubeconfig context.
# Usage: labs/03-kubernetes/cluster/down.sh
set -euo pipefail

cluster=lab3
ctx="kind-${cluster}"

fail() { echo "ERROR: $*" >&2; exit 1; }

start=$(date +%s)
kind delete cluster --name "${cluster}"
end=$(date +%s)
echo "Deleted in $((end - start)) s"

left="$(docker ps -a -q --filter "label=io.x-k8s.kind.cluster=${cluster}")"
[[ -z "${left}" ]] || fail "kind containers still present: ${left}"
echo "Node containers left: 0"

if grep -qx "${ctx}" <<<"$(kubectl config get-contexts -o name 2>/dev/null)"; then
  fail "kubeconfig context ${ctx} still present"
fi
echo "Kubeconfig context ${ctx}: removed"

# FAILURE TEST (Lab 3 Phase 2G): reintroduces SC2337; reverted in the next commit
if kind get clusters 2>/dev/null | grep -qx "${cluster}"; then echo "still listed"; fi
