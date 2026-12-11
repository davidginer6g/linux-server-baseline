# linux-server-baseline

[![CI](https://github.com/davidginer6g/linux-server-baseline/actions/workflows/ci.yml/badge.svg)](https://github.com/davidginer6g/linux-server-baseline/actions/workflows/ci.yml)

The first things I do on a fresh Ubuntu/Debian server, turned into
reviewable, tested code:

- **`harden.sh`** — SSH with keys only (no passwords, no root), a UFW
  firewall that denies everything except rate-limited SSH, and fail2ban
  banning brute-force attempts through UFW. **Dry-run by default**, with a
  guard that refuses to run if you could lock yourself out.
- **`backup.sh` / `restore.sh`** — daily compressed backups that are
  verified, checksummed and rotated by a sandboxed systemd timer, plus a
  restore script that checks integrity and never overwrites the live system.

Everything is tested in containers, including a real systemd boot with real
SSH logins and a real fail2ban ban. It is a homelab baseline, not a CIS
benchmark implementation.

## Architecture

```mermaid
flowchart TB
    subgraph harden["harden.sh (run once, by an admin)"]
        g["lockout guard<br/>admin user has a valid SSH key?"] --> ssh
        ssh["sshd drop-in<br/>10-baseline-hardening.conf<br/>validate: sshd -t, sshd -T"] --> fw
        fw["UFW<br/>deny incoming · limit SSH"] --> f2b
        f2b["fail2ban jail<br/>journal → ban via UFW<br/>validate: fail2ban-client -t"]
    end
    subgraph backup["Daily, unattended"]
        t["server-backup.timer<br/>02:30 + random delay"] --> s["server-backup.service<br/>read-only FS · no network · idle I/O"]
        s --> b["backup.sh<br/>tar → verify → sha256 → rotate"]
        b --> d[("/var/backups/server-baseline")]
    end
    d --> r["restore.sh<br/>verify checksum → extract to a separate dir"]
```

How an SSH brute-force attempt is stopped:

```mermaid
sequenceDiagram
    participant A as Attacker
    participant U as UFW
    participant S as sshd
    participant J as journald
    participant F as fail2ban
    A->>U: many new connections to port 22
    U-->>A: 6th connection within 30 s dropped (ufw limit)
    A->>S: password login attempt
    S-->>A: refused (publickey only)
    S->>J: failed authentication logged
    F->>J: reads sshd entries (backend=systemd)
    F->>U: 5 failures in 10 min → ufw insert 1 reject from IP
    A->>U: next connection
    U-->>A: rejected for 1 h (doubling for repeat offenders)
```

## Quick start

Requirements for the tests: Docker and GNU make. For a real server:
Ubuntu 22.04+ / Debian 12+ with `openssh-server`, `ufw` and `fail2ban`.

```bash
make check     # lint, secret scan, bats tests, unit checks, systemd end-to-end
make plan      # dry run of harden.sh on THIS machine: shows the diff, changes nothing
```

On a server (keep your current SSH session open the whole time):

```bash
sudo make install                                        # /opt/server-baseline, units, config
sudo /opt/server-baseline/scripts/harden.sh --user alice            # review the plan
sudo /opt/server-baseline/scripts/harden.sh --user alice --apply    # apply it
ssh alice@server                                         # test a NEW login before logging out
sudo systemctl daemon-reload && sudo systemctl enable --now server-backup.timer
```

Restore: see [docs/restore-runbook.md](docs/restore-runbook.md).

## What `harden.sh` changes

| Area | Setting | Why |
|---|---|---|
| SSH | `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `AuthenticationMethods publickey` | Passwords can be guessed; keys cannot |
| SSH | `PermitRootLogin no` | Attackers always try `root`; log in as a user and use sudo (audited) |
| SSH | `MaxAuthTries 3`, `LoginGraceTime 30`, `MaxStartups 10:30:60` | Fewer guesses per connection, fewer half-open connections |
| SSH | `ClientAliveInterval 300`, `ClientAliveCountMax 2` | Drop dead sessions after ~10 min |
| SSH | `X11Forwarding no`, `AllowAgentForwarding no` | Features a server does not need are attack surface |
| UFW | `default deny incoming`, `allow outgoing`, `limit <ssh-port>/tcp` | Only SSH is reachable, and rate limited |
| fail2ban | 5 failures / 10 min → 1 h ban, doubling up to 1 week; journal backend; ban via UFW | Stops brute force; bans visible in `ufw status` |

Safety mechanisms:

- **Dry-run by default**: prints every command and a diff of every file.
- **Lockout guard**: refuses to continue unless `--user` has a valid key in
  `authorized_keys` (checked with `ssh-keygen -l`).
- **Validate or roll back**: each file is checked (`sshd -t`,
  `fail2ban-client -t`); on failure the previous version is restored.
- **Effective config check**: `sshd -T` must show the final values, which
  catches another drop-in overriding ours.
- **SSH is allowed before UFW is enabled**, and existing sessions stay open.
- Idempotent: running it again changes nothing.

## Backups

| Variable (`/etc/server-baseline/backup.env`) | Default | Purpose |
|---|---|---|
| `BACKUP_SOURCES` | `/etc /home` (template) | space-separated absolute paths |
| `BACKUP_DEST` | `/var/backups/server-baseline` | archive directory (mode 700) |
| `BACKUP_RETENTION_DAYS` | `7` | older archives are deleted, **never the newest** |

Each run: `tar` into `*.partial` → read the whole archive back → rename →
write `*.sha256` → rotate. A `flock` prevents two runs at once. GNU tar's
exit code 1 ("file changed while reading") is a warning, 2 is a failure.

The unit runs as root but keeps only `CAP_DAC_READ_SEARCH` (read any file),
sees a read-only filesystem except `BACKUP_DEST`, has no network and runs
at idle I/O priority: `systemd-analyze security` **1.2 OK** (the original
unit: 9.0 UNSAFE).

## Testing

| Command | What it checks |
|---|---|
| `make lint` | shellcheck (scripts and tests) + actionlint |
| `make secrets` | gitleaks over the whole git history |
| `make test` | 19 bats tests in an Ubuntu 26.04 container with real `sshd`, `ufw` and `fail2ban` |
| `make verify-units` | `systemd-analyze verify` + maximum exposure score |
| `make test-systemd` | boots systemd in a container, `make install`, runs the backup unit, real SSH logins (key OK, root refused, only `publickey` offered) and a fail2ban ban enforced by UFW |
| `make check` | all of the above (what CI runs) |

## Design decisions

| Decision | Why | Alternatives considered |
|---|---|---|
| Bash scripts | Readable line by line, no dependencies on a fresh server | Ansible (the right tool for many servers; next step), cloud-init |
| sshd drop-in named `10-…` | sshd keeps the **first** value it reads; `50-cloud-init.conf` sets `PasswordAuthentication yes` on cloud images | Editing `sshd_config` (lost on upgrades), `99-…` (loses to cloud-init) |
| UFW | Simple front end, readable rules, fail2ban integration | raw nftables (more control, more to get wrong) |
| fail2ban `restart`, not `reload` | After changing `banaction`, a reload leaves the jail without actions: bans are logged but nothing is blocked (reproduced in the systemd test) | `reload` |
| tar + sha256 | Standard, restorable anywhere without special tools | restic/borg (deduplication and encryption: better for real data) |
| Local destination | Simple to test | Remote / off-site storage (see Limitations) |
| systemd timer | Logs, status, sandboxing, `Persistent=` catch-up | cron |

## Limitations

- Backups stay on the same machine: they protect against mistakes, not
  against disk loss or ransomware. Follow the 3-2-1 rule (copy off-site).
- Archives are not encrypted; they contain `/etc/shadow`. The directory is
  root-only (700).
- No automatic security updates, auditd, AppArmor profiles or kernel
  hardening (sysctl) — the scope is SSH, firewall, brute force and backups.
- `--ssh-port` only opens that port in UFW; it does not move sshd.
- Tested on Ubuntu 26.04 containers; other distributions may name the SSH
  unit differently (`sshd.service`).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `lockout guard: … missing or empty` | No key for `--user` | `ssh-copy-id user@server` from your machine first |
| `effective sshd config has no 'passwordauthentication no'` | An earlier drop-in (e.g. `05-…`) wins | `sudo sshd -T \| grep -i passwordauth`, then check `/etc/ssh/sshd_config.d/` |
| Locked out after applying | A key problem not caught by the guard | Use the session you kept open, or the provider's console; restore from `docs/restore-runbook.md` |
| You banned yourself | 5 failed logins | `sudo fail2ban-client set sshd unbanip <IP>` |
| Backup unit fails with `Read-only file system` | `BACKUP_DEST` changed without `ReadWritePaths=` | `sudo systemctl edit server-backup.service` |
| `make plan` says `missing: ufw fail2ban-client` | Packages not installed locally | expected on a desktop; install them or use `make test` |

## Postmortem

Use [docs/postmortem-template.md](docs/postmortem-template.md) after an
incident or a restore drill.

## Repository layout

```text
scripts/harden.sh                     SSH + UFW + fail2ban (dry-run by default)
scripts/backup.sh, restore.sh         backups and verified restores
scripts/lib/common.sh                 logging helpers
config/sshd/10-baseline-hardening.conf
config/fail2ban/10-baseline.local
systemd/server-backup.{service,timer}
tests/                                bats suites, systemd end-to-end, unit checks
docs/                                 restore runbook, postmortem template
```

## License

[MIT](LICENSE)
