# Plan: Restructure Enceladus (December 2026)

## Context

Enceladus has grown one app at a time, and each app brought its own
pieces: its own Postgres container, an oauth2-proxy wired to a single
host, and backup scripts named after the first app that needed them.
This plan cleans that up and prepares the droplet for Moneypants and
later personal apps:

1. Decommission Actual Budget and Signal Log.
2. Rename the backup scripts from "westwood" to "blockstore". They
   snapshot the whole block storage volume, not just Westwood's data.
3. Run one shared Postgres instance for Westwood, Moneypants and future
   apps, with nightly logical dumps.
4. Make oauth2-proxy serve any number of apps from one sign-in host.
5. Deploy Moneypants.

Each phase is its own PR into `develop`, and each PR updates
`enceladus/README.md` (and the root `README.md` where it applies) so the
docs match the droplet after every merge.

## Status

| Phase | State |
| --- | --- |
| 1. Decommission Actual Budget, Signal Log | Deployed 2026-12-20 |
| 2. Backups renamed to "blockstore" | Deployed 2026-12-20; first nightly run 2026-12-21 OK |
| 3. Shared Postgres, Westwood moved, nightly dumps | Deployed 2026-12-20; first nightly dump 2026-12-21 OK |
| 3 follow-up: remove `westwood-db` | Due around 2027-01-03 |
| 3b. Westwood on its app role (Westwood 1.5.1) | Deployed 2026-12-20 |
| 3C. alexgs.me's DNS on DigitalOcean | Deployed 2026-12-21; Namecheap's records kept as fallback until about 2026-12-28 |
| 4. oauth2-proxy at `auth.alexgs.me` | Deployed 2026-12-21; checked in a browser (GitHub sign-in, email header, cookie domain, forged header) |
| 5. Moneypants | Deployed 2026-12-21; checked (migrations, health, sign-in, forged header ignored, 401 without the proxy secret). First nightly dump to confirm |

The `pre-restructure-*` snapshots were deleted on 2026-12-21; the daily
`blockstore-*` and `westwood-db-*` snapshots cover the week after the
changes.

## Current state (before this plan)

- **Services:** actual-budget, convex, signal-log, skyreach,
  oauth2-proxy, plausible (+ plausible_db, plausible_events_db),
  webserver (Traefik 3.6), westwood, westwood-db.
- **Storage:** every persistent folder is a bind mount under
  `/mnt/blockstore` (a 10GB DigitalOcean volume).
- **Backups:** cron runs `westwood-snapshot.sh` at 06:00 UTC, which
  snapshots the **whole volume**, and `westwood-snapshot-prune.sh` at
  06:30 UTC, which deletes `westwood-db-*` snapshots older than 7 days.
  Plausible's Postgres and ClickHouse data are therefore already backed
  up, along with everything else on the volume.
- **Not backed up:** the `.env` and `*.env` files and
  `letsencrypt/acme.json`, which live on the droplet's root disk. The
  certificates can be issued again; the env files cannot be recreated
  without the secrets in them.

## Decisions

| Topic | Decision | Why |
| --- | --- | --- |
| Plausible's Postgres | Stays separate (`plausible_db`, Postgres 16) | Already covered by volume snapshots. Plausible CE pins Postgres 16, and runs `db createdb` on every start, which would need CREATEDB on a shared instance. |
| Shared instance | Service and container `postgres`, `postgres:18-alpine` | Moneypants' design doc chose 18 and already uses `postgres` as the hostname. |
| Postgres 18 data path | Mount `/mnt/blockstore/postgres:/var/lib/postgresql` | The 18 image moved PGDATA to `/var/lib/postgresql/18/docker`. This layout also allows a later `pg_upgrade --link`. |
| Roles | Two per app: `<app>_migrate` (owns the schema, used by Flyway) and `<app>_app` (DML only) | Moneypants expects this. Westwood moves to it too, rather than "later". |
| Database network | New `db-net` bridge: `postgres` and the services that use it. Postgres leaves `webapp-net`. | Convex, Skyreach and Plausible can no longer reach port 5432. Not `internal: true`, because Docker publishes no host ports for a container only on internal networks, and the Westwood bootstrap needs `127.0.0.1:5432`. |
| Logical backups | Nightly `pg_dump -Fc` per database at 05:45 UTC into `/mnt/blockstore/postgres-dumps/`, 7 days kept. Covers the shared instance and `plausible_db`. | Dumps restore on any Postgres version, and land in the 06:00 snapshot. Plausible's dump costs almost nothing. Its ClickHouse event data stays covered by snapshots only. |
| Backup naming | `blockstore` (no hyphen), matching `/mnt/blockstore` | |
| Sign-in host | `auth.alexgs.me`, cookie and redirect whitelist on `.alexgs.me` | A GitHub OAuth App has one callback URL. One sign-in host means a new app needs only DNS and two Traefik labels. |
| Moneypants host | `moneypants.alexgs.me` | |

