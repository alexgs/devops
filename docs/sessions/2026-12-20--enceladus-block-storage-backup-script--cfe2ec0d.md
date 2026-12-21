---
title: Enceladus block storage backup script
session_id: cfe2ec0d-3465-4a7e-9ddf-537721dd719d
project: /home/alexgs/projects/devops
source: claude-code
created: 2026-12-20
updated: 2026-12-20
turns: 2
extracted: 2026-12-21
---

# Enceladus block storage backup script

## [1] Human

I think there's a backup script for enceladus that makes a copy of the block storage device. Can you confirm that?

## [2] Assistant

Yes, there is one. `enceladus/scripts/westwood-snapshot.sh` takes a DigitalOcean snapshot of the block storage volume:

```bash
doctl compute volume snapshot "$WESTWOOD_VOLUME_ID" \
  --snapshot-name "westwood-db-$(date -u +%Y%m%d-%H%M%S)"
```

**How it works:**
- **Schedule:** cron on enceladus runs it every day at 06:00 UTC through `task cron:westwood-snapshot` (`enceladus/crontab.txt`, `enceladus/Taskfile.yml:143`).
- **Cleanup:** `enceladus/scripts/westwood-snapshot-prune.sh` runs at 06:30 UTC. It deletes `westwood-db-*` snapshots older than 7 days, so you have about a week of daily snapshots.
- **Settings:** both scripts need `DIGITALOCEAN_ACCESS_TOKEN` and `WESTWOOD_VOLUME_ID`, which come from `enceladus/.env`.
- **Run it by hand:** use `task cron:westwood-snapshot`, for example before a risky migration. The README's "Backups" section (around line 330) has commands to list snapshots and check `/home/alexgs/cron.log`.

**Two things to know:**
1. **The name undersells it.** It's called "westwood" and the snapshots are named `westwood-db-*`, but it snapshots the whole volume mounted at `/mnt/blockstore`. That means other data stored there gets copied too, including Signal Log's manual backups. The README says this on purpose.
2. **I only checked the repo.** `crontab.txt` is a reference copy that you sync to the server by hand. I haven't checked that the real crontab on enceladus matches it or that snapshots are being created. To check, run `doctl compute snapshot list --resource volume` or look at `/home/alexgs/cron.log` on the droplet.
