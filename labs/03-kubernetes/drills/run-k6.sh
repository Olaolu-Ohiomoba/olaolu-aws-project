#!/usr/bin/env bash
# Runs drills/k6-load.js as a Job in the load-test namespace and prints k6's summary.
# Usage: labs/03-kubernetes/drills/run-k6.sh <name> <requests-per-second> <duration> [--no-wait]
#   name: a short label (lower case, digits, -); the Job is called k6-<name>.
#   --no-wait: start the Job and return at once (a drill does its action while k6 runs);
#              collect the result later with:  run-k6.sh <name> --result
# The Job is a test tool, applied with the admin kubeconfig, not part of the cluster's desired
# state in Git: Argo CD does not own it and does not remove it. It must still pass Pod Security
# "restricted", Kyverno (our registry, by digest, requests and limits) and the load-test quota.
set -euo pipefail

# lab3-k6 as published from main (PR #45 merge 5f41412, 2026-12-30), by digest.
K6_IMAGE="ghcr.io/olaolu-ohiomoba/lab3-k6@sha256:5b64d0b7630d0fc773286708cc90d55c23fafa6266dc251aa352ea27ab840aca"
NS=load-test
here="$(cd "$(dirname "$0")" && pwd)"

name="${1:?usage: run-k6.sh <name> <rate> <duration> [--no-wait] | <name> --result}"
[[ "$name" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || { echo "bad name: $name" >&2; exit 2; }
job="k6-${name}"

result() {
  # Wait for the Job to finish (complete or failed), then print k6's summary and failures.
  local until=$((SECONDS + 2400)) phase=""
  while (( SECONDS < until )); do
    phase="$(kubectl -n "$NS" get job "$job" -o jsonpath='{range .status.conditions[?(@.status=="True")]}{.type}{end}')"
    [[ "$phase" == *Complete* || "$phase" == *Failed* ]] && break
    sleep 5
  done
  echo "== ${job}: ${phase:-still running}"
  kubectl -n "$NS" logs "job/${job}" --tail=-1 \
    | grep -E 'FAIL status|http_req_failed|http_req_duration|http_reqs|iterations\.|dropped_iterations|THRESHOLDS|rate<' || true
  # k6 exits 99 when a threshold fails, so a Failed Job here means "users saw > 1% errors".
  [[ "$phase" == *Complete* ]]
}

if [[ "${2:-}" == "--result" ]]; then result; exit $?; fi

rate="${2:?rate missing}"; duration="${3:?duration missing}"; wait_mode="${4:-wait}"
[[ "$rate" =~ ^[0-9]{1,4}$ && "$duration" =~ ^[0-9]{1,4}[sm]$ ]] || { echo "bad rate/duration" >&2; exit 2; }
# The Job's time limit follows the run: duration + 5 minutes. (A fixed 20-minute limit stopped
# a 25-minute drill run early and its pod, with k6's summary, was deleted: found in Phase 6.)
secs=${duration%[sm]}; [[ "$duration" == *m ]] && secs=$((secs * 60))
deadline=$((secs + 300))

kubectl -n "$NS" delete job "$job" --ignore-not-found --wait=true >/dev/null
kubectl -n "$NS" create configmap k6-script --from-file=k6-load.js="${here}/k6-load.js" \
  --dry-run=client -o yaml | kubectl apply -f - >/dev/null

kubectl apply -f - >/dev/null <<EOF
apiVersion: batch/v1
kind: Job
metadata:
  name: ${job}
  namespace: ${NS}
  labels: {app.kubernetes.io/name: k6, drill: "${name}"}
spec:
  backoffLimit: 0
  activeDeadlineSeconds: ${deadline}
  ttlSecondsAfterFinished: 3600
  template:
    metadata:
      labels: {app.kubernetes.io/name: k6, drill: "${name}"}
    spec:
      restartPolicy: Never
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 65534
        runAsGroup: 65534
        seccompProfile: {type: RuntimeDefault}
      containers:
        - name: k6
          image: ${K6_IMAGE}
          args: ["run", "--quiet", "--no-color", "/scripts/k6-load.js"]
          env:
            - {name: RATE, value: "${rate}"}
            - {name: DURATION, value: "${duration}"}
          resources:
            requests: {cpu: 100m, memory: 64Mi}
            limits: {cpu: "1", memory: 192Mi}
          securityContext:
            allowPrivilegeEscalation: false
            readOnlyRootFilesystem: true
            capabilities: {drop: ["ALL"]}
          volumeMounts:
            - {name: script, mountPath: /scripts, readOnly: true}
            - {name: tmp, mountPath: /tmp}
      volumes:
        - name: script
          configMap: {name: k6-script}
        - name: tmp
          emptyDir: {sizeLimit: 16Mi}
EOF
echo "started ${job}: ${rate} requests/s for ${duration}, Job limit ${deadline} s ($(date -u +%H:%M:%SZ))"
[[ "$wait_mode" == "--no-wait" ]] && exit 0
result
