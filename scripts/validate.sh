#!/usr/bin/env bash
# Build-time checks. Any failure fails the Packer build.
set -euo pipefail

fail() { echo "VALIDATION FAILED: $*" >&2; exit 1; }

echo "== SELinux"
[[ "$(getenforce)" == "Enforcing" ]] || fail "SELinux is not enforcing"

echo "== sshd config"
sudo sshd -t || fail "sshd config invalid"
# Capture output first: `cmd | grep -q` can SIGPIPE cmd and trip pipefail.
sshd_effective="$(sudo sshd -T)"
grep -qx 'permitrootlogin no'        <<<"$sshd_effective" || fail "PermitRootLogin not 'no'"
grep -qx 'passwordauthentication no' <<<"$sshd_effective" || fail "PasswordAuthentication not 'no'"

echo "== nginx"
sudo nginx -t || fail "nginx config invalid"
systemctl is-active --quiet nginx || fail "nginx not running"
health="$(curl -fsS http://127.0.0.1/healthz)" || fail "nginx /healthz unreachable"
[[ "$health" == "ok" ]] || fail "nginx /healthz returned '$health'"
headers="$(curl -fsSI http://127.0.0.1/)" || fail "nginx / unreachable"
grep -qiE '^server: nginx[[:space:]]*$' <<<"$headers" || fail "server_tokens not off"

echo "== firewall"
sudo firewall-cmd --permanent --query-service=http  || fail "http not allowed"
sudo firewall-cmd --permanent --query-service=https || fail "https not allowed"

echo "== audit rules"
audit_rules="$(sudo auditctl -l)"
grep -q 'arch=b64' <<<"$audit_rules" || fail "hardening audit rules not loaded"
if [[ "$(uname -m)" == "x86_64" ]]; then
  grep -q 'arch=b32' <<<"$audit_rules" || fail "32-bit syscall audit rules not loaded"
fi

echo "== enabled services"
for svc in nginx firewalld auditd chronyd amazon-ssm-agent dnf-automatic.timer; do
  systemctl is-enabled --quiet "$svc" || fail "$svc not enabled"
done

echo "All validation checks passed."
