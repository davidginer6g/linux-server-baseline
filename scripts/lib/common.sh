# shellcheck shell=bash
# Shared helpers for the server-baseline scripts.

log() { printf '[%s] %s\n' "${LOG_TAG:-baseline}" "$*" >&2; }
warn() { log "WARNING: $*"; }
die() {
    log "ERROR: $*"
    exit 1
}

# True when systemd is PID 1 (false in most containers).
systemd_running() { [[ -d /run/systemd/system ]]; }
