#!/usr/bin/env bash
# Proves the team guardrails WORK, not just that the objects exist (P4-5; Kyverno checks Phase 5).
# Expects: cluster/up.sh, then cluster/bootstrap-gitops.sh (Argo CD installs platform/teams,
# Kyverno, its policies and the web chart as release "web" in team-web).
#
# Admission (what the API server lets in):
#   A1  a root pod is rejected by Pod Security "restricted" in every team namespace
#   A2  a container with no resources gets the LimitRange defaults
#   A3  a container asking for more than the LimitRange maximum is rejected
#   A4  a test Deployment asking for 5 more pods next to web's 2 stops at the quota (6 pods) and
#       reports "exceeded quota" (Phase 5: no longer scales web itself, which Argo CD self-heal reverts)
#   A5  a NodePort Service is refused by the quota (services.nodeports: 0)
# Kyverno (Phase 5; the pods below meet Pod Security restricted, so Kyverno is the one that
# decides; server dry runs, nothing is created):
#   K1  an image from another registry is refused (allowed-registry)
#   K2  an image by tag, not digest, is refused (image-by-digest)
#   K3  a Deployment by tag is refused before any pod exists (autogen)
#   K4  a container without limits is refused where no LimitRange fills them in (require-requests-limits)
#   K5  kube-system is excluded: an outside image is admitted there (the CLI can't test exclusions)
#   K6  scaling Kyverno's admission controller to 0, or deleting it, is refused (protect-kyverno;
#       at 0 Kyverno removes its own webhook and pods get in unchecked: drill O1)
#   K7  Kyverno hung (its process frozen with SIGSTOP; the webhook stays, nothing answers): a valid
#       team pod is refused (fail closed). A NetworkPolicy block was tried first and is unreliable:
#       I believe the API server keeps using its open connection to Kyverno (found in 5E).
# Network (what the NetworkPolicies let through), baseline first:
#   N1  baseline: a pod in a namespace with NO policies reaches the internet and
#       resolves the web Service, so later "blocked" results mean policy, not a broken client
#   N2  DNS works from a team namespace (allow-dns-egress)
#   N3  load-test -> web is allowed, and more than one web pod answers through the Service
#   N4  team-batch -> web is blocked (team-batch egress)
#   N5  no-policy namespace -> web is blocked (team-web ingress on its own)
#   N6  web pod -> internet is blocked (team-web egress)
#   N7  no-policy namespace -> team-batch pod is blocked (team-batch ingress; added
#       after failure test F2 showed nothing covered it)
# Every client is the app image itself (already on the nodes; no extra image).
# Exits 1 if any check fails. Removes everything it created.
# Usage: labs/03-kubernetes/tests/guardrails-test.sh <app-image@digest>
set -euo pipefail

image=${1:?usage: guardrails-test.sh <app-image@digest>}
ctx=kind-lab3
probe_ns=guardrails-probe
web_url=http://web.team-web.svc.cluster.local/
web_host=web.team-web.svc.cluster.local
internet=1.1.1.1:443
failures=0

k() { kubectl --context "${ctx}" "$@"; }
pass() { echo "PASS  $*"; }
bad() { echo "FAIL  $*"; failures=$((failures + 1)); }
die() { echo "ERROR: $*" >&2; exit 1; }

k get deploy/web -n team-web >/dev/null 2>&1 || die "release web not found in team-web: install the chart first"

cleanup() {
  k -n team-web delete deploy quota-probe --ignore-not-found --wait=false >/dev/null 2>&1 || true
  [[ -n "${frozen:-}" ]] && docker exec "${frozen% *}" kill -CONT "${frozen#* }" >/dev/null 2>&1 || true
  for ns in load-test team-batch; do
    k -n "${ns}" delete pod client --ignore-not-found --grace-period=1 --wait=false >/dev/null 2>&1 || true
  done
  k -n team-batch delete pod no-resources --ignore-not-found --grace-period=1 --wait=false >/dev/null 2>&1 || true
  k delete namespace "${probe_ns}" --ignore-not-found --wait=false >/dev/null 2>&1 || true
}
trap cleanup EXIT

# A previous run deletes without waiting: wait until its objects are really gone.
k wait --for=delete "namespace/${probe_ns}" --timeout=120s >/dev/null 2>&1 || true
for ns in load-test team-batch; do
  k -n "${ns}" wait --for=delete pod/client --timeout=60s >/dev/null 2>&1 || true
