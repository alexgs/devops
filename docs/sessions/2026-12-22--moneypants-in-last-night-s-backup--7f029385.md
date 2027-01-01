---
title: Moneypants in last night's backup
session_id: 7f029385-db4a-4087-8873-6354b2437010
project: /home/alexgs/projects/devops
source: claude-code
created: 2026-12-22
updated: 2026-12-22
turns: 6
extracted: 2026-12-22
---

# Moneypants in last night's backup

## [1] Human

Following up on the recent restructuring and deployment work, can you check that last night's backup includes Moneypants?

## [2] Assistant

A Moneypants dump exists from 05:45. It's only 4 KB, so next I'll check what it contains, confirm the 06:00 snapshot ran, and read the cron log.

Both the dump and the snapshot ran. But the Moneypants dump holds only Flyway's history table, with no app tables. I'll check whether the live database is the same.

Yes, last night's backup includes Moneypants, and it's complete. Moneypants just doesn't have any data yet.

- **Dump (05:45 UTC):** the cron log shows `moneypants-20261222-054501.dump` written first. This is its first night: Moneypants was deployed yesterday afternoon, after the 21 Dec dump had already run.
- **Snapshot (06:00 UTC):** `blockstore-20261222-060002` exists (0.46 GiB), so the volume snapshot includes that dump and the raw Postgres data.
- **Prune (06:30 UTC):** ran normally and deleted `westwood-db-20261215-060001`.

**Why the dump is only 4 KB:** it holds just the `flyway_schema_history` table. I checked the live `moneypants` database and it's the same: one schema (`public`), one table, one row, which is the `V1 baseline` migration from 21 Dec at 15:41. `moneypants-migrate` reports "Schema is up to date", so the dump is a full copy of what's there. It will grow once the Moneypants migrations create real tables.

**Something to watch:** if you expected Moneypants to have tables by now, check the `moneypants-migrations:latest` image. The droplet is running a migrations image that contains only the baseline.

I also noticed two failed snapshot attempts on 20 Dec: `doctl: command not found` and then a DigitalOcean 429 rate limit. They were both manual runs during the restructure, and every scheduled snapshot since has worked.

## [3] Human

Everything is looking good then. When I run docker compose on `enceladus`, I get this warning:

```
WARN[0000] service "webserver": ports[443/tcp].mode: ports[].mode: host is only honored by the Swarm routing mesh
WARN[0000] service "webserver": ports[80/tcp].mode: ports[].mode: host is only honored by the Swarm routing mesh
```

Is there any way to get rid of that?

## [4] Assistant

Copying the env file templates in was a clumsy way to test, so I'll check it a simpler way that leaves nothing behind.

Yes. I removed `mode: host` from Traefik's ports, which gets rid of the warning without changing how anything works.

**Why it's safe:** `mode: host` only does something in Docker Swarm. Plain `docker compose` ignores it, which is exactly what the warning says. It's been in the compose file since the first commit and has never had any effect.

**The change** is in `enceladus/docker-compose.yml`. The two long-form port entries for 80 and 443 are now:

```yaml
      - "80:80"
      - "443:443"
```

Running `docker compose config` on the new file shows 80 and 443 published on all interfaces, the same as the droplet does now (`docker port webserver`: `0.0.0.0` and `[::]` for both). The dashboard stays on `127.0.0.1:8080`.

**Deploying it:** run `task up` after merging. Compose will recreate the `webserver` container because its port config changed, so expect a few seconds of downtime on every site while Traefik restarts. The certificates are kept in `letsencrypt/acme.json`, so they won't be requested again.

The change is on a new branch, `feature/traefik-port-mode`, and isn't committed yet. No README changes are needed because neither README mentions the port mode.

Want me to commit this and open a pull request into develop?

## [5] Human

Yes please

## [6] Assistant

I committed the change on `feature/traefik-port-mode`, pushed it and opened a pull request into develop: https://github.com/alexgs/devops/pull/25

To deploy it once it's merged, update the checkout on the droplet and run `task up`. That restarts the `webserver` container, so every site will be down for a few seconds. After that, `docker compose` will stop printing the warning.