## Safety rules for every phase

- **Snapshot before each phase.** Take a snapshot by hand named
  `pre-restructure-phaseN-<timestamp>`. The prune script only matches its
  own prefixes, so it keeps these. Delete them by hand once things have
  been stable for a few weeks. (Roughly $0.06/GB per month.)
- **Secrets go into the password manager as they are created**: the
  Postgres superuser password, each app role's password, the proxy
  secret, and copies of the existing env files.
- **Prefer config changes that can be reverted.** Old containers' data
  folders stay on the volume until the new setup is confirmed.
- **Pick a time away from 05:45–06:30 UTC** for any change that touches
  backups or the database.

## Pre-flight (before Phase 1)

On Enceladus:

```bash
doctl compute snapshot list --resource volume --format Name,CreatedAt   # daily snapshots present and recent?
tail -50 ~/cron.log                                                      # errors from snapshot or prune?
df -h /mnt/blockstore                                                    # free space on the volume
```

Copy every file matching `~/devops/enceladus/*.env` and `.env` into the
password manager.

Until Phase 2 adds a task for it, take the manual snapshots with:

```bash
cd ~/devops/enceladus && set -a && . ./.env && set +a
doctl compute volume snapshot "$WESTWOOD_VOLUME_ID" \
  --snapshot-name "pre-restructure-phase1-$(date -u +%Y%m%d-%H%M%S)"
```

## Phase 1: Decommission Actual Budget and Signal Log

**Before removing anything**

- Actual Budget: export the budget from its UI, and tar
  `/mnt/blockstore/actual-budget-data`.
- Signal Log: `task signal-log:backup`, then copy the newest backup to
  the laptop. Optionally also pull `/api/export` over the SSH tunnel.
- Copy both to the laptop. Snapshots only reach back 7 days, so the
  laptop copies are the long-term record.

**Repo changes**