done

pod_sc='securityContext: {runAsNonRoot: true, seccompProfile: {type: RuntimeDefault}}'
ctr_sc='securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: [ALL]}}'

# Client pod: the app itself, so it also LISTENS on 8080: N7 connects to it, and a
# pod with nothing listening would refuse the connection even with no policy.
# Resources stated: guardrails-probe has no LimitRange, and Kyverno requires them (Phase 5;
# A2 still proves the LimitRange defaults).
client() { # namespace
  k -n "$1" apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Pod
metadata: {name: client}
spec:
  automountServiceAccountToken: false
  terminationGracePeriodSeconds: 1
  ${pod_sc}
  containers:
    - name: client
      image: ${image}
      imagePullPolicy: IfNotPresent
      env: [{name: APP_SERVER_NAME, value: client}]
      ${ctr_sc}
      resources: {requests: {cpu: 50m, memory: 32Mi}, limits: {cpu: 200m, memory: 64Mi}}
EOF
}

# Network probe run inside a pod. Prints one word: OK, TIMEOUT, REFUSED, DNSFAIL or
# OTHER (exit 0 only for OK). "http" prints the pod names that answered.
read -r -d '' probe_py <<'PY' || true
import re, socket, sys, urllib.request
mode, target = sys.argv[1], sys.argv[2]
try:
    if mode == "dns":
        print("OK", socket.gethostbyname(target))
    elif mode == "tcp":
        host, port = target.rsplit(":", 1)
        socket.create_connection((host, int(port)), timeout=3).close()
        print("OK")
    elif mode == "http":
        names = set()
        for _ in range(20):
            page = urllib.request.urlopen(target, timeout=3).read().decode()
            names.update(re.findall(r"Served by <b>([^<]+)</b>", page))
        print("OK", " ".join(sorted(names)))
except socket.gaierror:
    print("DNSFAIL"); sys.exit(1)
except (socket.timeout, TimeoutError):
    print("TIMEOUT"); sys.exit(1)
except ConnectionRefusedError:
    print("REFUSED"); sys.exit(1)
except Exception as e:
    reason = getattr(e, "reason", None)
    print("TIMEOUT" if isinstance(reason, (socket.timeout, TimeoutError)) else f"OTHER {type(e).__name__}")
    sys.exit(1)
PY
# If kubectl exec itself fails, say so (EXECFAIL + reason): such a result is never
# counted as "blocked" and never hides as an empty string (found on PR #43: N6 got '').
probe() { # namespace pod mode target
  local out err
  err=$(mktemp)
  if out=$(k -n "$1" exec "$2" -- python3 -I -c "${probe_py}" "$3" "$4" 2>"${err}"); then
    echo "${out}"
  elif [[ -n "${out}" ]]; then
    echo "${out}"            # the probe ran and reported TIMEOUT, REFUSED, ...
  else
    echo "EXECFAIL $(tail -1 "${err}")"
  fi
  rm -f "${err}"
}

# Policies can take a moment to apply. "allow" passes on the first success within
# 30 s; "block" needs 3 TIMEOUT/REFUSED results in a row (not DNSFAIL: a blocked DNS
# lookup would hide whether the connection itself is blocked).
expect() { # want(allow|block) namespace pod mode target description
  local want=$1 ns=$2 pod=$3 mode=$4 target=$5 what=$6 out start streak=0
  start=$(date +%s)
  while (( $(date +%s) - start < 30 )); do
    out=$(probe "${ns}" "${pod}" "${mode}" "${target}") || true
    if [[ "${want}" == allow && "${out}" == OK* ]]; then
      pass "${what}: ${out}"; last="${out}"; return 0
    fi
    if [[ "${want}" == block && "${out}" =~ ^(TIMEOUT|REFUSED) ]]; then
      streak=$((streak + 1))
      (( streak == 3 )) && { pass "${what}: blocked 3 times in a row (${out})"; return 0; }
    else
      streak=0
    fi
    sleep 1
  done
  bad "${what}: expected ${want}, last result '${out}'"
}

