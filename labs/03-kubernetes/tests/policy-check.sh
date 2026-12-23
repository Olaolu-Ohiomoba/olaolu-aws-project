#!/usr/bin/env bash
# Kyverno policy checks without a cluster (Lab 3 Phase 5; CI job lab3-policy).
#   P1  kyverno test policies/tests: every good example accepted, every bad one refused
#   P2  what will be deployed passes: the web chart rendered with the digest from
#       gitops/web/values.yaml (the file a deploy PR changes), checked against the 3 policies
#   P3  the check can fail: the bad examples must make kyverno apply exit non-zero
# Guard: kyverno apply exits 0 when it is given NO resources (found in 5D), so P2 also
# requires the expected number of passes; a chart that fails to render cannot pass silently.
# Usage: labs/03-kubernetes/tests/policy-check.sh   (needs kyverno and helm on PATH)
set -euo pipefail

cd "$(dirname "$0")/.."
policies=(policies/allowed-registry.yaml policies/image-by-digest.yaml policies/require-requests-limits.yaml)
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
failures=0
pass() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; failures=$((failures + 1)); }

echo "== P1 kyverno test"
if kyverno test policies/tests > "${work}/test.txt" 2>&1; then
  pass "P1 $(grep 'Test Summary' "${work}/test.txt")"
else
  cat "${work}/test.txt"
  bad "P1 kyverno test failed"
fi

echo "== P2 rendered web chart (digest from gitops/web/values.yaml)"
digest=$(awk '/^ *digest:/ {print $2; exit}' gitops/web/values.yaml)
[[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]] || { bad "P2 no valid digest in gitops/web/values.yaml: '${digest}'"; digest=""; }
if [[ -n "${digest}" ]] && helm template web charts/web -n team-web -f gitops/web/values.yaml > "${work}/web.yaml"; then
  # Every Deployment/Job/CronJob/Pod must be checked by all 3 policies.
  workloads=$(grep -cE '^kind: (Deployment|Job|CronJob|Pod)$' "${work}/web.yaml" || true)
  want=$(( workloads * ${#policies[@]} ))
  if kyverno apply "${policies[@]}" -r "${work}/web.yaml" > "${work}/apply.txt" 2>&1; then rc=0; else rc=$?; fi
  summary=$(grep -E '^pass: ' "${work}/apply.txt" || true)
  passes=$(sed -E 's/^pass: ([0-9]+).*/\1/' <<<"${summary}")
  if (( rc == 0 && workloads > 0 )) && [[ "${passes}" == "${want}" ]]; then
    pass "P2 ${workloads} workload(s) x ${#policies[@]} policies: ${summary}"
  else
    cat "${work}/apply.txt"
    bad "P2 exit ${rc}, ${workloads} workload(s), expected ${want} passes, got '${summary}'"
  fi
else
  bad "P2 the chart did not render with gitops/web/values.yaml"
fi

echo "== P3 the check can fail (bad examples)"
if kyverno apply "${policies[@]}" -r policies/tests/resources.yaml > "${work}/neg.txt" 2>&1; then
  bad "P3 kyverno apply exited 0 on the bad examples"
else
  pass "P3 bad examples refused: $(grep -E '^pass: ' "${work}/neg.txt")"
fi

echo
if (( failures == 0 )); then echo "All policy checks passed"; else echo "${failures} check(s) FAILED"; exit 1; fi
