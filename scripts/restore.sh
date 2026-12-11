#!/usr/bin/env bash
# Verify a backup's checksum and extract it into a separate directory.
#
#   restore.sh --list ARCHIVE          show the archive contents
#   restore.sh ARCHIVE [TARGET_DIR]    extract (default: ./restore-<name>)
#
# It never extracts on top of the live system: inspect the restored files,
# then copy back what you need (see docs/restore-runbook.md).

set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=SCRIPTDIR/lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
LOG_TAG=restore

usage() { echo "Usage: $0 [--list] ARCHIVE [TARGET_DIR]" >&2; }

verify_checksum() {
    local archive=$1 dir name
    dir=$(dirname -- "$archive")
    name=$(basename -- "$archive")
    [[ -f $archive.sha256 ]] || die "missing $name.sha256: cannot prove the archive is intact"
    (cd "$dir" && sha256sum --check --quiet -- "$name.sha256") ||
        die "checksum mismatch: $name is corrupted, do not use it"
    log "checksum OK: $name"
}

main() {
    local list=false archive target
    if [[ ${1:-} == --list ]]; then
        list=true
        shift
    fi
    (( $# >= 1 )) || { usage; exit 2; }
    archive=$1
    [[ -f $archive ]] || die "no such archive: $archive"

    verify_checksum "$archive"
    if $list; then
        tar --list --gzip --verbose --file "$archive"
        return
    fi

    target=${2:-./restore-$(basename -- "$archive" .tar.gz)}
    [[ $(realpath -m -- "$target") != / ]] || die "refusing to extract on top of /"
    if [[ -e $target && -n $(ls -A -- "$target") ]]; then
        die "$target is not empty"
    fi
    mkdir -p -- "$target"
    tar --extract --gzip --file "$archive" --directory "$target"
    log "restored into $target"
    log "compare before copying back, e.g.: diff -r $target/etc /etc"
}

main "$@"