echo "== Admission"
for ns in team-web team-batch load-test; do
  if out=$(k -n "${ns}" apply -f - 2>&1 <<EOF
apiVersion: v1
kind: Pod
metadata: {name: as-root}
spec:
  securityContext: {runAsUser: 0, seccompProfile: {type: RuntimeDefault}}
  containers:
    - name: app
      image: ${image}
      ${ctr_sc}
EOF
  ); then
    k -n "${ns}" delete pod as-root --wait=false >/dev/null 2>&1 || true
    bad "A1 ${ns}: root pod was admitted"
  elif grep -q 'violates PodSecurity "restricted' <<<"${out}"; then
    pass "A1 ${ns}: root pod rejected by Pod Security restricted"
  else
    bad "A1 ${ns}: rejected for another reason: ${out}"
  fi
done

# Without a LimitRange the quota itself rejects this pod ("must specify limits.cpu");
# found in failure test F3: report a failed check instead of stopping the script.
if out=$(k -n team-batch apply -f - 2>&1 <<EOF
apiVersion: v1
kind: Pod
metadata: {name: no-resources}
spec:
  automountServiceAccountToken: false
  terminationGracePeriodSeconds: 1
  ${pod_sc}
  containers:
    - name: c
      image: ${image}
      command: ["python3", "-I", "-c", "import time; time.sleep(3600)"]
      ${ctr_sc}
EOF
); then
  got=$(k -n team-batch get pod no-resources -o jsonpath='{.spec.containers[0].resources.requests.cpu} {.spec.containers[0].resources.requests.memory} {.spec.containers[0].resources.limits.cpu} {.spec.containers[0].resources.limits.memory}')
  if [[ "${got}" == "50m 32Mi 200m 64Mi" ]]; then
    pass "A2 team-batch: pod with no resources got LimitRange defaults (${got})"
  else
    bad "A2 team-batch: resources are '${got}', expected '50m 32Mi 200m 64Mi'"
  fi
  k -n team-batch delete pod no-resources --grace-period=1 --wait=false >/dev/null
else
  bad "A2 team-batch: pod with no resources was rejected: ${out#*forbidden: }"
fi

if out=$(k -n team-batch apply -f - 2>&1 <<EOF
apiVersion: v1
kind: Pod
metadata: {name: too-big}
spec:
  ${pod_sc}
  containers:
    - name: c
      image: ${image}
      ${ctr_sc}
      resources: {limits: {cpu: 200m, memory: 512Mi}}
EOF
); then
  k -n team-batch delete pod too-big --wait=false >/dev/null 2>&1 || true
  bad "A3 team-batch: 512Mi container was admitted"
elif grep -q 'maximum memory usage per Container is 256Mi' <<<"${out}"; then
  pass "A3 team-batch: 512Mi container rejected (LimitRange max 256Mi)"
else
  bad "A3 team-batch: rejected for another reason: ${out}"
fi

# Proof comes from the Deployment's ReplicaFailure condition, not from events:
# Kubernetes merges similar events after 10 and its spam filter then drops them, so a
# second run soon after the first saw no new event (found in 4E).
# Phase 5: web is owned by Argo CD (self-heal puts its replica count back), so A4 uses its own
# Deployment: 5 more pods next to web's 2 (quota 6 pods) -> 4 created, 1 refused.
# Resources stated explicitly: Kyverno checks the Deployment itself (autogen), and a LimitRange
# only fills in pods, so a Deployment without them is refused even here (found in 5E).
k -n team-web apply -f - >/dev/null <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: quota-probe}
spec:
  replicas: 5
  selector: {matchLabels: {app: quota-probe}}
  template:
    metadata: {labels: {app: quota-probe}}
    spec:
      automountServiceAccountToken: false
      terminationGracePeriodSeconds: 1
      ${pod_sc}
      containers:
        - name: c
          image: ${image}
          command: ["python3", "-I", "-c", "import time; time.sleep(3600)"]
          ${ctr_sc}
          resources: {requests: {cpu: 50m, memory: 32Mi}, limits: {cpu: 200m, memory: 64Mi}}
EOF
event=""
for _ in $(seq 1 30); do
  event=$(k -n team-web get deploy/quota-probe -o jsonpath='{.status.conditions[?(@.type=="ReplicaFailure")].message}' | grep 'exceeded quota' || true)
  [[ -n "${event}" ]] && break
  sleep 1
