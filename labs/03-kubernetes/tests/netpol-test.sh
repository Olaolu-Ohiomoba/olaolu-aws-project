#!/usr/bin/env bash
# Proves that the cluster ENFORCES NetworkPolicy (decision C-1), not just accepts the objects.
# A server runs in namespace np-server; clients run in np-client and np-other.
#   Step 1  no policy:                        both clients connect   (proves the network works,
#                                                                     so a later failure means policy)
#   Step 2  default-deny ingress on np-server: both clients blocked
#   Step 3  + allow from np-client only:       np-client connects, np-other still blocked
# Exits non-zero if any result is wrong. Cleans up its namespaces on exit.
# Usage: labs/03-kubernetes/tests/netpol-test.sh   (cluster from cluster/up.sh must be running)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/../cluster/versions.env
source "${here}/../cluster/versions.env"
ctx=kind-lab3
target=server.np-server.svc.cluster.local:8080
namespaces=(np-server np-client np-other)
failures=0

k() { kubectl --context "${ctx}" "$@"; }
fail() { echo "ERROR: $*" >&2; exit 1; }

k get nodes >/dev/null 2>&1 || fail "cluster ${ctx} not reachable: run cluster/up.sh"
for ns in "${namespaces[@]}"; do
  k get namespace "${ns}" >/dev/null 2>&1 && fail "namespace ${ns} already exists: delete it first"
done
trap 'k delete namespace "${namespaces[@]}" --ignore-not-found --wait=true >/dev/null' EXIT

# Pod hardened to Pod Security "restricted" (as every Lab 3 workload will be).
pod() { # namespace name label args...
  local ns=$1 name=$2 app=$3; shift 3
  cat <<EOF | k apply -f - >/dev/null
apiVersion: v1
kind: Pod
metadata: {name: ${name}, namespace: ${ns}, labels: {app: ${app}}}
spec:
  securityContext: {runAsNonRoot: true, runAsUser: 65534, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: agnhost
      image: ${NETPOL_TEST_IMAGE}
      args: [$(printf '"%s",' "$@" | sed 's/,$//')]
      securityContext: {allowPrivilegeEscalation: false, capabilities: {drop: [ALL]}}
      resources: {requests: {cpu: 10m, memory: 16Mi}, limits: {cpu: 100m, memory: 64Mi}}
EOF
}

echo "== Setup =="
for ns in "${namespaces[@]}"; do k create namespace "${ns}" >/dev/null; done
pod np-server server server netexec --http-port=8080 --udp-port=-1
k -n np-server expose pod server --port=8080 >/dev/null
pod np-client client client pause
pod np-other client client pause
for ns in "${namespaces[@]}"; do
  k -n "${ns}" wait --for=condition=Ready pod --all --timeout=120s >/dev/null
done
echo "server in np-server; clients in np-client and np-other: Ready"

try() { # namespace -> prints agnhost output, returns its exit code
  k -n "$1" exec client -- /agnhost connect "${target}" --timeout=3s 2>&1
}

# expect <namespace> allow|block <description>
# Polls up to 30 s for the expected state (policies take a moment to apply).
# "block" must hold for 3 attempts in a row, and must be a network failure
# (TIMEOUT/REFUSED/OTHER), not DNS or a bad command.
expect() {
  local ns=$1 want=$2 what=$3 start out rc streak=0
  start=$(date +%s)
  while (( $(date +%s) - start < 30 )); do
    out="$(try "${ns}")" && rc=0 || rc=$?
    if [[ "${want}" == allow && ${rc} -eq 0 ]]; then
      echo "PASS  ${what}: connected ($(( $(date +%s) - start )) s)"; return 0
    fi
    if [[ "${want}" == block && ${rc} -ne 0 ]] && grep -qE 'TIMEOUT|REFUSED|OTHER' <<<"${out}"; then
      streak=$((streak + 1))
      if (( streak == 3 )); then
        echo "PASS  ${what}: blocked, 3 attempts in a row ($(grep -oE 'TIMEOUT|REFUSED|OTHER' <<<"${out}" | head -1))"; return 0
      fi
      continue
    fi
    streak=0
    sleep 2
  done
  echo "FAIL  ${what}: expected ${want}; last result (exit ${rc}): ${out}"
  failures=$((failures + 1))
}

echo "== Step 1: no policy =="
expect np-client allow "np-client -> server"
expect np-other  allow "np-other  -> server"

echo "== Step 2: default-deny ingress in np-server =="
cat <<'EOF' | k apply -f - >/dev/null
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: default-deny-ingress, namespace: np-server}
spec: {podSelector: {}, policyTypes: [Ingress]}
EOF
expect np-client block "np-client -> server"
expect np-other  block "np-other  -> server"

echo "== Step 3: allow ingress from np-client only =="
cat <<'EOF' | k apply -f - >/dev/null
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: allow-from-np-client, namespace: np-server}
spec:
  podSelector: {matchLabels: {app: server}}
  policyTypes: [Ingress]
  ingress:
    - from: [{namespaceSelector: {matchLabels: {kubernetes.io/metadata.name: np-client}}}]
      ports: [{protocol: TCP, port: 8080}]
EOF
expect np-client allow "np-client -> server"
expect np-other  block "np-other  -> server"

echo "== Result =="
if (( failures == 0 )); then
  echo "NetworkPolicy ENFORCED: 6 of 6 checks passed"
else
  echo "NetworkPolicy NOT proven: ${failures} of 6 checks failed"; exit 1
fi
