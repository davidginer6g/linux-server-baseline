# Postmortem: <short title>

> Blameless format: describe what the *system and process* allowed to
> happen, not who made a mistake.

| Field | Value |
|---|---|
| Date (UTC) | YYYY-MM-DD |
| Author | |
| Severity | SEV-1 (data loss / locked out) · SEV-2 (degraded) · SEV-3 (minor) |
| Duration | first impact → full recovery |

## 1. Summary
What happened, for how long, what the impact was (2–3 sentences).

## 2. Impact
- Lost access? Lost data? Since which backup? (RPO: how much data was lost;
  RTO: how long recovery took.)

## 3. Timeline (UTC)
| Time | Event |
|---|---|
| hh:mm | Trigger (change, failure) |
| hh:mm | First symptom |
| hh:mm | Detected by … |
| hh:mm | Mitigation |
| hh:mm | Recovered |

Useful sources: `journalctl -u ssh -u fail2ban -u server-backup --since …`,
`sudo ufw status numbered`, `sudo fail2ban-client status sshd`.

## 4. Detection
How was it detected? Would anything have alerted you?

## 5. Root cause ("5 whys")
1. Why … ?
2. …

## 6. Resolution
Exact commands that restored service.

## 7. What went well / badly / where we got lucky

## 8. Action items
| Action | Type (prevent / detect / mitigate) | Done |
|---|---|---|
| | | [ ] |

## 9. Lessons learned

---

### Practice scenarios (in a VM or container, never on your only server)
- Lose an important file in `/etc`: restore it with `docs/restore-runbook.md`
  and measure the RTO.
- Get banned by fail2ban from a second machine: how do you find and remove
  the ban? (`fail2ban-client status sshd`, `fail2ban-client set sshd unbanip IP`)
- Install a `05-*.conf` sshd drop-in with `PasswordAuthentication yes`:
  does `harden.sh --apply` notice? Why does the order of files matter?
- Fill the backup disk: what does the unit report, and is a half-written
  archive left behind?
