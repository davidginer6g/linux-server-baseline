#!/usr/bin/env bash
# Boot systemd in a privileged container with the project installed and
# test the real behaviour: the backup unit under its sandbox, SSH logins
# after hardening, and a fail2ban ban enforced through UFW.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NAME="baseline-systemd-test-$$"
FAILURES=0

check() {
    local description=$1 expected=$2 actual=$3
    if [[ $expected == "$actual" ]]; then
        echo "ok   - $description"
    else
        echo "FAIL - $description (expected '$expected', got '$actual')"
        FAILURES=$((FAILURES + 1))
    fi
}

in_box() { docker exec "$NAME" "$@"; }
yes_no() { if "$@" >/dev/null 2>&1; then echo yes; else echo no; fi; }

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker build -q --target systemd -t server-baseline:systemd -f "$ROOT/tests/Dockerfile" "$ROOT" >/dev/null
docker run -d --name "$NAME" --privileged --cgroupns=private --network none \
    --tmpfs /run --tmpfs /run/lock server-baseline:systemd >/dev/null

for _ in $(seq 1 30); do
    state=$(in_box systemctl is-system-running 2>/dev/null || true)
    [[ $state == running || $state == degraded ]] && break
    sleep 1
done
echo "# systemd state: $state"

echo "# backup unit (sandboxed: read-only system, no network)"
in_box systemctl start server-backup.service || true
check "backup unit finished successfully" success "$(in_box systemctl show -p Result --value server-backup.service)"
archive=$(in_box sh -c 'ls /var/backups/server-baseline/*.tar.gz' | head -n 1)
check "archive created" yes "$(yes_no test -n "$archive")"
check "checksum valid" yes "$(yes_no in_box sh -c "cd /var/backups/server-baseline && sha256sum -c --quiet *.sha256")"
check "archive contains /etc/shadow (readable via CAP_DAC_READ_SEARCH)" yes \
    "$(yes_no in_box sh -c "tar -tzf '$archive' | grep -qx etc/shadow")"

echo "# hardening under systemd"
in_box useradd --create-home --shell /bin/bash alice
in_box sh -c 'install -d -m 700 -o alice /home/alice/.ssh && ssh-keygen -q -t ed25519 -N "" -f /root/alice_key \
    && install -m 600 -o alice /root/alice_key.pub /home/alice/.ssh/authorized_keys'
in_box /opt/server-baseline/scripts/harden.sh --user alice --apply >/dev/null 2>&1
ssh_opts=(-o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR)
check "alice can log in with her key" yes \
    "$(yes_no in_box ssh "${ssh_opts[@]}" -i /root/alice_key alice@127.0.0.1 true)"
check "root cannot log in" no \
    "$(yes_no in_box ssh "${ssh_opts[@]}" -i /root/alice_key root@127.0.0.1 true)"
check "server offers only publickey (no passwords)" yes \
    "$(yes_no in_box sh -c "ssh -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null \
        -o PubkeyAuthentication=no nobody@127.0.0.1 true 2>&1 | grep -q 'Permission denied (publickey)'")"
check "fail2ban running" active "$(in_box systemctl is-active fail2ban.service)"
in_box fail2ban-client set sshd banip 203.0.113.7 >/dev/null
check "fail2ban ban enforced by UFW" yes "$(yes_no in_box sh -c 'ufw status | grep -q 203.0.113.7')"

if (( FAILURES > 0 )); then
    in_box journalctl -u server-backup.service -u fail2ban.service --no-pager | tail -30
    exit 1
fi
echo "# all checks passed"
