#!/usr/bin/env bash
# Builds the Lab 3 app and leaker images, smoke-tests them, and runs the Trivy gate.
# One script for the laptop, the PR job (lab3-image) and the publish workflow, so all
# three check exactly the same things. Pushes nothing.
#
# Usage (from anywhere): labs/03-kubernetes/image/build-and-check.sh <app-ref> <leaker-ref> [app-version]
#   e.g. build-and-check.sh lab3-app:local lab3-leaker:local
# Needs: docker, curl, trivy on PATH (install-tools.sh cosign trivy).
#
# Smoke tests (each container: --read-only, --cap-drop ALL, no-new-privileges):
#   app:    /health 200; page shows APP_SERVER_NAME; process uid/gid 65534; /app not
#           writable; SIGTERM -> exit 0
#   leaker: LEAK_MAX_MB=15 -> exit 0; 64 MiB memory limit -> killed, exit 137
# Gate: trivy --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 on both images.
# Every check runs; the script exits 1 at the end if any failed.
set -uo pipefail

app=${1:?app image ref}
leaker=${2:?leaker image ref}
version=${3:-dev}
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
failed=0
ok() { echo "ok    $*"; }
bad() { echo "FAIL  $*"; failed=1; }
containers=()
cleanup() { ((${#containers[@]})) && docker rm -f "${containers[@]}" >/dev/null 2>&1; true; }
trap cleanup EXIT
hardened=(--read-only --cap-drop ALL --security-opt no-new-privileges)

echo "== Build (context = repository root; each Dockerfile has its own .dockerignore)"
docker build --quiet -f "${root}/labs/03-kubernetes/image/app.Dockerfile" \
  --build-arg "APP_VERSION=${version}" -t "${app}" "${root}" >/dev/null || { echo "FAIL  app build"; exit 1; }
docker build --quiet -f "${root}/labs/03-kubernetes/image/leaker.Dockerfile" \
  -t "${leaker}" "${root}" >/dev/null || { echo "FAIL  leaker build"; exit 1; }
ok "built ${app} and ${leaker}"

echo "== Smoke test: app"
c=$(docker run -d "${hardened[@]}" -p 127.0.0.1::8080 -e APP_SERVER_NAME=smoke-test "${app}")
containers+=("${c}")
port=""
for _ in $(seq 1 50); do
  port=$(docker port "${c}" 8080/tcp 2>/dev/null | head -1 | sed 's/.*://')
  [[ -n "${port}" ]] && curl -s -o /dev/null "http://127.0.0.1:${port}/health" && break
  sleep 0.2
done
code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${port:-0}/health")
if [[ "${code}" == 200 ]]; then ok "/health 200"; else bad "/health returned ${code} ($(docker logs "${c}" 2>&1 | tail -1))"; fi
if grep -q 'Served by <b>smoke-test</b>' <<<"$(curl -s "http://127.0.0.1:${port:-0}/")"; then
  ok "page shows APP_SERVER_NAME"
else
  bad "page does not show APP_SERVER_NAME"
fi
ids=$(docker exec "${c}" python3 -I -c 'import os; print(os.getuid(), os.getgid())' 2>&1)
if [[ "${ids}" == "65534 65534" ]]; then ok "process uid/gid 65534 65534"; else bad "process uid/gid: ${ids}"; fi
if docker exec "${c}" python3 -I -c 'open("/app/x", "w")' >/dev/null 2>&1; then
  bad "/app is writable"
else
  ok "/app not writable"
fi
docker stop -t 5 "${c}" >/dev/null
rc=$(docker inspect -f '{{.State.ExitCode}}' "${c}")
if [[ "${rc}" == 0 ]]; then ok "SIGTERM -> exit 0"; else bad "SIGTERM -> exit ${rc}"; fi

echo "== Smoke test: leaker"
docker run --rm "${hardened[@]}" -e LEAK_STEP_MB=5 -e LEAK_INTERVAL_S=0 -e LEAK_MAX_MB=15 "${leaker}" >/dev/null
rc=$?
if [[ "${rc}" == 0 ]]; then ok "LEAK_MAX_MB=15 -> exit 0"; else bad "LEAK_MAX_MB=15 -> exit ${rc}"; fi
docker run --rm "${hardened[@]}" --memory 64m --memory-swap 64m \
  -e LEAK_STEP_MB=10 -e LEAK_INTERVAL_S=0 "${leaker}" >/dev/null
rc=$?
if [[ "${rc}" == 137 ]]; then ok "64 MiB limit -> killed, exit 137"; else bad "64 MiB limit -> exit ${rc} (expected 137)"; fi

echo "== Trivy gate (HIGH,CRITICAL, fixable only)"
trivy --version | head -1
for img in "${app}" "${leaker}"; do
  if trivy image --quiet --scanners vuln --severity HIGH,CRITICAL --ignore-unfixed \
       --exit-code 1 --format table "${img}"; then
    ok "trivy: no fixable HIGH/CRITICAL in ${img}"
  else
    bad "trivy: fixable HIGH/CRITICAL (or scan error) in ${img}"
  fi
done

if ((failed)); then echo "RESULT: FAILED"; exit 1; fi
echo "RESULT: all checks passed"
