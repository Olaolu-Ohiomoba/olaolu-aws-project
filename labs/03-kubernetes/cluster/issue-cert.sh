#!/usr/bin/env bash
# Issues a short-lived client certificate for a person through the Kubernetes Certificates API
# (ADR-003, Phase 6) and writes a kubeconfig that uses it.
# Usage: labs/03-kubernetes/cluster/issue-cert.sh <user> <group> [hours]
#   user:  the certificate's common name = the Kubernetes username (e.g. olu-viewer)
#   group: the certificate's organisation = the Kubernetes group (e.g. platform-viewers)
#   hours: lifetime, 1-12 (default 8: one session). Kubernetes cannot revoke a client
#          certificate, so the short lifetime is the control.
# The private key is created here, never leaves the laptop and is never printed. Approving the
# request needs the admin kubeconfig: one of the listed break-glass tasks (ADR-003).
# Output: ~/.kube/lab3/<user>.kubeconfig (mode 600). Use: kubectl --kubeconfig <file> ...
set -euo pipefail

ctx="kind-lab3"
fail() { echo "ERROR: $*" >&2; exit 1; }
[[ $# -ge 2 && $# -le 3 ]] || fail "usage: issue-cert.sh <user> <group> [hours]"
user="$1"; group="$2"; hours="${3:-8}"

# Names: lower-case letters, digits and dashes only. Refuse the built-in groups: a certificate
# in system:masters (or kubeadm:cluster-admins) would be a second cluster-admin that cannot be
# revoked; anything starting with system: belongs to Kubernetes itself.
name_re='^[a-z][a-z0-9-]{1,40}$'
[[ "${user}" =~ ${name_re} ]] || fail "user '${user}': use lower-case letters, digits, dashes"
[[ "${group}" =~ ${name_re} ]] || fail "group '${group}': use lower-case letters, digits, dashes (no system: groups)"
[[ "${group}" != kubeadm* && "${user}" != kubeadm* ]] || fail "kubeadm groups and users are refused"
if ! [[ "${hours}" =~ ^[0-9]+$ ]] || (( hours < 1 || hours > 12 )); then fail "hours must be 1-12"; fi

kubectl --context "${ctx}" get --raw /readyz >/dev/null 2>&1 || fail "cluster ${ctx} not reachable: run up.sh first"

dir="${HOME}/.kube/lab3"
mkdir -p "${dir}"; chmod 700 "${dir}"
key="${dir}/${user}.key"; crt="${dir}/${user}.crt"; cfg="${dir}/${user}.kubeconfig"
csr_name="lab3-${user}-$(date +%s)"
work="$(mktemp -d)"
trap 'rm -rf "${work}"; kubectl --context "${ctx}" delete csr "${csr_name}" --ignore-not-found >/dev/null 2>&1 || true' EXIT

# 1. Key (ECDSA P-256) and certificate request, made locally.
(umask 077; openssl ecparam -name prime256v1 -genkey -noout -out "${key}")
openssl req -new -key "${key}" -subj "/CN=${user}/O=${group}" -out "${work}/req.csr" 2>/dev/null

# 2. Send it to the cluster's client-certificate signer, with the lifetime.
kubectl --context "${ctx}" apply -f - >/dev/null <<EOF
apiVersion: certificates.k8s.io/v1
kind: CertificateSigningRequest
metadata:
  name: ${csr_name}
spec:
  request: $(base64 -w0 < "${work}/req.csr")
  signerName: kubernetes.io/kube-apiserver-client
  expirationSeconds: $(( hours * 3600 ))
  usages: [client auth]
EOF

# 3. Approve (admin, break-glass task) and wait for the signed certificate.
kubectl --context "${ctx}" certificate approve "${csr_name}" >/dev/null
for _ in $(seq 1 30); do
  cert_b64="$(kubectl --context "${ctx}" get csr "${csr_name}" -o jsonpath='{.status.certificate}')"
  [[ -n "${cert_b64}" ]] && break
  sleep 1
done
[[ -n "${cert_b64}" ]] || fail "certificate not issued within 30 s"
base64 -d <<<"${cert_b64}" > "${crt}"

# 4. Kubeconfig: the kind cluster's server and CA, this user's certificate and key (embedded).
server="$(kubectl config view --raw -o jsonpath="{.clusters[?(@.name==\"${ctx}\")].cluster.server}")"
ca="$(kubectl config view --raw -o jsonpath="{.clusters[?(@.name==\"${ctx}\")].cluster.certificate-authority-data}")"
[[ -n "${server}" && -n "${ca}" ]] || fail "could not read server/CA for ${ctx}"
(umask 077; cat > "${cfg}" <<EOF
apiVersion: v1
kind: Config
clusters:
- name: lab3
  cluster: {server: ${server}, certificate-authority-data: ${ca}}
users:
- name: ${user}
  user: {client-certificate-data: $(base64 -w0 < "${crt}"), client-key-data: $(base64 -w0 < "${key}")}
contexts:
- name: ${user}@lab3
  context: {cluster: lab3, user: ${user}}
current-context: ${user}@lab3
EOF
)
rm -f "${key}"   # the key now lives only inside the mode-600 kubeconfig

# 5. Show what was issued (subject and expiry only).
echo "Issued: $(openssl x509 -in "${crt}" -noout -subject | sed 's/^subject=//')"
echo "Valid until: $(openssl x509 -in "${crt}" -noout -enddate | cut -d= -f2)"
echo "Kubeconfig: ${cfg}"