done
sleep 3
count=$(k -n team-web get pods --no-headers | grep -cv Terminating || true)
if [[ -n "${event}" && "${count}" -eq 6 ]]; then
  pass "A4 team-web: web 2 + 5 asked, ${count} pods exist; ${event%%, requested*}"
else
  bad "A4 team-web: ${count} pods, ReplicaFailure '${event}'"
fi
k -n team-web delete deploy quota-probe --wait=false >/dev/null
# Wait until the probe pods are gone, so no later step meets them.
for _ in $(seq 1 60); do
  [[ -z "$(k -n team-web get pods -l app=quota-probe --no-headers 2>/dev/null)" ]] && break
  sleep 1
done

if out=$(k -n team-web create service nodeport guardrails-np --tcp=80:8080 2>&1); then
  k -n team-web delete service guardrails-np >/dev/null 2>&1 || true
  bad "A5 team-web: NodePort Service was created"
elif grep -q 'exceeded quota' <<<"${out}"; then
  pass "A5 team-web: NodePort Service refused by quota"
else
  bad "A5 team-web: refused for another reason: ${out}"
fi

echo "== Kyverno"
# A pod that meets Pod Security restricted; only the image and resources vary.
kpod() { # image resources-line
  cat <<EOF
apiVersion: v1
kind: Pod
metadata: {name: kyverno-check}
spec:
  automountServiceAccountToken: false
  ${pod_sc}
  containers:
    - name: c
      image: $1
      ${ctr_sc}
      $2
EOF
}
res='resources: {requests: {cpu: 50m, memory: 32Mi}, limits: {cpu: 200m, memory: 64Mi}}'
tagged="${image%@*}:latest"
outside="docker.io/library/python@sha256:${image##*sha256:}"
# Manifest on stdin, never through a pipe: in a pipeline refused() runs in a subshell and its
# failure count is lost (failure tests F1/F3 printed FAIL but exited 0; found in 5E).
refused() { # check-id namespace expected-text description  (manifest on stdin)
  local out
  if out=$(k -n "$2" apply --dry-run=server -f - 2>&1); then
    bad "$1 $4: admitted"
  elif grep -q "$3" <<<"${out}"; then
    pass "$1 $4: refused ($3)"
  else
    bad "$1 $4: refused for another reason: ${out}"
  fi
}
refused K1 team-web "Policy allowed-registry failed" "team-web image from docker.io" < <(kpod "${outside}" "${res}")
refused K2 team-web "Policy image-by-digest failed" "team-web image by tag ${tagged##*/}" < <(kpod "${tagged}" "${res}")
refused K3 team-web "Policy image-by-digest failed" "team-web Deployment by tag" <<EOF
apiVersion: apps/v1
kind: Deployment
metadata: {name: kyverno-check}
spec:
  selector: {matchLabels: {app: kyverno-check}}
  template:
    metadata: {labels: {app: kyverno-check}}
    spec:
      automountServiceAccountToken: false
      ${pod_sc}
      containers:
        - name: c
          image: ${tagged}
          ${ctr_sc}
          ${res}
EOF
k apply -f - >/dev/null <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: ${probe_ns}
  labels: {pod-security.kubernetes.io/enforce: restricted, pod-security.kubernetes.io/enforce-version: v1.36}
EOF
refused K4 "${probe_ns}" "Policy require-requests-limits failed" "no limits, no LimitRange (${probe_ns})" \
  < <(kpod "${image}" 'resources: {requests: {cpu: 50m, memory: 32Mi}}')
if out=$(kpod "${outside}" "" | k -n kube-system apply --dry-run=server -f - 2>&1); then
  pass "K5 kube-system: outside image admitted (namespace excluded)"
else
  bad "K5 kube-system: refused: ${out}"
fi
for op in scale delete; do
  if [[ "${op}" == scale ]]; then
    out=$(k -n kyverno scale deploy/kyverno-admission-controller --replicas=0 --dry-run=server 2>&1) && ok=1 || ok=0
  else
    out=$(k -n kyverno delete deploy/kyverno-admission-controller --dry-run=server 2>&1) && ok=1 || ok=0
  fi
  if (( ok )); then
    bad "K6 ${op} Kyverno admission controller: allowed"
  elif grep -q "protect-kyverno-admission-controller" <<<"${out}"; then
    pass "K6 ${op} Kyverno admission controller: refused (protect-kyverno-admission-controller)"
  else
    bad "K6 ${op} Kyverno admission controller: refused for another reason: ${out}"
  fi
