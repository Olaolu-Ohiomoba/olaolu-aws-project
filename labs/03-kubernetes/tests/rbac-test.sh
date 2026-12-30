#!/usr/bin/env bash
# Access test (ADR-003, Phase 6): proves who can and cannot do what, with REAL short-lived client
# certificates (not impersonation), so the certificate -> username/group mapping is tested too.
# Usage: labs/03-kubernetes/tests/rbac-test.sh   (after bootstrap-gitops.sh; exit 1 on any FAIL)
# Issues 1-hour certificates for 4 test identities through cluster/issue-cert.sh (break-glass
# admin approves them), then checks every row of the matrix below.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dir="${HOME}/.kube/lab3"
pass=0; failed=0
ok()  { echo "PASS  $*"; pass=$((pass + 1)); }
bad() { echo "FAIL  $*"; failed=$((failed + 1)); }

# identity -> group. "outsider" gets a group that nothing is bound to.
declare -A group=([olu-viewer]=platform-viewers [web-dev]=team-web-devs [batch-dev]=team-batch-devs [outsider]=no-bindings)
for id in "${!group[@]}"; do
  "${here}/../cluster/issue-cert.sh" "${id}" "${group[${id}]}" 1 >/dev/null
done
kid() { local id="$1"; shift; kubectl --kubeconfig "${dir}/${id}.kubeconfig" "$@"; }

# 1. Identity: the API server reads username from CN and group from O.
for id in "${!group[@]}"; do
  who="$(kid "${id}" auth whoami -o jsonpath='{.status.userInfo.username} {.status.userInfo.groups}')"
  if [[ "${who}" == "${id} "*"\"${group[${id}]}\""* ]]; then ok "I0 ${id}: identity '${who}'"; else bad "I0 ${id}: identity '${who}'"; fi
done

# 2. Matrix: identity | verb | resource | namespace (- = cluster-wide) | expected (yes/no)
matrix="
olu-viewer|list|pods|-|yes
olu-viewer|get|pods/log|team-web|yes
olu-viewer|list|deployments|kyverno|yes
olu-viewer|list|secrets|argocd|no
olu-viewer|get|secrets|team-web|no
olu-viewer|create|pods/exec|team-web|no
olu-viewer|create|pods/portforward|team-web|no
olu-viewer|patch|deployments|team-web|no
olu-viewer|update|deployments/scale|kyverno|no
olu-viewer|delete|pods|team-web|no
olu-viewer|delete|validatingadmissionpolicybindings|-|no
olu-viewer|delete|validatingwebhookconfigurations|-|no
olu-viewer|create|clusterrolebindings|-|no
olu-viewer|update|certificatesigningrequests/approval|-|no
olu-viewer|impersonate|users|-|no
web-dev|list|pods|team-web|yes
web-dev|get|pods/log|team-web|yes
web-dev|list|pods|team-batch|no
web-dev|list|pods|argocd|no
web-dev|list|secrets|team-web|no
web-dev|patch|deployments|team-web|no
web-dev|create|pods/exec|team-web|no
batch-dev|list|jobs|team-batch|yes
batch-dev|list|pods|team-web|no
outsider|list|pods|team-web|no
outsider|list|pods|-|no
"
while IFS='|' read -r id verb res ns want; do
  [[ -z "${id}" ]] && continue
  if [[ "${ns}" == "-" ]]; then scope=(--all-namespaces); [[ "${res}" == pods ]] || scope=(); else scope=(-n "${ns}"); fi
  got="$(kid "${id}" auth can-i "${verb}" "${res}" "${scope[@]}" 2>/dev/null || true)"
  line="M  ${id} ${verb} ${res} ${ns}: want ${want}, got ${got:-error}"
  if [[ "${got}" == "${want}" ]]; then ok "${line}"; else bad "${line}"; fi
done <<<"${matrix}"

# 3. Real attempts (not only can-i): the viewer cannot change or read secrets.
forbidden() { # $1 label; rest: command. PASS only if refused with Forbidden.
  local label="$1"; shift; local out
  if out="$("$@" 2>&1)"; then bad "${label}: allowed"; return; fi
  if grep -q Forbidden <<<"${out}"; then ok "${label}: Forbidden"; else bad "${label}: failed for another reason: ${out}"; fi
}
forbidden "R1 viewer scales web (server dry run)" kid olu-viewer -n team-web scale deploy web --replicas=1 --dry-run=server
forbidden "R2 viewer reads Argo CD secrets" kid olu-viewer -n argocd get secrets
forbidden "R3 viewer deletes the Kyverno protection" kid olu-viewer delete validatingadmissionpolicybinding protect-kyverno-admission-controller --dry-run=server
forbidden "R4 web-dev deletes a web pod" kid web-dev -n team-web delete pod -l app.kubernetes.io/name=web --dry-run=server

echo "Result: ${pass} passed, ${failed} failed"
(( failed == 0 ))
