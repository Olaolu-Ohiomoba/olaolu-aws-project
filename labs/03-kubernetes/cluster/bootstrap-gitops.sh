#!/usr/bin/env bash
# Hands the Lab 3 cluster to Git (ADR-002, Phase 5): installs ONLY Argo CD, from its pinned
# Helm chart (SHA-256 + PGP provenance checked against the pinned key), then creates the root
# Application. Argo CD installs everything else from labs/03-kubernetes/gitops/.
# Usage: labs/03-kubernetes/cluster/bootstrap-gitops.sh [revision]
#   revision: branch or commit SHA the Applications track (default: main). CI passes the pull
#   request's exact commit SHA, so it tests what will be merged.
# Run after up.sh. Waits until every Application is Synced and Healthy; prints the time taken.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/versions.env
source "${here}/versions.env"
revision="${1:-main}"
repo_url="${REPO_URL:-https://github.com/Olaolu-Ohiomoba/olaolu-aws-project.git}"
ctx="kind-lab3"
ns=argocd
k() { kubectl --context "${ctx}" "$@"; }
fail() { echo "ERROR: $*" >&2; exit 1; }

[[ "${revision}" =~ ^[A-Za-z0-9._/-]+$ ]] || fail "revision '${revision}' contains unexpected characters"
k get nodes >/dev/null 2>&1 || fail "cluster context ${ctx} not reachable: run up.sh first"
if k get ns "${ns}" >/dev/null 2>&1; then
  fail "namespace ${ns} already exists: bootstrap runs once per cluster (down.sh, up.sh)"
fi

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
start=$(date +%s)

# --- chart: checksum, then signature --------------------------------------
chart="argo-cd-${ARGOCD_CHART_VERSION}.tgz"
base="https://github.com/argoproj/argo-helm/releases/download/argo-cd-${ARGOCD_CHART_VERSION}"
curl -fsSL --retry 3 -o "${work}/${chart}" "${base}/${chart}"
curl -fsSL --retry 3 -o "${work}/${chart}.prov" "${base}/${chart}.prov"
got="$(sha256sum "${work}/${chart}" | cut -d' ' -f1)"
[[ "${got}" == "${ARGOCD_CHART_SHA256}" ]] || fail "${chart}: SHA-256 ${got}, expected ${ARGOCD_CHART_SHA256}"
echo "${chart}: SHA-256 OK"

curl -fsSL --retry 3 -o "${work}/key.asc" https://argoproj.github.io/argo-helm/pgp_keys.asc
export GNUPGHOME="${work}/gnupg"   # throwaway keyring: the user's keyring is not touched
mkdir -m 0700 "${GNUPGHOME}"
gpg --batch --quiet --dearmor -o "${work}/key.gpg" "${work}/key.asc"
verify="$(helm verify "${work}/${chart}" --keyring "${work}/key.gpg" 2>&1)" \
  || fail "${chart}: signature did not verify: ${verify}"
grep -q "Using Key With Fingerprint: ${ARGOCD_CHART_SIGNING_KEY_FPR}$" <<<"${verify}" \
  || fail "${chart}: not signed by the pinned key ${ARGOCD_CHART_SIGNING_KEY_FPR}"
echo "${chart}: signature OK (key ${ARGOCD_CHART_SIGNING_KEY_FPR})"

# --- namespace: Pod Security restricted (the chart's pods meet it; checked 2026-12-22) --------
k create namespace "${ns}" >/dev/null
for mode in enforce warn audit; do
  k label namespace "${ns}" "pod-security.kubernetes.io/${mode}=restricted" \
    "pod-security.kubernetes.io/${mode}-version=v1.36" >/dev/null
done

# --- Argo CD ----------------------------------------------------------------
# Images by digest: "repository:tag@sha256:..." split into repository and "tag@digest".
# dex (single sign-on) and notifications are not used in this lab.
# The Application health check lets sync waves wait for a child Application to be Healthy.
cat >"${work}/values.yaml" <<EOF
global:
  image:
    repository: ${ARGOCD_IMAGE%%:*}
    tag: ${ARGOCD_IMAGE#*:}
redis:
  image:
    repository: ${ARGOCD_REDIS_IMAGE%%:*}
    tag: ${ARGOCD_REDIS_IMAGE#*:}
dex:
  enabled: false
notifications:
  enabled: false
configs:
  cm:
    resource.customizations.health.argoproj.io_Application: |
      hs = {}
      hs.status = "Progressing"
      hs.message = ""
      if obj.status ~= nil and obj.status.health ~= nil then
        hs.status = obj.status.health.status
        if obj.status.health.message ~= nil then hs.message = obj.status.health.message end
      end
      return hs
EOF
helm --kube-context "${ctx}" install argocd "${work}/${chart}" -n "${ns}" \
  -f "${work}/values.yaml" --wait --timeout 5m >/dev/null
echo "Argo CD installed in $(( $(date +%s) - start )) s"

# Initial admin password (ADR-002): shown once on a laptop, never in CI logs; then deleted.
if [[ -z "${CI:-}" ]]; then
  pw="$(k -n "${ns}" get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d)"
  echo "Argo CD admin password (shown once; do not paste or save it anywhere): ${pw}"
fi
k -n "${ns}" delete secret argocd-initial-admin-secret >/dev/null

# --- root Application: renders gitops/root, which creates the child Applications ---------
k apply -f - >/dev/null <<EOF
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: root
  namespace: ${ns}
spec:
  project: default
  source:
    repoURL: ${repo_url}
    targetRevision: ${revision}
    path: labs/03-kubernetes/gitops/root
    helm:
      parameters:
        - name: revision
          value: "${revision}"
        - name: repoURL
          value: ${repo_url}
  destination:
    server: https://kubernetes.default.svc
    namespace: ${ns}
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
EOF
echo "Root Application created (revision ${revision})"

# --- wait: every Application Synced and Healthy --------------------------------------
deadline=$(( $(date +%s) + 600 ))
next_report=$(( $(date +%s) + 30 ))
while :; do
  table="$(k -n "${ns}" get applications \
    -o jsonpath='{range .items[*]}{.metadata.name} {.status.sync.status} {.status.health.status}{"\n"}{end}')"
  total=$(grep -c . <<<"${table}" || true)
  ready=$(grep -c ' Synced Healthy$' <<<"${table}" || true)
  if (( total > 1 && ready == total )); then break; fi
  if (( $(date +%s) > deadline )); then
    echo "${table}"
    k -n "${ns}" get applications -o jsonpath='{range .items[*]}{.metadata.name}: {.status.conditions[*].message}{"\n"}{end}'
    fail "Applications not all Synced and Healthy after 10 minutes"
  fi
  if (( $(date +%s) >= next_report )); then   # progress every 30 s, so a stuck sync is visible
    echo "waiting ($(( $(date +%s) - start )) s): ${ready:-0}/${total:-0} ready; $(tr '\n' ';' <<<"${table}")"
    next_report=$(( $(date +%s) + 30 ))
  fi
  sleep 5
done
echo "${table}"
echo "GitOps bootstrap complete: ${total} Applications Synced and Healthy in $(( $(date +%s) - start )) s"