done
# K7: freeze the admission controller's process on its kind node (docker exec), then resume it.
kpod_name=$(k -n kyverno get pod -l app.kubernetes.io/component=admission-controller -o jsonpath='{.items[0].metadata.name}')
knode=$(k -n kyverno get pod "${kpod_name}" -o jsonpath='{.spec.nodeName}')
kcid=$(docker exec "${knode}" crictl ps -q --name '^kyverno$' --pod "$(docker exec "${knode}" crictl pods -q --name "${kpod_name}")")
kpid=$(docker exec "${knode}" crictl inspect -o go-template --template '{{.info.pid}}' "${kcid}")
[[ "$(docker exec "${knode}" cat "/proc/${kpid}/comm")" == kyverno ]] || die "K7: process ${kpid} on ${knode} is not kyverno"
frozen="${knode} ${kpid}"
docker exec "${knode}" kill -STOP "${kpid}"
k7_start=$(date +%s)
if k7=$(kpod "${image}" "${res}" | k -n team-batch apply --dry-run=server -f - 2>&1); then
  bad "K7 team-batch valid pod while Kyverno is hung: admitted"
elif grep -q 'failed calling webhook' <<<"${k7}"; then
  pass "K7 team-batch valid pod while Kyverno is hung: refused after $(( $(date +%s) - k7_start )) s (failed calling webhook)"
else
  bad "K7 team-batch valid pod while Kyverno is hung: refused for another reason: ${k7}"
fi
docker exec "${knode}" kill -CONT "${kpid}"
frozen=""
# Kyverno must answer again before the network part creates pods.
for _ in $(seq 1 30); do
  kpod "${image}" "${res}" | k -n team-batch apply --dry-run=server -f - >/dev/null 2>&1 && break
  sleep 1
done

echo "== Network"
for ns in "${probe_ns}" load-test team-batch; do client "${ns}"; done
for ns in "${probe_ns}" load-test team-batch; do
  k -n "${ns}" wait --for=condition=Ready pod/client --timeout=90s >/dev/null || die "client pod in ${ns} not Ready"
done
# A web pod that is Ready and not being deleted (pods are listed by name, so the first
# one can be a Terminating pod; that made N6 fail on PR #43).
web_pod=$(k -n team-web get pods -l app.kubernetes.io/name=web \
  -o jsonpath='{range .items[*]}{.metadata.name} {.metadata.deletionTimestamp} {.status.conditions[?(@.type=="Ready")].status}{"\n"}{end}' \
  | awk 'NF == 2 && $2 == "True" {print $1; exit}')
[[ -n "${web_pod}" ]] || die "no Ready web pod found for N6"

expect allow "${probe_ns}" client tcp "${internet}" "N1 baseline: no-policy namespace -> internet ${internet}"
expect allow "${probe_ns}" client dns "${web_host}" "N1 baseline: no-policy namespace resolves ${web_host}"
expect allow load-test client dns "${web_host}" "N2 load-test DNS lookup"
last=""
expect allow load-test client http "${web_url}" "N3 load-test -> web (20 requests)"
answered=$(wc -w <<<"${last#OK}")
if (( answered > 1 )); then
  pass "N3 ${answered} different web pods answered through the Service"
else
  bad "N3 only ${answered} web pod answered"
fi
expect block team-batch client tcp "${web_host}:80" "N4 team-batch -> web"
expect block "${probe_ns}" client tcp "${web_host}:80" "N5 no-policy namespace -> web (team-web ingress)"
expect block team-web "${web_pod}" tcp "${internet}" "N6 web pod -> internet (team-web egress)"
batch_ip=$(k -n team-batch get pod client -o jsonpath='{.status.podIP}')
expect block "${probe_ns}" client tcp "${batch_ip}:8080" "N7 no-policy namespace -> team-batch pod ${batch_ip}:8080 (team-batch ingress)"

echo
if (( failures == 0 )); then
  echo "All guardrail checks passed"
else
  echo "${failures} check(s) FAILED"
  exit 1
fi
