#!/usr/bin/env bash
# Autoscaling prerequisites (Phase 6): metrics-server answers and the web autoscaler reads CPU.
# Usage: labs/03-kubernetes/tests/metrics-check.sh   (after bootstrap-gitops.sh; exit 1 on failure)
# Waits up to 180 s: metrics-server needs a scrape or two (15 s resolution) after it starts.
set -euo pipefail
k() { kubectl --context kind-lab3 "$@"; }
deadline=$((SECONDS + 180)); failed=0

until k top pods -n team-web --no-headers >/dev/null 2>&1; do
  (( SECONDS < deadline )) || { echo "FAIL  metrics API: no pod metrics after 180 s"; exit 1; }
  sleep 5
done
echo "PASS  metrics API: $(k top pods -n team-web --no-headers | wc -l) web pod(s) reported"

until [[ "$(k -n team-web get hpa web -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}' 2>/dev/null)" =~ ^[0-9]+$ ]]; do
  (( SECONDS < deadline )) || { echo "FAIL  autoscaler web: no CPU reading after 180 s"; k -n team-web describe hpa web | tail -5; exit 1; }
  sleep 5
done
read -r cur min max want < <(k -n team-web get hpa web -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization} {.spec.minReplicas} {.spec.maxReplicas} {.spec.metrics[0].resource.target.averageUtilization}'; echo)   # echo: read fails without a final newline (found 6D)
echo "PASS  autoscaler web reads CPU: ${cur}% of request (target ${want}%, ${min}-${max} pods)"
if [[ "${min}" == 2 && "${max}" == 4 ]]; then echo "PASS  autoscaler bounds 2-4 (quota 6 pods)"; else echo "FAIL  autoscaler bounds ${min}-${max}"; failed=1; fi
reps="$(k -n team-web get deploy web -o jsonpath='{.status.readyReplicas}')"
if (( reps >= 2 )); then echo "PASS  web ready replicas ${reps}"; else echo "FAIL  web ready replicas ${reps}"; failed=1; fi
exit "${failed}"
