#!/usr/bin/env bash
# Apply the server baseline: SSH key-only login, UFW firewall and fail2ban.
#
# DRY-RUN BY DEFAULT: without --apply it only prints what it would change.
#
#   harden.sh --user alice              # show the plan
#   sudo harden.sh --user alice --apply # apply it
#
# --user is the account you log in with. Before disabling passwords the
# script checks that this user has a valid SSH public key, so you cannot
# lock yourself out. Every config file is validated after it is installed
# and the previous version is restored if validation fails.
#
# Requires: openssh-server, ufw, fail2ban (sudo apt install ...).

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
LOG_TAG=harden

trap 'log "ERROR: failed at line $LINENO: $BASH_COMMAND"' ERR

CONFIG_DIR="${CONFIG_DIR:-$SCRIPT_DIR/../config}"
SSHD_DROPIN="${SSHD_DROPIN:-/etc/ssh/sshd_config.d/10-baseline-hardening.conf}"
FAIL2BAN_JAIL="${FAIL2BAN_JAIL:-/etc/fail2ban/jail.d/10-baseline.local}"

APPLY=false
ADMIN_USER=""
SSH_PORT=22

usage() {
    cat <<EOF
Usage: $0 --user NAME [--ssh-port PORT] [--apply]

  --user NAME      account you log in with (must have an SSH public key)
  --ssh-port PORT  port sshd already listens on, for the firewall (default 22)
  --apply          make the changes (default: dry-run, nothing is changed)
EOF
}

parse_args() {
    while (( $# > 0 )); do
        case $1 in
            --user) ADMIN_USER=${2:-}; shift 2 ;;
            --ssh-port) SSH_PORT=${2:-}; shift 2 ;;
            --apply) APPLY=true; shift ;;
            -h | --help) usage; exit 0 ;;
            *) usage >&2; die "unknown argument: $1" ;;
        esac
    done
    [[ -n $ADMIN_USER ]] || { usage >&2; die "--user is required"; }
    if [[ ! $SSH_PORT =~ ^[0-9]+$ ]] || (( SSH_PORT < 1 || SSH_PORT > 65535 )); then
        die "--ssh-port must be 1-65535"
    fi
}

# Run a command, or only print it in dry-run mode.
run() {
    if $APPLY; then
        "$@"
    else
        log "[dry-run] $*"
    fi
}

preflight() {
    if $APPLY && (( EUID != 0 )); then
        die "--apply needs root (sudo)"
    fi
    local cmd missing=()
    for cmd in sshd ufw fail2ban-client ssh-keygen; do
        command -v "$cmd" >/dev/null || missing+=("$cmd")
    done
    if (( ${#missing[@]} > 0 )); then
        die "missing: ${missing[*]} (install with: sudo apt install openssh-server ufw fail2ban)"
    fi
}

# Refuse to continue unless the admin user can log in with a key.
lockout_guard() {
    local home keys count
    home=$(getent passwd "$ADMIN_USER" | cut -d: -f6) || die "user '$ADMIN_USER' does not exist"
    keys="$home/.ssh/authorized_keys"
    [[ -s $keys ]] || die "$keys is missing or empty: disabling passwords would lock '$ADMIN_USER' out"
    count=$(ssh-keygen -l -f "$keys" 2>/dev/null | wc -l) || true
    (( count > 0 )) || die "$keys has no valid public key: disabling passwords would lock '$ADMIN_USER' out"
    log "lockout guard: '$ADMIN_USER' has $count valid SSH key(s)"
}

# Install SRC as DEST, then run the remaining arguments as a validation
# command. On failure the previous DEST is restored (or removed if new).
install_config() {
    local src=$1 dest=$2
    shift 2
    if [[ -e $dest ]] && cmp -s "$src" "$dest"; then
        log "$dest is already up to date"
        return 0
    fi
    if ! $APPLY; then
        log "[dry-run] would install $dest with these changes:"
        diff -u "$([[ -e $dest ]] && echo "$dest" || echo /dev/null)" "$src" >&2 || true
        return 0
    fi

    local backup=""
    if [[ -e $dest ]]; then
        backup=$(mktemp)
        cp -p -- "$dest" "$backup"
    fi
    install -D -m 644 -- "$src" "$dest"
    if ! "$@"; then
        if [[ -n $backup ]]; then mv -- "$backup" "$dest"; else rm -f -- "$dest"; fi
        die "validation failed ($*): previous $dest restored, nothing else changed"
    fi
    [[ -z $backup ]] || rm -f -- "$backup"
    log "installed $dest"
}

# Fail if the effective sshd configuration does not have OPTION VALUE.
require_sshd_setting() {
    # Capture first: "sshd -T | grep -q" would let grep exit at the first
    # match, sshd would die of SIGPIPE (exit 141) and pipefail would turn
    # a successful match into a failure.
    local effective
    effective=$(sshd -T 2>/dev/null)
    grep -qix "$1 $2" <<<"$effective" ||
        die "effective sshd config has no '$1 $2': another file overrides it (check: sudo sshd -T | grep -i $1)"
}

harden_ssh() {
    log "--- SSH"
    # sshd -t needs its privilege-separation directory (systemd normally
    # creates it with RuntimeDirectory=sshd).
    [[ -d /run/sshd ]] || run install -d -m 755 /run/sshd
    install_config "$CONFIG_DIR/sshd/10-baseline-hardening.conf" "$SSHD_DROPIN" sshd -t
    if $APPLY; then
        require_sshd_setting passwordauthentication no
        require_sshd_setting permitrootlogin no
        require_sshd_setting kbdinteractiveauthentication no
    fi
    # Existing sessions stay open; new connections use the new settings.
    if systemd_running; then
        run systemctl try-reload-or-restart ssh.service
    else
        log "systemd is not running: new sshd processes will read the new config"
    fi
}

configure_firewall() {
    log "--- UFW firewall"
    # Allow SSH *before* enabling the firewall, or the session could drop.
    run ufw default deny incoming
    run ufw default allow outgoing
    # "limit" = allow, but block an IP that opens 6+ connections in 30 s.
    run ufw limit "$SSH_PORT/tcp" comment 'SSH (rate limited)'
    run ufw --force enable
}

configure_fail2ban() {
    log "--- fail2ban"
    install_config "$CONFIG_DIR/fail2ban/10-baseline.local" "$FAIL2BAN_JAIL" fail2ban-client -t
    if systemd_running; then
        run systemctl enable fail2ban.service
        # restart, not reload: after a banaction change, "reload" leaves the
        # jail with no actions, so bans are logged but nothing is blocked.
        run systemctl restart fail2ban.service
    fi
}

main() {
    parse_args "$@"
    $APPLY || log "DRY RUN: nothing will be changed (add --apply to change the system)"
    preflight
    lockout_guard
    harden_ssh
    configure_firewall
    configure_fail2ban
    if $APPLY; then
        log "done. Keep this session open and test a NEW ssh login before logging out."
    else
        log "dry run finished: nothing was changed"
    fi
}

main "$@"
