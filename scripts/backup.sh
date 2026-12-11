#!/usr/bin/env bash
# Create a compressed, verified and checksummed backup, then delete backups
# older than the retention period (the newest one is always kept).
#
# Configuration (environment variables, see .env.example):
#   BACKUP_SOURCES         space-separated absolute paths   (default: /etc)
#   BACKUP_DEST            where archives are written       (default: /var/backups/server-baseline)
#   BACKUP_RETENTION_DAYS  delete archives older than this  (default: 7)
#
# Output per run: <host>-<UTC time>.tar.gz and <same>.tar.gz.sha256

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
LOG_TAG=backup

trap 'log "ERROR: failed at line $LINENO: $BASH_COMMAND"' ERR

BACKUP_SOURCES="${BACKUP_SOURCES:-/etc}"
BACKUP_DEST="${BACKUP_DEST:-/var/backups/server-baseline}"
BACKUP_RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-7}"
BACKUP_PREFIX="${BACKUP_PREFIX:-$(uname -n)}"

# Archive being written. Global on purpose: the EXIT trap runs after
# create_archive has returned, when its local variables no longer exist.
PARTIAL_FILE=""

validate_config() {
    [[ $BACKUP_RETENTION_DAYS =~ ^[1-9][0-9]*$ ]] || die "BACKUP_RETENTION_DAYS must be a positive integer"
    [[ $BACKUP_DEST == /* ]] || die "BACKUP_DEST must be an absolute path"
    read -ra SOURCES <<<"$BACKUP_SOURCES"
    (( ${#SOURCES[@]} > 0 )) || die "BACKUP_SOURCES is empty"
    local src
    for src in "${SOURCES[@]}"; do
        [[ $src == /* ]] || die "source '$src' must be an absolute path"
        [[ -e $src ]] || die "source '$src' does not exist"
    done
}

create_archive() {
    local stamp archive rc=0 relative=() src
    stamp=$(date -u +%Y%m%dT%H%M%SZ)
    archive="$BACKUP_DEST/${BACKUP_PREFIX}-${stamp}.tar.gz"
    PARTIAL_FILE="$archive.partial"
    # A half-written archive must never look like a valid backup.
    trap '[[ -z $PARTIAL_FILE ]] || rm -f -- "$PARTIAL_FILE"' EXIT

    # Paths are stored relative to / ("etc/ssh/...") so an archive can be
    # restored into any directory, not only on top of the live system.
    for src in "${SOURCES[@]}"; do
        relative+=("${src#/}")
    done

    tar --create --gzip --file "$PARTIAL_FILE" --directory / -- "${relative[@]}" || rc=$?
    # GNU tar: 1 = some files changed while being read (normal on a live
    # system), 2 = fatal error.
    case $rc in
        0) ;;
        1) warn "some files changed while being read; the archive is still usable" ;;
        *) die "tar failed with exit code $rc" ;;
    esac

    # Read the whole archive back: catches truncated or corrupt output.
    tar --list --gzip --file "$PARTIAL_FILE" >/dev/null || die "verification failed: archive unreadable"
    mv -- "$PARTIAL_FILE" "$archive"
    PARTIAL_FILE=""
    (cd "$BACKUP_DEST" && sha256sum -- "$(basename "$archive")" >"$(basename "$archive").sha256")
    log "created $archive ($(du -h "$archive" | cut -f1))"
}

# Delete archives older than the retention period, but never the newest
# one: if backups stop working for weeks, the last good copy survives.
prune_old_archives() {
    local newest old deleted=0
    newest=$(find "$BACKUP_DEST" -maxdepth 1 -name "${BACKUP_PREFIX}-*.tar.gz" -printf '%T@ %p\n' |
        sort -n | tail -n 1 | cut -d' ' -f2-)
    while IFS= read -r -d '' old; do
        [[ $old == "$newest" ]] && continue
        rm -f -- "$old" "$old.sha256"
        log "deleted expired backup $(basename "$old")"
        deleted=$((deleted + 1))
    done < <(find "$BACKUP_DEST" -maxdepth 1 -name "${BACKUP_PREFIX}-*.tar.gz" \
        -mmin +$((BACKUP_RETENTION_DAYS * 24 * 60)) -print0)
    log "retention: $deleted archive(s) deleted, keeping ${BACKUP_RETENTION_DAYS} days"
}

main() {
    validate_config
    umask 077
    install -d -m 700 -- "$BACKUP_DEST"
    # Only one backup at a time (e.g. timer run + manual run).
    exec 9>"$BACKUP_DEST/.lock"
    flock -n 9 || die "another backup is already running"

    create_archive
    prune_old_archives
}

# Run main only when executed, not when sourced (the tests source this file
# to call prune_old_archives on its own).
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
