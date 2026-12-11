#!/usr/bin/env bats
# backup.sh / restore.sh on throwaway directories.

bats_require_minimum_version 1.5.0

setup() {
    SCRIPTS="$BATS_TEST_DIRNAME/../scripts"
    SRC="$BATS_TEST_TMPDIR/src"
    export BACKUP_DEST="$BATS_TEST_TMPDIR/backups"
    export BACKUP_SOURCES="$SRC/etc $SRC/home"
    export BACKUP_RETENTION_DAYS=7
    export BACKUP_PREFIX=testhost

    mkdir -p "$SRC/etc/app" "$SRC/home/alice/docs"
    echo "port=8080" > "$SRC/etc/app/app.conf"
    echo "notes" > "$SRC/home/alice/docs/file with spaces.txt"
    chmod 600 "$SRC/etc/app/app.conf"
}

archives() { find "$BACKUP_DEST" -maxdepth 1 -name 'testhost-*.tar.gz' | sort; }

# Fake an archive (and its checksum) with a modification time in the past.
old_archive() {
    mkdir -p "$BACKUP_DEST"
    local file="$BACKUP_DEST/testhost-$1.tar.gz"
    echo old > "$file"
    echo old > "$file.sha256"
    touch -d "$2" "$file" "$file.sha256"
}

@test "creates a verified archive with a valid checksum" {
    run "$SCRIPTS/backup.sh"
    [ "$status" -eq 0 ]
    [ "$(archives | wc -l)" -eq 1 ]
    archive=$(archives)
    [[ "$(basename "$archive")" =~ ^testhost-[0-9]{8}T[0-9]{6}Z\.tar\.gz$ ]]
    (cd "$BACKUP_DEST" && sha256sum --check --quiet "$(basename "$archive").sha256")
    [ "$(stat -c %a "$BACKUP_DEST")" = "700" ]
    [ "$(stat -c %a "$archive")" = "600" ]
    [ -z "$(find "$BACKUP_DEST" -name '*.partial')" ]
}

@test "restore gives back exactly what was backed up" {
    "$SCRIPTS/backup.sh"
    run "$SCRIPTS/restore.sh" "$(archives)" "$BATS_TEST_TMPDIR/restored"
    [ "$status" -eq 0 ]
    # Paths are stored relative to /, so the source tree appears under the target.
    diff -r "$SRC" "$BATS_TEST_TMPDIR/restored${SRC}"
    [ "$(stat -c %a "$BATS_TEST_TMPDIR/restored${SRC}/etc/app/app.conf")" = "600" ]
}

@test "restore --list shows the contents" {
    "$SCRIPTS/backup.sh"
    run "$SCRIPTS/restore.sh" --list "$(archives)"
    [ "$status" -eq 0 ]
    [[ "$output" == *"etc/app/app.conf"* ]]
}

@test "restore detects a corrupted archive" {
    "$SCRIPTS/backup.sh"
    archive=$(archives)
    printf 'X' | dd of="$archive" bs=1 seek=100 conv=notrunc status=none
    run "$SCRIPTS/restore.sh" "$archive" "$BATS_TEST_TMPDIR/restored"
    [ "$status" -eq 1 ]
    [[ "$output" == *"checksum mismatch"* ]]
    [ ! -e "$BATS_TEST_TMPDIR/restored" ]
}

@test "restore refuses / and non-empty directories" {
    "$SCRIPTS/backup.sh"
    run "$SCRIPTS/restore.sh" "$(archives)" /
    [[ "$output" == *"refusing to extract on top of /"* ]]
    mkdir -p "$BATS_TEST_TMPDIR/busy" && touch "$BATS_TEST_TMPDIR/busy/x"
    run "$SCRIPTS/restore.sh" "$(archives)" "$BATS_TEST_TMPDIR/busy"
    [[ "$output" == *"is not empty"* ]]
}

@test "retention deletes expired archives and their checksums" {
    old_archive 20000101T000000Z "10 days ago"
    old_archive 20000102T000000Z "8 days ago"
    old_archive 20000103T000000Z "3 days ago"
    "$SCRIPTS/backup.sh"
    [ "$(archives | wc -l)" -eq 2 ] # the 3-day-old one and the new one
    [ ! -e "$BACKUP_DEST/testhost-20000101T000000Z.tar.gz.sha256" ]
}

@test "retention never deletes the newest archive, even if expired" {
    old_archive 20000101T000000Z "30 days ago"
    old_archive 20000102T000000Z "20 days ago"
    run bash -c "source '$SCRIPTS/backup.sh' && prune_old_archives"
    [ "$status" -eq 0 ]
    [ "$(archives)" = "$BACKUP_DEST/testhost-20000102T000000Z.tar.gz" ]
}

@test "a second concurrent run is refused" {
    mkdir -p "$BACKUP_DEST"
    flock "$BACKUP_DEST/.lock" sleep 3 &
    sleep 0.5
    run "$SCRIPTS/backup.sh"
    [ "$status" -eq 1 ]
    [[ "$output" == *"another backup is already running"* ]]
    wait
}

@test "invalid configuration is rejected before doing anything" {
    BACKUP_SOURCES="relative/path" run "$SCRIPTS/backup.sh"
    [[ "$output" == *"must be an absolute path"* ]]
    BACKUP_SOURCES="/does/not/exist" run "$SCRIPTS/backup.sh"
    [[ "$output" == *"does not exist"* ]]
    BACKUP_RETENTION_DAYS=0 run "$SCRIPTS/backup.sh"
    [[ "$output" == *"positive integer"* ]]
    [ ! -e "$BACKUP_DEST" ]
}
