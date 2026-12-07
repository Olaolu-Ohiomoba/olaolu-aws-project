#!/usr/bin/env bash
# Local test of the Lab 2 playbook against an Amazon Linux 2023 container.
# Proves: the playbook works on the servers' OS, a second run changes nothing
# (idempotence), file ownership and permissions are as designed, and the app
# runs as the webapp user with its settings file.
# Does NOT prove: systemd, auditd, sysctl or modprobe at runtime (containers
# have none of these); Packer's build on a real server covers that (Phase 3).
#
# Run from labs/02-web-tier/ansible:  bash tests/container-test.sh
set -euo pipefail

NAME=lab2-ansible-test
IMAGE=amazonlinux:2023
INV=tests/container-inventory.yml
PASS=0; FAIL=0
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT
check() { # $1 = label, $2 = expected, $3 = actual
  if [ "$2" = "$3" ]; then echo "PASS  $1"; PASS=$((PASS+1))
  else echo "FAIL  $1 (expected '$2', got '$3')"; FAIL=$((FAIL+1)); fi
}

echo "== 1. Start a fresh $IMAGE container"
cleanup
docker run -d --name "$NAME" "$IMAGE" sleep infinity >/dev/null
docker exec "$NAME" grep PRETTY_NAME /etc/os-release

echo "== 2. Add packages the real AL2023 server image already has (the container image is minimal)"
docker exec "$NAME" dnf -y -q install shadow-utils sudo systemd procps-ng kmod pam >/dev/null
echo "installed: shadow-utils sudo systemd procps-ng kmod pam"

echo "== 3. First playbook run (makes the changes)"
ansible-playbook -i "$INV" playbook.yml | tail -3

echo "== 4. Second playbook run (must change nothing)"
out=$(ansible-playbook -i "$INV" playbook.yml)
recap=$(echo "$out" | grep -E '^lab2-ansible-test' || true)
echo "$recap"
check "idempotent: changed=0" "changed=0" "$(echo "$recap" | grep -oE 'changed=[0-9]+')"
check "no failures: failed=0" "failed=0" "$(echo "$recap" | grep -oE 'failed=[0-9]+')"

echo "== 5. Check the result inside the container"
x() { docker exec "$NAME" bash -c "$1"; }
check "webapp user has no login shell"       "/sbin/nologin" "$(x 'getent passwd webapp | cut -d: -f7')"
check "app owned by root, read-only (0644)"  "root:root 644" "$(x 'stat -c "%U:%G %a" /opt/webapp/app.py')"
check "settings readable by group only"      "root:webapp 640" "$(x 'stat -c "%U:%G %a" /etc/webapp/webapp.env')"
check "/etc/shadow mode 0"                   "0" "$(x 'stat -c %a /etc/shadow')"
check "systemd unit installed"               "yes" "$(x 'test -f /etc/systemd/system/webapp.service && echo yes')"
check "22 kernel settings written"           "22" "$(x 'grep -c = /etc/sysctl.d/60-lab2-hardening.conf')"
check "7 kernel modules blocked"             "7" "$(x 'grep -c ^install /etc/modprobe.d/lab2-hardening.conf')"
check "webapp user can't change the app"     "denied" "$(x 'su -s /bin/bash webapp -c "echo x >> /opt/webapp/app.py" 2>/dev/null && echo allowed || echo denied')"

echo "== 6. Run the app as the webapp user with its settings file (what systemd will do)"
docker exec -d -u webapp "$NAME" bash -c 'set -a; . /etc/webapp/webapp.env; exec python3 -I /opt/webapp/app.py'
for _ in $(seq 1 20); do x 'curl -s -o /dev/null localhost:8080/health' && break; sleep 0.25; done
check "GET /health on Python $(x 'python3 -V | cut -d" " -f2')" "200" "$(x 'curl -s -o /dev/null -w %{http_code} localhost:8080/health')"
check "GET / shows the page"                 "1" "$(x 'curl -s localhost:8080/ | grep -c "Lab 2 web tier"')"

echo "== Result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