- `docker-compose.yml`: remove the `actual-budget` and `signal-log`
  services (with Signal Log's `127.0.0.1:3000` binding) and the
  `actual-budget-data` volume. Remove the webserver's `depends_on`
  entirely; Traefik discovers services by itself.
- `Taskfile.yml`: remove `SIGNAL_LOG_SERVICE` and the `signal-log:*`
  tasks.
- `enceladus/README.md`: remove both apps (Signal Log section, setup
  folders, directory tree, `signals` CNAME). oauth2-proxy stays, with no
  app behind it until Phase 4.
- Root `README.md`: bring it up to date. It still calls `daphnis/` the
  primary droplet and lists Electric Lounge, but not Westwood or
  Plausible.

**On the droplet**

1. Manual snapshot (`pre-restructure-phase1-…`).
2. `git pull`, then `docker compose up -d --remove-orphans`. Plain
   `task up` leaves the removed containers running.
3. Delete the `budget.alexgs.me` and `signals.alexgs.me` DNS records.
4. Leave `/mnt/blockstore/actual-budget-data` and
   `/mnt/blockstore/signal-log` in place for a few weeks, then delete
   them.

**Rollback:** revert the PR and `task up`; the data folders are
untouched.

## Phase 2: Rename the backups to "blockstore"

**Repo changes**

- `scripts/westwood-snapshot.sh` → `scripts/blockstore-snapshot.sh`,
  naming snapshots `blockstore-<timestamp>`.
- `scripts/westwood-snapshot-prune.sh` →
  `scripts/blockstore-snapshot-prune.sh`:
  - matches exactly `westwood-db-*` and `blockstore-*`, nothing else, so
    `pre-restructure-*` and any other snapshot is never touched;
  - gains a dry-run mode (`DRY_RUN=1`) that prints what it would delete;
  - the `westwood-db-*` match is removed in a later PR, once the last old
    snapshot has aged out.
- `Taskfile.yml`:
  - `cron:westwood-snapshot*` → `cron:blockstore-snapshot*`;
  - new `blockstore:prune-dry-run` (runs the prune with `DRY_RUN=1`);
  - new `blockstore:snapshot NAME=<prefix>` for manual snapshots, e.g.
    `task blockstore:snapshot NAME=pre-restructure-phase3`.
- `.env.example`: `WESTWOOD_VOLUME_ID` → `BLOCKSTORE_VOLUME_ID`.
- `crontab.txt`: new task names and comments.
- `enceladus/README.md`: move "Backups" out of the Westwood section into
  its own section covering the whole volume.

**On the droplet** (all at once, away from 06:00–06:30 UTC)

1. Manual snapshot (`pre-restructure-phase2-…`).
2. `git pull`.
3. Rename the variable in `.env`.
4. Update the crontab with `crontab -e` to match `crontab.txt`.
5. `task blockstore:prune-dry-run`, and read the list. It should only
   show `westwood-db-*` snapshots older than 7 days.
6. `task cron:blockstore-snapshot` once by hand, to check the token and
   volume ID exactly as cron will use them. (`blockstore:snapshot`
   refuses `NAME=blockstore`, since the prune would delete it.)
7. The next morning, check `~/cron.log` and the snapshot list.

**Rollback:** revert the PR, restore the old variable name and crontab.

## Before Phase 3: test a restore

A backup that has never been restored is a hope, not a backup. Do this
once, before the database move:

1. In the DigitalOcean panel, create a volume from the latest snapshot
   (Backups & Snapshots → Snapshots → Volumes → "Create volume"), named
   `restore-test`, in Enceladus's region. Attach it to Enceladus without
   automatic formatting or mounting.
2. Mount it by device path (not by UUID: the copy has the same
   filesystem UUID as the original):
   ```bash
   sudo mkdir -p /mnt/restore-test
   sudo mount /dev/disk/by-id/scsi-0DO_Volume_restore-test /mnt/restore-test
   ```
   Mounted read-write on purpose: Postgres has to replay its WAL to
   start, and this is a throwaway copy.
3. Start a throwaway Postgres on the copy, with no network or ports:
   ```bash
   docker run -d --rm --name restore-test --network none \
     -v /mnt/restore-test/westwood-db-data:/var/lib/postgresql/data \
     postgres:16-alpine
   docker exec restore-test psql -U westwood -d westwood -c 'SELECT count(*) FROM account_credentials;'
   ```
4. Clean up: `docker stop restore-test`,
   `sudo umount /mnt/restore-test`, detach and delete the volume in the
   panel.
5. Check `df -h /mnt/blockstore`: Phase 3 briefly holds the old Westwood
   data, the new instance, a migration dump and the nightly dumps.

**Done 2026-12-20** from `pre-restructure-phase2-20261220-162041`:
Westwood's Postgres replayed its WAL and started, and all 14 tables
matched the live database exactly; Plausible's Postgres also started,
with the same sites and users. (Westwood has no `x_tokens` table any
more; its tokens appear to be in `account_credentials`.)

## Phase 3: Shared Postgres, then move Westwood onto it

**Repo changes**

- `docker-compose.yml`:
  - new `postgres` service: `postgres:18-alpine`,
    `env_file: postgres.env`, data at
    `/mnt/blockstore/postgres:/var/lib/postgresql`,
    `127.0.0.1:5432:5432`, a `pg_isready` healthcheck, on `db-net` only;
  - new `db-net` bridge network (`name: db-net`, so other compose files
    can join it as external);
  - `westwood` joins `db-net` (and stays on `webapp-net` for Traefik),
    with `depends_on: postgres: condition: service_healthy`;
  - `westwood-db` stays, untouched and running, as the rollback, but
    loses its `127.0.0.1:5432` publish to `postgres`. A follow-up PR
    removes it after two weeks (see "Phase 3 follow-up").
- `postgres.env.example`: `POSTGRES_PASSWORD` only.
- Role passwords must be URL-safe (`[A-Za-z0-9._~-]`, 24+ characters):
  Westwood's entrypoint splits `DATABASE_URL` without URL-decoding it,
  and the same goes for JDBC URLs.
- `scripts/postgres/create-app-db.sh` behind
  `task db:create-app APP=<name>`. Idempotent; prompts for both
  passwords and never writes them anywhere. It:
  ```sql
  CREATE ROLE <app>_migrate LOGIN PASSWORD '…';
  CREATE ROLE <app>_app LOGIN PASSWORD '…';
  CREATE DATABASE <app> OWNER <app>_migrate;
  REVOKE ALL ON DATABASE <app> FROM PUBLIC;
  GRANT CONNECT ON DATABASE <app> TO <app>_app;
  -- in <app>:
  GRANT USAGE ON SCHEMA public TO <app>_app;
  ALTER DEFAULT PRIVILEGES FOR ROLE <app>_migrate IN SCHEMA public
    GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO <app>_app;
  ALTER DEFAULT PRIVILEGES FOR ROLE <app>_migrate IN SCHEMA public
    GRANT USAGE, SELECT ON SEQUENCES TO <app>_app;
  -- for objects that already exist (e.g. after a restore):
  GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO <app>_app;
  GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO <app>_app;
  ```
  If an app uses schemas other than `public`, the same grants apply to
  each.
- Root `.gitignore`: add `!/enceladus/scripts/**/*.sql`. It ignores
  every `*.sql` file, which would leave `row-counts.sql` out of git.
- `scripts/postgres/row-counts.sql`: exact row counts for every table,
  used to compare the old and new databases:
  ```sql
  SELECT table_schema, table_name,
         (xpath('/row/c/text()', query_to_xml(
           format('SELECT count(*) AS c FROM %I.%I', table_schema, table_name),
           false, true, '')))[1]::text::bigint AS row_count
  FROM information_schema.tables
  WHERE table_type = 'BASE TABLE'
    AND table_schema NOT IN ('pg_catalog', 'information_schema')
  ORDER BY 1, 2;
  ```
- `scripts/postgres-dump.sh` behind hidden `cron:postgres-dump`:
  - dumps each non-template database except `postgres` with
    `pg_dump -Fc`, plus `pg_dumpall --globals-only` (roles, with
    password hashes);
  - does the same for the `plausible_db` container, using that
    container's own Postgres 16 tools; each instance has its own folder
    (`shared/`, `plausible/`), so their dumps can't be confused;
  - a failure on one instance or database doesn't skip the others, but
    the script still exits non-zero so the failure shows in
    `~/cron.log`;
  - writes each file as `.tmp` and renames it only when the dump
    succeeded, so a failed dump never looks complete;
  - folder `/mnt/blockstore/postgres-dumps`, mode 700; files mode 600
    (the dumps include Westwood's X tokens);
  - deletes its own files older than 7 days, matching its own file name
    pattern only.
- `crontab.txt`: `45 5 * * *` for `cron:postgres-dump`.
- `Taskfile.yml`: `db:psql` (superuser), `db:create-app`,
  `db:dump` (run the dump by hand), `db:row-counts`, and
  `westwood:db:psql` now connects to `postgres` as `westwood_app`.
- `westwood.env.example` (new; there was none): `DATABASE_URL` points at
  host `postgres`. The live `westwood.env` also has `FLYWAY_*` and
  `POSTGRES_*` variables that nothing reads (the entrypoint passes
  Flyway's URL, user and password as flags); the template leaves them
  out.
- `enceladus/README.md`: a "Shared Postgres" section (adding an app,
  dumps, restore from a dump), Westwood's section updated, directory
  tree updated.

**Moving Westwood** (short downtime). Steps marked **(you)** involve
passwords, so the operator does them; the rest can be run over SSH.

Before starting:

1. **(you)** Create `enceladus/postgres.env` from the template, with a
   new superuser password, and `chmod 600` it. Generate the two
   Westwood role passwords too. Save all three in the password manager.
2. **(you)** Create the dumps folder:
   ```bash
   sudo mkdir -p /mnt/blockstore/postgres-dumps
   sudo chown alexgs:alexgs /mnt/blockstore/postgres-dumps
   sudo chmod 700 /mnt/blockstore/postgres-dumps
   ```

Then, with `M=/mnt/blockstore/postgres-dumps/migration-westwood`:

3. `task blockstore:snapshot NAME=pre-restructure-phase3` (the task
   exists from Phase 2).
4. Update the checkout to the merged PR. Nothing restarts until a
   `docker compose up`.
5. Stop the app: `docker compose stop westwood`.
6. Record the old row counts and dump:
   ```bash
   mkdir -p $M
   docker exec -i westwood-db psql -U westwood -d westwood -At -F ' ' \
     < scripts/postgres/row-counts.sql > $M/counts-old.txt
   docker exec westwood-db pg_dump -U westwood -Fc westwood > $M/westwood.dump
   ```
7. `docker compose up -d westwood-db postgres`: recreates `westwood-db`
   without the host port, and starts `postgres`. Wait until
   `docker ps` shows `postgres` healthy.
8. **(you)** `task db:create-app APP=westwood`, entering the two role
   passwords.
9. Restore as the owner role, stopping at the first error, then reapply
   the grants and compare row counts:
   ```bash
   docker exec -i postgres pg_restore -U postgres -d westwood \
     --no-owner --no-acl --role=westwood_migrate --exit-on-error < $M/westwood.dump
   task db:create-app APP=westwood </dev/null     # roles exist: no prompts
   task db:row-counts DB=westwood > $M/counts-new.txt
   diff $M/counts-old.txt $M/counts-new.txt        # must be empty
   ```
10. **(you)** In `westwood.env`, set
    `DATABASE_URL=postgresql://westwood_migrate:<password>@postgres:5432/westwood`.
    Until Phase 3b, Westwood runs Flyway in its own entrypoint with
    these credentials, so it needs the owner role. Optionally delete
    the unused `FLYWAY_*` and `POSTGRES_*` lines.
11. `docker compose up -d`: recreates `westwood` on `db-net`. Check
    `task westwood:logs` (Flyway should find the schema up to date),
    that `westwood.alexgs.me` loads and signs in, and that mining works.
12. `task db:dump`, and check `/mnt/blockstore/postgres-dumps/shared/`
    (`westwood-*.dump`, `globals-*.sql`) and `plausible/`.
13. Add the 05:45 `cron:postgres-dump` line to the crontab (see
    `crontab.txt`); the next morning, check `~/cron.log`.

**Rollback** (until the follow-up): point `DATABASE_URL` back at
`westwood-db` as user `westwood`, and start Westwood without waiting for
`postgres` or `westwood-migrate` (`--no-deps`, in case one of them is the
problem). `westwood-db` is still running, on `webapp-net`, with its data
untouched since step 5. The old password is `POSTGRES_PASSWORD` in
`westwood-db.env` (URL-safe), so the URL can be rebuilt without typing it:

```bash
cd ~/devops/enceladus
cp -p westwood.env westwood.env.shared-postgres    # keep the current version
pw=$(sed -n 's/^POSTGRES_PASSWORD=//p' westwood-db.env)
sed -i "s#^DATABASE_URL=.*#DATABASE_URL=postgresql://westwood:${pw}@westwood-db:5432/westwood#" westwood.env
unset pw
docker compose up -d --no-deps westwood
```

Anything Westwood wrote to the shared instance after step 5 would be
missing; it can be brought back from a dump of the shared instance.

## Phase 3 follow-up: remove `westwood-db`

After two weeks without trouble:

- Remove the `westwood-db` service from `docker-compose.yml`, and the
  `westwood-db.env` note from the README; deploy with
  `docker compose up -d --remove-orphans`.
- On the droplet: delete `westwood-db.env`,
  `/mnt/blockstore/westwood-db-data` (needs `sudo`) and
  `/mnt/blockstore/postgres-dumps/migration-westwood`.

## Phase 3b: Westwood uses its app role

Westwood's entrypoint ran Flyway with credentials taken from
`DATABASE_URL` (as flags, so `FLYWAY_*` variables were ignored), which
forced the app to run as the schema owner. It also used Flyway 10.22,
which warns that Postgres 18 is untested.

- **Westwood repo** (spec and plan 35, `migrations-image`, PR #52):
  a `ghcr.io/alexgs/westwood-migrations` image (Flyway 13.15.0 with the
  migrations baked in, configured by `FLYWAY_*`, clean disabled); the
  app image loses Flyway, the JRE and its entrypoint (1.7GB → 1.08GB); a
  release builds and pushes both images with the same tags. Released as
  1.5.1.
- **This repo:**
  - one-shot `westwood-migrate` service (`westwood-migrations:latest`,
    `restart: "no"`, on `db-net`, waits for `postgres`), with its own
    `westwood-migrate.env` holding only the `FLYWAY_*` settings for
    `westwood_migrate`;
  - `westwood` waits for it with `condition:
    service_completed_successfully`;
  - `westwood.env.example`'s `DATABASE_URL` uses `westwood_app`;
  - `westwood:update` pulls both images; new `westwood:migrate`.

**Deploying** (only after the Westwood release has pushed both images):

1. Check the droplet can pull the new, private package:
   `docker pull ghcr.io/alexgs/westwood-migrations:latest`.
2. Snapshot: `task blockstore:snapshot NAME=pre-restructure-phase3b`.
3. **(you)** Create `westwood-migrate.env` from the template, with the
   `westwood_migrate` password, mode 600.
4. Update the checkout; `docker compose pull westwood westwood-migrate`.
5. `task westwood:migrate`: must say the schema is up to date.
6. **(you)** In `westwood.env`, switch `DATABASE_URL` to
   `postgresql://westwood_app:<password>@postgres:5432/westwood`.
7. `docker compose up -d westwood`; check it's healthy, signs in, mines,
   and that `pg_stat_activity` shows only `westwood_app` connected.

**Rollback:** put `westwood_migrate` back in `westwood.env`'s
`DATABASE_URL` and `docker compose up -d --no-deps westwood`. An app
image from v1.5.0 or earlier still runs Flyway in its entrypoint; as
`westwood_app`, that succeeds when nothing is pending (tested).

## Phase 3C: Move alexgs.me's DNS to DigitalOcean

Namecheap stays the registrar; only the DNS hosting moves, so records
can be managed from this repo. `automatacodex.com` stays on Namecheap's
DNS for now and can follow the same steps later.

**Repo changes**

- `enceladus/dns/alexgs.me.records`: all 26 records, read from
  Namecheap's nameserver on 2026-12-20 (the website on Vercel, the
  droplet, Clerk's records for Convex, Skyreach and Westwood, and email:
  Forward Email MX, SPF and verification TXT).
- `enceladus/scripts/dns.py`, behind `task dns:check`, `dns:diff` and
  `dns:apply`: compare a nameserver with the file; compare DigitalOcean
  with the file; make DigitalOcean match it (shows the plan and asks;
  never deletes without `DELETE=yes`).
- `DIGITALOCEAN_DNS_TOKEN` in `.env`: a long-lived token with only the
  `domain` scopes, separate from the snapshot token, so DNS can be
  changed from the droplet later.

**Switching**

1. **(you)** Create the token in the DigitalOcean panel (custom scopes
   `domain:create`, `domain:read`, `domain:update`, `domain:delete`) and
   add it to `enceladus/.env` as `DIGITALOCEAN_DNS_TOKEN`. Save it in the
   password manager.
2. Update the checkout; `task dns:diff ZONE=alexgs.me` (expect: create
   the zone and 26 records), then apply.
3. `task dns:check ZONE=alexgs.me`: DigitalOcean's nameserver must
   answer exactly as the file, and `NS=dns1.registrar-servers.com`
   must still match too, so both providers agree. **For a new zone,
   check all three of `ns1`/`ns2`/`ns3.digitalocean.com` repeatedly
   until they're stable** (e.g. 5 clean rounds 2 minutes apart, then
   each name 10 times per server): on 2026-12-20, ns3 kept serving
   an empty or partial copy of the new zone for about 20 minutes,
   answering `NXDOMAIN` for some names some of the time. Switching
   then would have let resolvers cache "doesn't exist" for 30 minutes.
4. **(you)** At Namecheap, Domain → Nameservers → Custom DNS:
   `ns1.digitalocean.com`, `ns2.digitalocean.com`,
   `ns3.digitalocean.com`. DNSSEC must stay off (it is).
5. Watch the switch spread (`dig NS alexgs.me @1.1.1.1`,
   `task dns:check ZONE=alexgs.me RESOLVER=1.1.1.1` and `8.8.8.8`), and
   check every site, a Clerk sign-in, and mail to an `@alexgs.me`
   address. Both providers answer identically during the switch, so
   there's no gap, however long resolvers cache the old nameservers.
6. Leave the records at Namecheap untouched for a week; turn off
   Namecheap's Dynamic DNS (unused).

**Rollback:** set the nameservers at Namecheap back to "Namecheap
BasicDNS". Its records are unchanged.

## Phase 4: oauth2-proxy for several apps

**Repo changes**

- `oauth2-proxy.env.example`: redirect URL
  `https://auth.alexgs.me/oauth2/callback`; `COOKIE_DOMAINS` and
  `WHITELIST_DOMAINS` `.alexgs.me` (sign-in starts on the app's host and
  finishes on `auth.alexgs.me`, so the CSRF and session cookies must be
  readable on both); `SET_XAUTHREQUEST=true`. The rest stays: GitHub
  provider, `GITHUB_USERS=alexgs`, static 202 upstream, reverse proxy,
  skip provider button.
- `docker-compose.yml`: oauth2-proxy's router is
  ``Host(`auth.alexgs.me`)``; the shared forwardauth middleware adds
  `authResponseHeaders=X-Auth-Request-Email`.
- A `whoami` test page (`traefik/whoami`) at `whoami.alexgs.me` behind
  the middleware, in compose profile `test` so it's off by default:
  `task auth:test-up` / `auth:test-down`. Kept, rather than added and
  removed, to check sign-in again later (e.g. for Moneypants).
- DNS: `auth` and `whoami` CNAMEs in `dns/alexgs.me.records`.
- README "oauth2-proxy" section; CLAUDE.md.

**Tested locally (2026-12-21)**, with the real labels and env template,
Traefik 3.6 and oauth2-proxy v7.8.1, and a mock OIDC provider in place
of GitHub: a signed-out request to `whoami.alexgs.me/some/page?x=1` goes
to the provider, back through `auth.alexgs.me/oauth2/callback`, and
lands on the original URL with `X-Auth-Request-Email`; the cookie's
domain is `.alexgs.me`; a forged header (any case) is replaced, and
signed out never reaches the app; a garbage cookie is sent to sign in;
a post-sign-in redirect to `evil.example.com` or `alexgs.me.evil.example`
lands on `auth.alexgs.me/` instead, while `skyreach.alexgs.me/ok` is
allowed. Left for production: GitHub's callback and the `alexgs`-only
restriction.

**Deploying** (after Phase 3C has finished switching nameservers)

1. `task blockstore:snapshot NAME=pre-restructure-phase4`.
2. Update the checkout; `task dns:diff ZONE=alexgs.me` (expect: create
   `auth` and `whoami`), apply, and `task dns:check` until DigitalOcean's
   nameservers answer them consistently.
3. **(you)** GitHub OAuth App (github.com/settings/developers): homepage
   `https://auth.alexgs.me`, callback
   `https://auth.alexgs.me/oauth2/callback`.
4. In `oauth2-proxy.env` (none of these lines are secret; keep a copy of
   the file first): `OAUTH2_PROXY_REDIRECT_URL` and
   `OAUTH2_PROXY_WHITELIST_DOMAINS` as in the template, and add
   `OAUTH2_PROXY_COOKIE_DOMAINS` and `OAUTH2_PROXY_SET_XAUTHREQUEST`.
5. `docker compose up -d oauth2-proxy`, then `task auth:test-up`.

**Checks** (in a private browser window, so no old cookies)

- `https://whoami.alexgs.me` goes to GitHub, then back to whoami, which
  shows `X-Auth-Request-Email` with your GitHub email.
- In the browser's dev tools, the `_oauth2_proxy` cookie's domain is
  `.alexgs.me`.
- A forged header is replaced on the real Traefik: with the session
  cookie copied from the browser,
  ```bash
  curl -s -H 'Cookie: _oauth2_proxy=…' \
       -H 'X-Auth-Request-Email: forged@example.com' https://whoami.alexgs.me
  ```
  shows only your real email.
- `task auth:test-down`.

**Rollback:** restore the copy of `oauth2-proxy.env`, revert the PR, and
set the GitHub OAuth App's URLs back. No app depends on oauth2-proxy yet.

## Phase 5: Deploy Moneypants

**Moneypants repo:** `docker-compose.prod.yml` joins `db-net` (external,
`name: db-net`) on both services, alongside `webapp-net`.

**This repo**

- `docker-compose.yml`, copied from Moneypants' reference compose:
  - `moneypants-migrate`: `ghcr.io/alexgs/moneypants-migrations`,
    `restart: "no"`, `env_file: moneypants-migrate.env` (`FLYWAY_*` for
    `moneypants_migrate` only), on `db-net`;
  - `moneypants`: `ghcr.io/alexgs/moneypants`, `depends_on`
    `moneypants-migrate` completing successfully,
    `env_file: moneypants.env` (`DATABASE_URL` for `moneypants_app`,
    `AUTH_ALLOWED_EMAILS`), and
    `AUTH_PROXY_SECRET: ${MONEYPANTS_PROXY_SECRET}`; on `db-net` and
    `webapp-net`; labels:
    ```yaml
    - "traefik.enable=true"
    - "traefik.http.routers.moneypants.rule=Host(`moneypants.alexgs.me`)"
    - "traefik.http.routers.moneypants.tls=true"
    - "traefik.http.routers.moneypants.tls.certresolver=enceladus-resolver"
    - "traefik.http.routers.moneypants.middlewares=oauth2-proxy@docker,moneypants-proxy-secret@docker"
    - "traefik.http.middlewares.moneypants-proxy-secret.headers.customrequestheaders.X-Proxy-Secret=${MONEYPANTS_PROXY_SECRET}"
    - "traefik.http.services.moneypants.loadbalancer.server.port=3000"
    ```
  - `MONEYPANTS_PROXY_SECRET` lives in `.env`, so compose fills in both
    the label and the app's variable from one value. It shows in
    `docker inspect` and the Traefik dashboard, both reachable only on
    the droplet.
- `moneypants.env.example`, `moneypants-migrate.env.example`, and a
  `MONEYPANTS_PROXY_SECRET` line in `.env.example`
  (`openssl rand -base64 32`).
- `Taskfile.yml`: `moneypants:logs`, `moneypants:restart`,
  `moneypants:shell`, `moneypants:update` (pulls both images),
  `moneypants:db:psql`.
- `enceladus/README.md` and root `README.md`: add Moneypants.

**On the droplet**

1. `task blockstore:snapshot NAME=pre-restructure`.
2. DNS: `moneypants.alexgs.me` CNAME.
3. `task db:create-app APP=moneypants`; save both passwords.
4. Fill in the env files and the proxy secret, `git pull`, `task up`.
5. Check: `moneypants-migrate` exited 0; `/api/health` reports the
   latest migration; signing in works; a request from another container
   straight to `moneypants:3000` without the secret gets a 401.

## Optional, later

- **Failure alerts:** the snapshot, prune and dump jobs ping a heartbeat
  service (e.g. healthchecks.io), which emails when one doesn't check
  in. Worth doing once Moneypants holds real data.
- **A copy outside DigitalOcean:** snapshots live in the same DO
  account. Copy Moneypants dumps to the laptop or DO Spaces now and
  then.
- **Drop `westwood-db-*` from the prune script** once the last old
  snapshot is gone (about a week after Phase 2).
- **Delete the `pre-restructure-*` snapshots** a few weeks after Phase 5.
