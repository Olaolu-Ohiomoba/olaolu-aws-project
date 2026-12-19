#!/usr/bin/env bash
# Installs the pinned Lab 3 tools (kind, kubectl, Helm) into ~/.local/bin.
# Every download is checked against the SHA-256 in versions.env; Helm's signature is
# also checked against a pinned key fingerprint. Any mismatch stops the script
# before anything is installed.
# Usage: labs/03-kubernetes/cluster/install-tools.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/versions.env
source "${here}/versions.env"

dest="${HOME}/.local/bin"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir -p "${dest}"

fail() { echo "ERROR: $*" >&2; exit 1; }

download() { # url file
  curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 -o "$2" "$1"
}

check_sha256() { # file expected_sha256 label
  local actual
  actual="$(sha256sum "$1" | cut -d' ' -f1)"
  [[ "${actual}" == "$2" ]] || fail "$3: checksum mismatch (expected $2, got ${actual})"
  echo "$3: SHA-256 OK (${actual})"
}

# --- kind ---------------------------------------------------------------
download "https://github.com/kubernetes-sigs/kind/releases/download/${KIND_VERSION}/kind-linux-amd64" "${work}/kind"
check_sha256 "${work}/kind" "${KIND_SHA256}" "kind ${KIND_VERSION}"

# --- kubectl ------------------------------------------------------------
download "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" "${work}/kubectl"
check_sha256 "${work}/kubectl" "${KUBECTL_SHA256}" "kubectl ${KUBECTL_VERSION}"

# --- Helm: checksum, then signature -------------------------------------
helm_tgz="helm-${HELM_VERSION}-linux-amd64.tar.gz"
download "https://get.helm.sh/${helm_tgz}" "${work}/${helm_tgz}"
check_sha256 "${work}/${helm_tgz}" "${HELM_SHA256}" "helm ${HELM_VERSION}"

download "https://github.com/helm/helm/releases/download/${HELM_VERSION}/${helm_tgz}.asc" "${work}/${helm_tgz}.asc"
download "https://raw.githubusercontent.com/helm/helm/${HELM_VERSION}/KEYS" "${work}/KEYS"
export GNUPGHOME="${work}/gnupg"          # throwaway keyring: the user's keyring is not touched
mkdir -m 700 "${GNUPGHOME}"
gpg --batch --quiet --import "${work}/KEYS" 2>/dev/null
signer="$(gpg --batch --status-fd 1 --verify "${work}/${helm_tgz}.asc" "${work}/${helm_tgz}" 2>/dev/null \
  | awk '$2 == "VALIDSIG" {print $3}')" || true
[[ -n "${signer}" ]] || fail "helm ${HELM_VERSION}: signature did not verify"
[[ "${signer}" == "${HELM_SIGNING_KEY_FPR}" ]] \
  || fail "helm ${HELM_VERSION}: signed by ${signer}, expected ${HELM_SIGNING_KEY_FPR}"
echo "helm ${HELM_VERSION}: signature OK (key ${signer})"

tar -xzf "${work}/${helm_tgz}" -C "${work}" linux-amd64/helm

# --- install only after every check passed ------------------------------
install -m 0755 "${work}/kind" "${dest}/kind"
install -m 0755 "${work}/kubectl" "${dest}/kubectl"
install -m 0755 "${work}/linux-amd64/helm" "${dest}/helm"

echo "Installed into ${dest}:"
"${dest}/kind" version
"${dest}/kubectl" version --client
"${dest}/helm" version --short
