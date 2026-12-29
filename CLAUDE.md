# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Overview

Infrastructure-as-code for personal web apps on one DigitalOcean Droplet, **Enceladus**. Everything runs from one Docker Compose file behind Traefik, with automatic HTTPS from Let's Encrypt and Task (go-task) for operations.

## Key Directories

- **enceladus/**: The live configuration for the Enceladus droplet: `docker-compose.yml`, `Taskfile.yml`, Traefik config, cron scripts and env file templates. This is where almost all work happens.
- **docs/**: Deployment specs, plans and PostgreSQL references. `docs/enceladus-restructure-plan.md` is the current in-progress plan (see below).
- **docker-images/**: Custom local-development images (`node/`, `flyway/`). Not deployed; unchanged since 2022.
- **daphnis/**: Retired. Configuration for the Daphnis droplet, which no longer exists. Kept for reference only; don't use it as a pattern.

## Enceladus Architecture

### Services

| Service | Image | Notes |
| --- | --- | --- |
| `webserver` | `traefik:3.6` | Reverse proxy. Ports 80/443; dashboard on `127.0.0.1:8080` only. |
| `convex` | `ghcr.io/alexgs/convex:latest` | `convex.alexgs.me`, port 4322 |
| `skyreach` | `ghcr.io/alexgs/skyreach:main` | `skyreach.alexgs.me`, port 4321; data baked into the image |
| `postgres` | `postgres:18-alpine` | Shared Postgres for Westwood, Moneypants, Gold Stars and future apps; on `db-net` only; `127.0.0.1:5432` for SSH tunnels |
| `westwood` | `ghcr.io/alexgs/westwood:latest` | `westwood.alexgs.me`, port 3000; database `westwood` on `postgres`, as `westwood_app` |
| `westwood-migrate` | `ghcr.io/alexgs/westwood-migrations:latest` | One-shot Flyway run, as `westwood_migrate`, before every start of `westwood` |
| `westwood-db` | `postgres:16-alpine` | Westwood's **old** database, unused; kept running as a rollback until a follow-up PR removes it |
| `plausible` | `ghcr.io/plausible/community-edition` | `analytics.automatacodex.com`, port 8000 |
| `plausible_db` | `postgres:16-alpine` | Plausible's own Postgres |
| `plausible_events_db` | `clickhouse/clickhouse-server` | Plausible's events; memory capped at 1g |
| `moneypants` | `ghcr.io/alexgs/moneypants:${MONEYPANTS_TAG}` | `moneypants.alexgs.me`, port 3000; behind oauth2-proxy, plus an `X-Proxy-Secret` header from Traefik; database `moneypants` on `postgres`, as `moneypants_app` |
| `moneypants-migrate` | `ghcr.io/alexgs/moneypants-migrations:${MONEYPANTS_TAG}` | One-shot Flyway run, as `moneypants_migrate`, before every start of `moneypants` |
| `gold-stars` | `ghcr.io/alexgs/gold-stars:${GOLD_STARS_TAG}` | `stars.alexgs.me`, port 3000; set up like `moneypants`, with its own proxy secret; database `gold_stars` (underscore) on `postgres`, as `gold_stars_app` |
| `gold-stars-migrate` | `ghcr.io/alexgs/gold-stars-migrations:${GOLD_STARS_TAG}` | One-shot Flyway run, as `gold_stars_migrate`, before every start of `gold-stars` |
| `oauth2-proxy` | `quay.io/oauth2-proxy/oauth2-proxy` | GitHub sign-in at `auth.alexgs.me` through Traefik forward-auth, for any `*.alexgs.me` app (cookie on `.alexgs.me`); passes `X-Auth-Request-Email`; used by Moneypants and Gold Stars |
| `whoami` | `traefik/whoami` | Test page behind oauth2-proxy at `whoami.alexgs.me`; profile `test`, off by default (`task auth:test-up` / `auth:test-down`) |

### Traefik

- Config in `enceladus/traefik/traefik.yml`. Entry points `web-default` (:80, redirects to HTTPS) and `web-secure` (:443).
- Certificate resolver `enceladus-resolver`, using the HTTP-01 challenge.
- The Docker provider has `exposedByDefault: false`, so a service needs `traefik.enable=true`.
- Traefik reads the Docker socket directly (no socket proxy).

Label pattern for a new service:

```yaml
labels:
  - "traefik.enable=true"
  - "traefik.http.routers.<name>.rule=Host(`<domain>`)"
  - "traefik.http.routers.<name>.tls=true"
  - "traefik.http.routers.<name>.tls.certresolver=enceladus-resolver"
  - "traefik.http.services.<name>.loadbalancer.server.port=<port>"
  # Only for apps without their own sign-in:
  # - "traefik.http.routers.<name>.middlewares=oauth2-proxy@docker"
```

### Network and storage

- Services Traefik routes to are on the `webapp-net` bridge network.
- `postgres` is only on the `db-net` bridge network; services that use it join `db-net` too. (Not `internal: true`, which would stop the `127.0.0.1:5432` publish.)
- Persistent data lives on a DigitalOcean block storage volume mounted at `/mnt/blockstore`, as bind mounts (directly or through named volumes with `driver_opts`). Host folders must exist before `docker compose up`.
- The droplet's root disk holds only the repo checkout, env files and `letsencrypt/acme.json`.

### Shared Postgres

- One database per app, and two roles: `<app>_migrate` owns the database and schema (Flyway), `<app>_app` may only read/write rows (the app). `task db:create-app APP=<name>` (`enceladus/scripts/postgres/create-app-db.sh`) creates them; it is idempotent and reapplies grants, so rerun it after a restore.
- Role passwords must be URL-safe (`[A-Za-z0-9._~-]`, 24+ characters): they go into connection URLs unencoded.
- Inside the container, local and loopback connections are trusted (Postgres image default); connections from other containers or the published port need a password.
- Plausible keeps its own `plausible_db` (Postgres 16).

### Backups

- Cron on the droplet snapshots the **whole** block storage volume daily at 06:00 UTC and prunes daily snapshots older than 7 days at 06:30 UTC (`enceladus/scripts/blockstore-snapshot*.sh`, run through hidden `cron:blockstore-*` tasks with `doctl`).
- The prune only deletes names that exactly match `blockstore-YYYYMMDD-HHMMSS` (or the pre-rename `westwood-db-YYYYMMDD-HHMMSS`). `task blockstore:snapshot NAME=<prefix>` takes a manual snapshot that is kept; `task blockstore:prune-dry-run` shows what the prune would delete.
- `enceladus/scripts/postgres-dump.sh` (`cron:postgres-dump`, 05:45 UTC) dumps every database on `postgres` and `plausible_db` to `/mnt/blockstore/postgres-dumps/{shared,plausible}/`, 7 days kept, so each snapshot includes fresh dumps.
- `enceladus/crontab.txt` is a reference copy. Changing it does nothing until the crontab on the droplet is edited to match.

### DNS

- `alexgs.me`'s DNS is on DigitalOcean (registrar: Namecheap). `automatacodex.com` is still on Namecheap's DNS.
- The zone is `enceladus/dns/alexgs.me.records`, the source of truth. Change DNS by editing it, then `task dns:diff ZONE=alexgs.me` and `task dns:apply ZONE=alexgs.me` (on the droplet, which has `doctl` and `DIGITALOCEAN_DNS_TOKEN`). Don't edit records in the DigitalOcean panel.
- `apply` never deletes a record unless given `DELETE=yes`; `dns:check` compares a nameserver's or resolver's answers with the file, with no token.
- The zone carries email (Forward Email MX, SPF, verification TXT) and Clerk's records for each app; changes to those must be exact.

## Task Commands

Run from `enceladus/` (on the droplet: `/home/alexgs/devops/enceladus`):

```bash
task up                      # docker compose up -d
task down                    # docker compose down --remove-orphans
task <app>:logs              # follow logs (convex, skyreach, westwood, moneypants, gold-stars, oauth2-proxy, traefik)
task <app>:restart           # convex, skyreach, westwood, moneypants, gold-stars
task <app>:shell             # convex, skyreach, westwood, moneypants, gold-stars
task <app>:update            # pull the latest image and recreate the service
task <app>:db:psql           # psql into westwood's, moneypants' or gold-stars' database, as <app>_app
task db:psql [DB=<name>]     # psql into the shared instance as the superuser
task db:create-app APP=<name>   # create/update an app's database and roles
task db:dump                 # dump every database now
task db:row-counts DB=<name> # exact row count per table
task blockstore:snapshot NAME=pre-<change>   # manual volume snapshot, never pruned
task blockstore:prune-dry-run                # what the daily prune would delete
```

`task --list` shows them all. Taskfile loads `enceladus/.env` via `dotenv`.

## Environment Files

- `enceladus/.env`: shared variables (`DIGITALOCEAN_ACCESS_TOKEN` for snapshots, `DIGITALOCEAN_DNS_TOKEN` for DNS, `BLOCKSTORE_VOLUME_ID`), plus values compose interpolates into more than one place: `MONEYPANTS_PROXY_SECRET` (Traefik label and app variable) and `MONEYPANTS_TAG` (both Moneypants images), and `GOLD_STARS_PROXY_SECRET` and `GOLD_STARS_TAG` likewise.
- `enceladus/<service>.env`: one per service (including `postgres.env` for the superuser password).
- Env files must be mode 600 (`chmod 600 .env *.env`).
- Neither is committed. Each has a committed `*.env.example` template; keep the templates in step with what services expect.

## Deploying Changes

1. Merge the PR into `develop`.
2. On the droplet: update the checkout at `/home/alexgs/devops`, then `task up`.
3. When a PR **removes** a service, use `docker compose up -d --remove-orphans`; plain `task up` leaves the old container running.
4. Changes to cron need the droplet's crontab edited by hand to match `crontab.txt`.

## Adding a Service

1. Add it to `enceladus/docker-compose.yml` on `webapp-net`, with the Traefik labels above.
2. Put persistent data under `/mnt/blockstore/<service>/` so the volume snapshots cover it, and add the `mkdir` to the README's setup steps.
3. If it needs Postgres: join `db-net`, run `task db:create-app APP=<name>`, and give Flyway the `<name>_migrate` credentials and the app the `<name>_app` ones. Run Flyway as a one-shot `<name>-migrate` service the app `depends_on` with `condition: service_completed_successfully`, each with its own env file (see `westwood-migrate`).
4. Add `<service>.env.example` if it needs configuration.
5. Add `<service>:*` tasks to `Taskfile.yml`, following the existing ones.
6. Add a CNAME to `enceladus.alexgs.me.` in `enceladus/dns/alexgs.me.records`, then `task dns:apply ZONE=alexgs.me`.
7. Update `enceladus/README.md` and the root `README.md`.

## In-Progress Work

`docs/enceladus-restructure-plan.md` is being carried out phase by phase, one PR per phase. Read it before changing Enceladus: later phases replace parts of the setup described above (removing `westwood-db`). Update this file when a phase changes something it describes.

## Conventions

- Branch from `develop` as `feature/<description>`; open PRs into `develop`.
- Update `enceladus/README.md` (and the root `README.md` where relevant) in the same PR as the change, so the docs always match the droplet.
- **Never commit** `.env`/`*.env` files or `letsencrypt/acme.json`.
- The root `.gitignore` ignores all `*.sql` and `*.pgsql` files (to keep database dumps out of git). A SQL file that belongs in the repo needs an exception in `.gitignore`.

## Reference Docs

- `docs/postgresql-common-commands.md`, `docs/postgresql-securing-databases.md`: general PostgreSQL commands (backup, restore, roles).
- `docs/*-deployment-spec.md`: how each app was first deployed. Historical; the README and compose file describe the current state.
