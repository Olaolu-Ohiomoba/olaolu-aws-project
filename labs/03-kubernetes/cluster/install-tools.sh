#!/usr/bin/env bash
# Installs the pinned Lab 3 tools (kind, kubectl, Helm, cosign, Trivy, Kyverno CLI) into ~/.local/bin.
# Every download is checked against the SHA-256 in versions.env; Helm's signature is
# also checked against a pinned key fingerprint, and the Sigstore signatures of Trivy and the
# Kyverno CLI with cosign against their exact release workflows. Any mismatch stops the script
# before anything is installed.
# Usage: labs/03-kubernetes/cluster/install-tools.sh [tool ...]
#   no arguments = all tools; e.g. `install-tools.sh cosign trivy` (the image CI jobs).
#   INSTALL_DIR overrides the destination (CI uses a folder under $RUNNER_TEMP).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/versions.env
source "${here}/versions.env"

dest="${INSTALL_DIR:-${HOME}/.local/bin}"
work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT
mkdir -p "${dest}"

fail() { echo "ERROR: $*" >&2; exit 1; }

all_tools=(kind kubectl helm cosign trivy kyverno)
if (($#)); then tools=("$@"); else tools=("${all_tools[@]}"); fi
for t in "${tools[@]}"; do
  [[ " ${all_tools[*]} " == *" ${t} "* ]] || fail "unknown tool '${t}' (known: ${all_tools[*]})"
done
want() { [[ " ${tools[*]} " == *" $1 "* ]]; }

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
if want kind; then
download "https://github.com/kubernetes-sigs/kind/releases/download/${KIND_VERSION}/kind-linux-amd64" "${work}/kind"
check_sha256 "${work}/kind" "${KIND_SHA256}" "kind ${KIND_VERSION}"
fi

# --- kubectl ------------------------------------------------------------
if want kubectl; then
download "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" "${work}/kubectl"
check_sha256 "${work}/kubectl" "${KUBECTL_SHA256}" "kubectl ${KUBECTL_VERSION}"
fi

# --- Helm: checksum, then signature -------------------------------------
if want helm; then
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
fi

# --- cosign: checksum only (it is the tool that checks signatures) -------
# Also fetched (not installed) when only Trivy or Kyverno is wanted: their checks need it.
if want cosign || want trivy || want kyverno; then
download "https://github.com/sigstore/cosign/releases/download/${COSIGN_VERSION}/cosign-linux-amd64" "${work}/cosign"
check_sha256 "${work}/cosign" "${COSIGN_SHA256}" "cosign ${COSIGN_VERSION}"
chmod 0755 "${work}/cosign"
fi

# --- Trivy: checksum, then Sigstore signature from its release workflow --
if want trivy; then
trivy_ver="${TRIVY_VERSION#v}"
trivy_tgz="trivy_${trivy_ver}_Linux-64bit.tar.gz"
trivy_url="https://github.com/aquasecurity/trivy/releases/download/${TRIVY_VERSION}"
download "${trivy_url}/${trivy_tgz}" "${work}/${trivy_tgz}"
check_sha256 "${work}/${trivy_tgz}" "${TRIVY_SHA256}" "trivy ${TRIVY_VERSION}"
download "${trivy_url}/${trivy_tgz}.sigstore.json" "${work}/${trivy_tgz}.sigstore.json"
"${work}/cosign" verify-blob "${work}/${trivy_tgz}" \
  --bundle "${work}/${trivy_tgz}.sigstore.json" \
  --certificate-identity "${TRIVY_SIGNER_WORKFLOW}@refs/tags/${TRIVY_VERSION}" \
  --certificate-oidc-issuer "${TRIVY_SIGNER_ISSUER}" >/dev/null 2>&1 \
  || fail "trivy ${TRIVY_VERSION}: signature did not verify for ${TRIVY_SIGNER_WORKFLOW}@refs/tags/${TRIVY_VERSION}"
echo "trivy ${TRIVY_VERSION}: signature OK (${TRIVY_SIGNER_WORKFLOW}@refs/tags/${TRIVY_VERSION})"
tar -xzf "${work}/${trivy_tgz}" -C "${work}" trivy
fi

# --- Kyverno CLI: checksum, then Sigstore signature from its release workflow --
if want kyverno; then
kyv_tgz="kyverno-cli_${KYVERNO_VERSION}_linux_x86_64.tar.gz"
kyv_url="https://github.com/kyverno/kyverno/releases/download/${KYVERNO_VERSION}"
download "${kyv_url}/${kyv_tgz}" "${work}/${kyv_tgz}"
check_sha256 "${work}/${kyv_tgz}" "${KYVERNO_SHA256}" "kyverno ${KYVERNO_VERSION}"
download "${kyv_url}/${kyv_tgz}.sigstore.json" "${work}/${kyv_tgz}.sigstore.json"
"${work}/cosign" verify-blob "${work}/${kyv_tgz}" \
  --bundle "${work}/${kyv_tgz}.sigstore.json" \
  --certificate-identity "${KYVERNO_SIGNER_WORKFLOW}@refs/tags/${KYVERNO_VERSION}" \
  --certificate-oidc-issuer "${KYVERNO_SIGNER_ISSUER}" >/dev/null 2>&1 \
  || fail "kyverno ${KYVERNO_VERSION}: signature did not verify for ${KYVERNO_SIGNER_WORKFLOW}@refs/tags/${KYVERNO_VERSION}"
echo "kyverno ${KYVERNO_VERSION}: signature OK (${KYVERNO_SIGNER_WORKFLOW}@refs/tags/${KYVERNO_VERSION})"
tar -xzf "${work}/${kyv_tgz}" -C "${work}" kyverno
fi

# --- install only after every check passed ------------------------------
want kind && install -m 0755 "${work}/kind" "${dest}/kind"
want kubectl && install -m 0755 "${work}/kubectl" "${dest}/kubectl"
want helm && install -m 0755 "${work}/linux-amd64/helm" "${dest}/helm"
want cosign && install -m 0755 "${work}/cosign" "${dest}/cosign"
want trivy && install -m 0755 "${work}/trivy" "${dest}/trivy"
want kyverno && install -m 0755 "${work}/kyverno" "${dest}/kyverno"

echo "Installed into ${dest}:"
if want kind; then "${dest}/kind" version; fi
if want kubectl; then "${dest}/kubectl" version --client; fi
if want helm; then "${dest}/helm" version --short; fi
if want cosign; then "${dest}/cosign" version 2>/dev/null | grep -E '^GitVersion'; fi
if want trivy; then "${dest}/trivy" --version | head -1; fi
if want kyverno; then "${dest}/kyverno" version 2>/dev/null | head -1; fi
