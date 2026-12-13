#!/usr/bin/env bats
# harden.sh against the real openssh-server, ufw and fail2ban packages.
# Runs as root inside the test container (make test), never on the host.

bats_require_minimum_version 1.5.0

HARDEN=/src/scripts/harden.sh
DROPIN=/etc/ssh/sshd_config.d/10-baseline-hardening.conf
JAIL=/etc/fail2ban/jail.d/10-baseline.local

setup() {
    id alice >/dev/null 2>&1 || useradd --create-home alice
    rm -rf /home/alice/.ssh
    rm -f /etc/ssh/sshd_config.d/*.conf "$JAIL"
    # ufw reset backs up its rules with a per-second timestamp and aborts if
    # that backup already exists, so drop the old backups first.
    rm -f /etc/ufw/*.rules.[0-9]*
    ufw --force reset >/dev/null
}

give_alice_a_key() {
    ssh-keygen -q -t ed25519 -N '' -f "$BATS_TEST_TMPDIR/id_ed25519"
    install -D -m 600 -o alice "$BATS_TEST_TMPDIR/id_ed25519.pub" /home/alice/.ssh/authorized_keys
}

effective() { sshd -T 2>/dev/null | grep -i "^$1 " | cut -d' ' -f2; }

@test "dry run (default) changes nothing" {
    give_alice_a_key
    before=$(find /etc/ssh /etc/fail2ban -type f -exec sha256sum {} + | sort)

    run "$HARDEN" --user alice
    [ "$status" -eq 0 ]
    [[ "$output" == *"dry run finished: nothing was changed"* ]]
    [[ "$output" == *"[dry-run] ufw --force enable"* ]]

    after=$(find /etc/ssh /etc/fail2ban -type f -exec sha256sum {} + | sort)
    [ "$before" = "$after" ]
    [[ "$(ufw status)" == *"inactive"* ]]
}

@test "refuses to disable passwords when the user has no SSH key" {
    run "$HARDEN" --user alice --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"would lock 'alice' out"* ]]
    [ ! -e "$DROPIN" ]
}

@test "refuses an authorized_keys file without a valid key" {
    install -D -m 600 -o alice /dev/null /home/alice/.ssh/authorized_keys
    echo "not a key" > /home/alice/.ssh/authorized_keys
    run "$HARDEN" --user alice --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"no valid public key"* ]]
}

@test "apply: key-only SSH, no root login, firewall and fail2ban" {
    give_alice_a_key
    run "$HARDEN" --user alice --apply
    [ "$status" -eq 0 ]

    [ "$(effective passwordauthentication)" = "no" ]
    [ "$(effective kbdinteractiveauthentication)" = "no" ]
    [ "$(effective permitrootlogin)" = "no" ]
    [ "$(effective maxauthtries)" = "3" ]

    ufw_status=$(ufw status verbose)
    [[ "$ufw_status" == *"Status: active"* ]]
    [[ "$ufw_status" == *"deny (incoming)"* ]]
    [[ "$ufw_status" =~ 22/tcp\ +LIMIT\ IN ]]

    [ -f "$JAIL" ]
    fail2ban-client -t
}

@test "our drop-in wins over 50-cloud-init.conf (sshd keeps the FIRST value)" {
    echo "PasswordAuthentication yes" > /etc/ssh/sshd_config.d/50-cloud-init.conf
    give_alice_a_key
    run "$HARDEN" --user alice --apply
    [ "$status" -eq 0 ]
    [ "$(effective passwordauthentication)" = "no" ]
}

@test "an earlier file overriding our settings is detected" {
    echo "PasswordAuthentication yes" > /etc/ssh/sshd_config.d/01-override.conf
    give_alice_a_key
    run "$HARDEN" --user alice --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"another file overrides it"* ]]
}

@test "invalid sshd config: previous version restored" {
    give_alice_a_key
    echo "# previous version" > "$DROPIN"
    echo "ThisIsNotAnOption yes" > /etc/ssh/sshd_config.d/20-broken.conf

    run "$HARDEN" --user alice --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"validation failed (sshd -t)"* ]]
    [ "$(cat "$DROPIN")" = "# previous version" ]
}

@test "running twice is safe (idempotent)" {
    give_alice_a_key
    "$HARDEN" --user alice --apply
    run "$HARDEN" --user alice --apply
    [ "$status" -eq 0 ]
    [[ "$output" == *"$DROPIN is already up to date"* ]]
    [ "$(ufw status | grep -c '22/tcp')" -eq 2 ] # IPv4 + IPv6, not duplicated
}

@test "--apply needs root" {
    give_alice_a_key
    run runuser -u alice -- "$HARDEN" --user alice --apply
    [ "$status" -eq 1 ]
    [[ "$output" == *"--apply needs root"* ]]
}

@test "argument validation" {
    run "$HARDEN"
    [ "$status" -eq 1 ]
    [[ "$output" == *"--user is required"* ]]

    run "$HARDEN" --user alice --ssh-port 70000
    [ "$status" -eq 1 ]
    [[ "$output" == *"--ssh-port must be 1-65535"* ]]
}
