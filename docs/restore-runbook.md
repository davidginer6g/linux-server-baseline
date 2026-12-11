# Restore runbook

A backup you have never restored is a hope, not a backup. Practise this
procedure (for example once a month) before you need it.

## 1. Find the archive

```bash
ls -lh /var/backups/server-baseline/
systemctl status server-backup.service     # did the last run succeed?
journalctl -u server-backup.service -n 20  # its log
```

Archives are named `<host>-<UTC time>.tar.gz`, each with a `.sha256` file.

## 2. Verify and inspect (read-only)

```bash
sudo /opt/server-baseline/scripts/restore.sh --list \
  /var/backups/server-baseline/myhost-20261211T023512Z.tar.gz | less
```

`restore.sh` checks the SHA-256 checksum first and refuses a corrupted
archive or one without a checksum file.

## 3. Extract into a separate directory

```bash
sudo /opt/server-baseline/scripts/restore.sh \
  /var/backups/server-baseline/myhost-20261211T023512Z.tar.gz /root/restore-20261211
```

It never extracts on top of `/` and refuses a non-empty target directory.
Paths inside the archive are relative (`etc/ssh/sshd_config`), so you get
`/root/restore-20261211/etc/ssh/sshd_config`.

## 4. Compare, then copy back only what you need

```bash
sudo diff -ru /root/restore-20261211/etc/ssh /etc/ssh
sudo cp -a /root/restore-20261211/etc/ssh/sshd_config.d/10-baseline-hardening.conf \
           /etc/ssh/sshd_config.d/
sudo sshd -t && sudo systemctl reload ssh     # validate before applying
```

`cp -a` keeps owner, permissions and timestamps. Always validate a restored
config (`sshd -t`, `nginx -t`, `fail2ban-client -t`, …) before reloading.

## 5. Clean up

```bash
sudo rm -r /root/restore-20261211   # contains copies of sensitive files (/etc/shadow)
```

## Restore on a NEW machine

1. Copy the archive **and** its `.sha256` file to the new host.
2. Steps 2–4 above. Do not copy back machine-specific files blindly:
   `/etc/fstab`, `/etc/hostname`, `/etc/machine-id`, `/etc/netplan/*`,
   SSH host keys (`/etc/ssh/ssh_host_*`; restoring them keeps the old
   fingerprint, which may or may not be what you want).

## When the backup itself fails

| Symptom (`journalctl -u server-backup`) | Cause | Fix |
|---|---|---|
| `another backup is already running` | Two runs at once (timer + manual) | Wait; the lock is released when the first ends |
| `source '/x' does not exist` | Wrong `BACKUP_SOURCES` | Edit `/etc/server-baseline/backup.env` |
| `Read-only file system` | `BACKUP_DEST` changed but not `ReadWritePaths=` | `sudo systemctl edit server-backup.service` and add the path |
| `No space left on device` | Destination full | Lower retention, free space; a `.partial` file is deleted automatically |
| `some files changed while being read` (warning) | Files modified during the backup | Normal on a live system; the archive is valid |
