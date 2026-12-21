#!/usr/bin/env bash
# Runs the Lab 3 app and leaker images in a namespace that ENFORCES Pod Security
# "restricted" and checks four things:
#   1. a pod that asks to run as root is REJECTED by admission (enforcement is real)
#   2. the app pod is admitted, becomes Ready, answers /health 200, shows its pod
#      name (APP_SERVER_NAME from the downward API), runs as uid 65534, and cannot
#      write to its root file system
#   3. the leaker job is killed at its memory limit: reason OOMKilled, exit 137
#   4. no pod in the namespace was admitted with a Pod Security warning
# Usage: tests/restricted-run.sh <app-image> <leaker-image> [pull-policy]
#   Part 3E: local images loaded with `kind load`, pull policy Never.
#   Part 3G: the published GHCR images by digest, pull policy IfNotPresent.
# Exits 1 on the first failed check; always deletes its namespace.
set -euo pipefail

app_image=${1:?app image}
leaker_image=${2:?leaker image}
pull=${3:-IfNotPresent}
ctx=kind-lab3
ns=lab3-restricted
k() { kubectl --context "${ctx}" "$@"; }
fail() { echo "FAIL: $*" >&2; exit 1; }
ok() { echo "ok    $*"; }
pf_pid=""
cleanup() {
  [[ -n "${pf_pid}" ]] && kill "${pf_pid}" 2>/dev/null || true
  k delete namespace "${ns}" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}
trap cleanup EXIT

# Same hardening the restricted level requires; runAsUser is NOT set, so the
# kubelet must verify the image's own numeric USER (65534) is not root.
pod_security='securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}'
ctr_security='securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}'

# A previous run deletes the namespace without waiting; wait until it is really gone,
# or the API refuses new objects ("being terminated"; found in part 3E).
k wait --for=delete "namespace/${ns}" --timeout=120s >/dev/null 2>&1 || true
echo "== Namespace ${ns}: enforce + warn + audit = restricted (pinned to v1.36)"
k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: ${ns}
  labels:
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: v1.36
    pod-security.kubernetes.io/warn: restricted
    pod-security.kubernetes.io/warn-version: v1.36
    pod-security.kubernetes.io/audit: restricted
    pod-security.kubernetes.io/audit-version: v1.36
EOF

echo "== 1. Root pod must be rejected"
if out=$(k -n "${ns}" apply -f - 2>&1 <<EOF
apiVersion: v1
kind: Pod
metadata: {name: as-root}
spec:
  securityContext: {runAsUser: 0, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: app
      image: ${app_image}
      imagePullPolicy: ${pull}
      ${ctr_security}
EOF
); then
  fail "root pod was admitted: ${out}"
fi
grep -q 'violates PodSecurity "restricted' <<<"${out}" || fail "rejected for another reason: ${out}"
ok "root pod rejected at admission: $(grep -o 'pod must not set runAsUser=0' <<<"${out}" | head -1)"

echo "== 2. App pod"
warn=$(k -n "${ns}" apply -f - 2>&1 >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: {name: web, labels: {app: web}}
spec:
  automountServiceAccountToken: false
  ${pod_security}
  containers:
    - name: app
      image: ${app_image}
      imagePullPolicy: ${pull}
      ports: [{containerPort: 8080}]
      env:
        - name: APP_SERVER_NAME
          valueFrom: {fieldRef: {fieldPath: metadata.name}}
      ${ctr_security}
      resources: {requests: {cpu: 10m, memory: 32Mi}, limits: {cpu: 200m, memory: 64Mi}}
      readinessProbe: {httpGet: {path: /health, port: 8080}, periodSeconds: 2}
      livenessProbe: {httpGet: {path: /health, port: 8080}, periodSeconds: 10}
EOF
)
[[ -z "${warn}" ]] || fail "app pod admitted with warning: ${warn}"
k -n "${ns}" wait --for=condition=Ready pod/web --timeout=90s >/dev/null || fail "app pod not Ready"
ok "app pod admitted without warnings and Ready"

k -n "${ns}" port-forward pod/web 18080:8080 >/dev/null 2>&1 &
pf_pid=$!
for _ in $(seq 1 25); do curl -s -o /dev/null http://127.0.0.1:18080/health && break; sleep 0.2; done
code=$(curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:18080/health)
[[ "${code}" == 200 ]] || fail "/health returned ${code}"
ok "/health 200"
page=$(curl -s http://127.0.0.1:18080/)
grep -q 'Served by <b>web</b>' <<<"${page}" || fail "page does not show the pod name: ${page}"
ok "page shows 'Served by web' (pod name via downward API)"

ids=$(k -n "${ns}" exec web -- python3 -I -c 'import os; print(os.getuid(), os.getgid())')
[[ "${ids}" == "65534 65534" ]] || fail "uid/gid is ${ids}"
ok "process uid/gid 65534 65534"
if k -n "${ns}" exec web -- python3 -I -c 'open("/app/x", "w")' >/dev/null 2>&1; then
  fail "root file system is writable"
fi
ok "write to /app refused (read-only root file system)"

echo "== 3. Leaker job, memory limit 64Mi"
warn=$(k -n "${ns}" apply -f - 2>&1 >/dev/null <<EOF
apiVersion: batch/v1
kind: Job
metadata: {name: leaker}
spec:
  backoffLimit: 0
  template:
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      ${pod_security}
      containers:
        - name: leaker
          image: ${leaker_image}
          imagePullPolicy: ${pull}
          env: [{name: LEAK_STEP_MB, value: "10"}, {name: LEAK_INTERVAL_S, value: "0.5"}]
          ${ctr_security}
          resources: {requests: {cpu: 10m, memory: 64Mi}, limits: {cpu: 200m, memory: 64Mi}}
EOF
)
[[ -z "${warn}" ]] || fail "leaker job admitted with warning: ${warn}"
k -n "${ns}" wait --for=condition=Failed job/leaker --timeout=120s >/dev/null || fail "leaker job did not fail"
state=$(k -n "${ns}" get pods -l job-name=leaker \
  -o jsonpath='{.items[0].status.containerStatuses[0].state.terminated.reason} {.items[0].status.containerStatuses[0].state.terminated.exitCode}')
[[ "${state}" == "OOMKilled 137" ]] || fail "leaker ended with '${state}', expected 'OOMKilled 137'"
last=$(k -n "${ns}" logs job/leaker 2>/dev/null | tail -1)
ok "leaker OOMKilled, exit 137 (last log: ${last})"

echo "== 4. Admitted pods"
k -n "${ns}" get pods -o custom-columns='POD:.metadata.name,STATUS:.status.phase,IMAGE:.spec.containers[0].image'
echo "Image each node actually ran (imageID):"
k -n "${ns}" get pods -o jsonpath='{range .items[*]}  {.metadata.name}: {.status.containerStatuses[0].imageID}{"\n"}{end}'
echo "All checks passed"
