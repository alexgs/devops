# Enceladus

Deployment and infrastructure-as-code for Enceladus (DigitalOcean Droplet).

## Overview

Enceladus hosts personal web applications using Docker Compose with Traefik as a reverse proxy for automatic HTTPS via Let's Encrypt.

**Current services:**
- **Convex**: Conversation archive application (`convex.alexgs.me`)
- **Gold Stars**: Gold star sheet (`stars.alexgs.me`), behind oauth2-proxy
- **Moneypants**: Envelope budgeting (`moneypants.alexgs.me`), behind oauth2-proxy
- **oauth2-proxy**: GitHub sign-in (`auth.alexgs.me`) for apps without their own, via Traefik forward-auth. Moneypants and Gold Stars use it (see "oauth2-proxy")
- **Plausible**: Web analytics (`analytics.automatacodex.com`), with its own Postgres and ClickHouse containers
- **Skyreach**: D&D campaign website (`skyreach.alexgs.me`)
- **Traefik**: Reverse proxy with automatic HTTPS
- **Westwood**: Twitter timeline engagement analyzer (`westwood.alexgs.me`)

## Prerequisites

- DigitalOcean Droplet running Ubuntu 24.04
- Docker and Docker Compose installed on the droplet
- DNS records for each service (see "DNS")
- [Task](https://taskfile.dev) installed for task automation

## First-Time Setup

### 1. Clone Repository on Server

```bash
ssh alexgs@enceladus
cd ~
mkdir -p devops
cd devops
git clone <repo-url> .
cd enceladus
```

### 2. Configure Environment Variables

```bash
# Copy environment templates
cp .env.example .env
cp convex.env.example convex.env
cp gold-stars.env.example gold-stars.env
cp gold-stars-migrate.env.example gold-stars-migrate.env
cp moneypants.env.example moneypants.env
cp moneypants-migrate.env.example moneypants-migrate.env
cp skyreach.env.example skyreach.env
cp oauth2-proxy.env.example oauth2-proxy.env
cp postgres.env.example postgres.env
cp westwood.env.example westwood.env
cp westwood-migrate.env.example westwood-migrate.env

# Edit environment files and add your actual API keys and secrets
nano convex.env
nano gold-stars.env
nano gold-stars-migrate.env
nano moneypants.env
nano moneypants-migrate.env
nano skyreach.env
nano oauth2-proxy.env
nano postgres.env
nano westwood.env
nano westwood-migrate.env

# The env files hold secrets: make them readable only by you
chmod 600 .env *.env
```

Plausible also needs `plausible.env`, `plausible-db.env` and
`plausible-events-db.env` (templates alongside). Until the follow-up to
Phase 3 of [the restructure plan](../docs/enceladus-restructure-plan.md)
removes it, the unused `westwood-db` service still needs a
`westwood-db.env` with `POSTGRES_USER`, `POSTGRES_PASSWORD` and
`POSTGRES_DB`.

**Required credentials for Convex:**
- Clerk authentication keys (production keys from dashboard.clerk.com)
- OpenAI API key
- Anthropic API key
- FontAwesome NPM auth token
- GitHub OAuth client ID and secret

**Required credentials for Skyreach:**
- Clerk authentication keys (production keys from dashboard.clerk.com)

**Required for Moneypants:**
- `moneypants_migrate` and `moneypants_app` passwords, from `task db:create-app APP=moneypants`
- `MONEYPANTS_PROXY_SECRET` in `.env`: `openssl rand -base64 32`

**Required for Gold Stars:**
- `gold_stars_migrate` and `gold_stars_app` passwords, from `task db:create-app APP=gold_stars`
- `GOLD_STARS_PROXY_SECRET` in `.env`: `openssl rand -base64 32`

**Required credentials for oauth2-proxy:**
- GitHub OAuth app client ID and secret (callback URL `https://auth.alexgs.me/oauth2/callback`)
- Cookie secret: `openssl rand -base64 32 | tr -- '+/' '-_'`

### 3. Create Let's Encrypt Storage

```bash
# The acme.json file must have restricted permissions
touch letsencrypt/acme.json
chmod 600 letsencrypt/acme.json
```

### 4. Create Host Directories for Bind Mounts

Application data, logs, and databases persist to host-mounted directories
on the attached block storage volume so writes survive image rebuilds and
container restarts. These directories must exist before `docker compose up`
runs, or the bind mounts will fail.

```bash
sudo mkdir -p /mnt/blockstore/convex/logs
sudo mkdir -p /mnt/blockstore/convex/search-log
sudo mkdir -p /mnt/blockstore/plausible/db-data
sudo mkdir -p /mnt/blockstore/plausible/event-data
sudo mkdir -p /mnt/blockstore/plausible/event-logs
sudo mkdir -p /mnt/blockstore/postgres
sudo mkdir -p /mnt/blockstore/westwood-db-data
sudo chown 999:999 /mnt/blockstore/plausible/db-data /mnt/blockstore/westwood-db-data

# Nightly database dumps, written by the alexgs user's cron job
sudo mkdir -p /mnt/blockstore/postgres-dumps
sudo chown alexgs:alexgs /mnt/blockstore/postgres-dumps
sudo chmod 700 /mnt/blockstore/postgres-dumps
```

The shared `postgres` container sets up the ownership of its own data
folder on first start.

### 5. Start Services

```bash
# Start all services
task up

# Follow logs to verify startup
task convex:logs
task skyreach:logs
task traefik:logs
```

### 6. Verify Deployment

- Visit `https://convex.alexgs.me` - should redirect to HTTPS and show valid certificate
- Visit `https://skyreach.alexgs.me` - should redirect to HTTPS and show valid certificate
- Check Traefik logs for any certificate errors: `task traefik:logs`
- Check Convex logs for application errors: `task convex:logs`
- Check Skyreach logs for application errors: `task skyreach:logs`

## Common Operations

### Deploy Updates

**Convex:**
```bash
# Pull latest image and restart service
task convex:update
```

**Skyreach:**
```bash
# Pull latest image and restart service
task skyreach:update
```

### View Logs

```bash
# Follow Convex logs
task convex:logs

# Follow Skyreach logs
task skyreach:logs

# Follow Traefik logs (for routing/SSL issues)
task traefik:logs

# View all service logs
docker compose logs -f
```

### Restart Services

```bash
# Restart just Convex
task convex:restart

# Restart just Skyreach
task skyreach:restart

# Restart all services
task down && task up
```

### Access Container Shell

```bash
# Open shell in Convex container
task convex:shell

# Open shell in Skyreach container
task skyreach:shell
```

### Stop All Services

```bash
task down
```

### Access Traefik Dashboard

The dashboard is only accessible from localhost for security. To access it:

```bash
# From your local machine, create an SSH tunnel
ssh -L 8080:localhost:8080 alexgs@enceladus

# Then visit in your browser
http://localhost:8080/dashboard/
```

## Backups

Everything on the block storage volume (`/mnt/blockstore`: every app's
data, databases and logs) is backed up by DigitalOcean volume
snapshots. DigitalOcean has no schedule for volume snapshots, so cron
on enceladus takes them with `doctl`:

- **06:00 UTC:** `task cron:blockstore-snapshot` takes a snapshot named
  `blockstore-<timestamp>`.
- **06:30 UTC:** `task cron:blockstore-snapshot-prune` deletes daily
  snapshots older than 7 days. It only deletes names that exactly match
  `blockstore-YYYYMMDD-HHMMSS` (or `westwood-db-YYYYMMDD-HHMMSS`, the
  name used before the rename); any other snapshot is never touched.

Databases also get logical dumps at 05:45 UTC, so each snapshot holds
dumps that restore on any Postgres version (see "Shared Postgres"
below).

The canonical schedule is in `crontab.txt`; changes to it need
`crontab -e` on enceladus to take effect. The jobs need
`DIGITALOCEAN_ACCESS_TOKEN` and `BLOCKSTORE_VOLUME_ID` in `.env` (see
`.env.example`).

The `.env` and `*.env` files and `letsencrypt/acme.json` are on the
droplet's root disk, not the volume, so they are **not** in the
snapshots. Keep copies of the env files in a password manager.

```bash
# List volume snapshots
doctl compute snapshot list --resource volume --format Name,CreatedAt,Size

# Snapshot before a risky change; kept until you delete it by hand
task blockstore:snapshot NAME=pre-<change>

# See what the next prune would delete, without deleting anything
task blockstore:prune-dry-run

# Snapshot and prune output
tail -100 /home/alexgs/cron.log
```

If a scheduled snapshot didn't run, check `/home/alexgs/cron.log` and
verify the `DIGITALOCEAN_ACCESS_TOKEN` in `.env` is still valid.

## Shared Postgres

One Postgres 18 instance (`postgres`) serves Westwood, Moneypants, Gold
Stars and future apps.
Plausible keeps its own instance (`plausible_db`), since its versions
follow Plausible's releases.

- **Network:** `postgres` is only on `db-net`. A service that needs the
  database joins `db-net` (and `webapp-net` too, if Traefik routes to
  it), and connects to host `postgres`, port 5432.
- **Host port:** `127.0.0.1:5432` on the droplet, for SSH tunnels.
- **Data:** `/mnt/blockstore/postgres` (Postgres 18 keeps its files in
  `18/docker` inside it).
- **Superuser:** `postgres`, password in `postgres.env`. Apps never use
  it.

**Each app gets its own database and two roles:**

| Role | Can | Used by |
| --- | --- | --- |
| `<app>_migrate` | own the database and schema (DDL) | Flyway |
| `<app>_app` | connect, read and write rows | the app |

No other role (except the superuser) can connect to an app's database.

```bash
# Create (or update) an app's database and roles. Asks for each new
# role's password; generate them with:
#   openssl rand -base64 32 | tr '+/' '-_' | tr -d '='
task db:create-app APP=<name>

# psql as the superuser
task db:psql              # postgres database
task db:psql DB=<name>    # an app's database

# Exact row counts for every table (e.g. to check a restore)
task db:row-counts DB=<name>
```

`db:create-app` is safe to run again: it only creates what's missing,
and reapplies the grants, which also covers tables that already exist.
Run it again after restoring a dump. Passwords must be URL-safe
(`A-Z a-z 0-9 . _ ~ -`, at least 24 characters), because they go into
connection URLs unencoded.

**Dumps:** every night at 05:45 UTC, `task cron:postgres-dump` dumps each
database on both instances to `/mnt/blockstore/postgres-dumps/`
(`shared/` and `plausible/`, with a `globals-*.sql` of roles per
instance), keeping 7 days. `task db:dump` runs it by hand. To restore
one database into a freshly created, empty one:

```bash
docker exec -i postgres pg_restore -U postgres -d <name> --no-owner \
  --no-acl --role=<name>_migrate --exit-on-error \
  < /mnt/blockstore/postgres-dumps/shared/<name>-<timestamp>.dump
task db:create-app APP=<name>    # reapply the grants
```

## oauth2-proxy

GitHub sign-in for any app on `*.alexgs.me` that has none of its own.
Only the `alexgs` GitHub account can sign in.

**How it works:** Traefik's `oauth2-proxy` forward-auth middleware asks
oauth2-proxy about every request to a protected app. A signed-in request
gets a 202 and goes on to the app, with `X-Auth-Request-Email` set to the
user's email. Anyone else is sent to GitHub, which calls back to
`https://auth.alexgs.me/oauth2/callback`, and from there back to the page
they asked for. The session cookie is set for `.alexgs.me`, so one sign-in
covers every protected app for 7 days.

**Putting an app behind it:** a DNS record (see "DNS") and one label on
the app's router:

```yaml
- "traefik.http.routers.<app>.middlewares=oauth2-proxy@docker"
```

Nothing changes at GitHub or in oauth2-proxy.

**Trusting the identity header:** Traefik deletes any
`X-Auth-Request-Email` a client sends before adding the real one, so a
browser can't forge it. But every container on `webapp-net` can reach an
app directly, so an app that relies on the header should also require a
secret only Traefik adds (Moneypants and Gold Stars each do this with
`X-Proxy-Secret`).

**Testing sign-in:** `task auth:test-up` starts a page at
`https://whoami.alexgs.me`, behind the middleware, that shows every header
it receives. `task auth:test-down` removes it. It's off by default.

**Notes:**
- Moneypants and Gold Stars are behind it now.
- A signed-out request with `Accept: application/json` gets a 401 instead of
  the redirect to GitHub, so an app's background requests can tell that the
  session has ended.
- The session cookie also reaches the apps that don't use oauth2-proxy
  (Convex, Skyreach, Westwood). It's encrypted, and they ignore it.
- After sign-in, oauth2-proxy only redirects to `*.alexgs.me`
  (`OAUTH2_PROXY_WHITELIST_DOMAINS`); any other target lands on
  `auth.alexgs.me` instead.
- Apps on another domain (e.g. `automatacodex.com`) can't share this
  cookie, and would need their own oauth2-proxy.

## DNS

`alexgs.me` is registered at Namecheap, and its DNS is hosted on
DigitalOcean (nameservers `ns1`/`ns2`/`ns3.digitalocean.com`).
(`automatacodex.com` is still on Namecheap's DNS.)

**The zone lives in git:** `dns/alexgs.me.records` lists every record, one
per line. To change DNS, edit the file and apply it; don't edit records in
the DigitalOcean panel, or the next `dns:diff` will report them as extra.

```bash
task dns:diff ZONE=alexgs.me     # what differs between the file and DigitalOcean
task dns:apply ZONE=alexgs.me    # shows the changes, asks, then makes them
task dns:check ZONE=alexgs.me    # ask DigitalOcean's nameserver for every record
task dns:check ZONE=alexgs.me RESOLVER=1.1.1.1   # what the world sees
```

- `dns:apply` creates the zone if it's missing, creates missing records and
  fixes TTLs. Records on DigitalOcean that aren't in the file are listed
  and kept, unless you add `DELETE=yes`.
- `dns:diff` and `dns:apply` need `DIGITALOCEAN_DNS_TOKEN` in `.env`: a
  token with only the `domain` scopes, separate from the snapshot token.
  `dns:check` needs no token.
- The records include more than the droplet: the website (Vercel), Clerk's
  sign-in and email records for each app, and email (Forward Email MX, SPF
  and the Forward Email verification). Copy any change to those exactly.

**A service on the droplet** gets a CNAME to `enceladus.alexgs.me.`, so the
droplet's IP is in one place (`enceladus`'s A record):

```
CNAME  newapp                              enceladus.alexgs.me.
```

## Troubleshooting
## Troubleshooting

### SSL Certificate Issues

**Problem:** Let's Encrypt certificate not generating

**Solutions:**
1. Verify DNS record points to droplet: `dig convex.alexgs.me`
2. Verify ports 80 and 443 are open in firewall
3. Check Traefik logs: `task traefik:logs`
4. Verify `letsencrypt/acme.json` has correct permissions: `ls -la letsencrypt/`

### Service Won't Start

**Problem:** Container exits or won't start

**Solutions:**
1. Check logs: `task convex:logs`
2. Verify environment variables: `docker exec convex env | grep CLERK`
3. Verify image pulled: `docker images | grep convex`
4. Check docker-compose syntax: `docker compose config`

### Can't Access Service

**Problem:** Service not accessible at domain

**Solutions:**
1. Check if container is running: `docker ps`
2. Check Traefik routing: `task traefik:logs`
3. Verify DNS: `dig convex.alexgs.me`
4. Check Traefik can see service: `docker exec webserver cat /etc/traefik/traefik.yml`

## Adding New Services

To add another web application:

1. Add service definition to `docker-compose.yml` (use Convex as template)
2. Create `<service-name>.env.example` and `<service-name>.env` files
3. Add Traefik labels for routing and TLS
4. Add task commands to `Taskfile.yml`
5. Add a DNS record to `dns/alexgs.me.records` and `task dns:apply ZONE=alexgs.me` (see "DNS")
6. Start with `task up`

## Application-Specific Notes

### Skyreach D&D Website

The Skyreach D&D campaign website is deployed as a containerized Astro SSR application with Clerk authentication.

**Key details:**
- Campaign data is baked into the Docker image at `/app/data/`
- No volumes needed for data persistence
- To update campaign content, rebuild the Docker image and run `task skyreach:update`
- Requires Clerk authentication - ensure production keys are configured in `skyreach.env`

**Deploy updates:**
```bash
task skyreach:update
```

**View logs:**
```bash
task skyreach:logs
```

**Troubleshooting:**
If the site isn't loading:
1. Check container status: `docker ps | grep skyreach`
2. Check logs: `task skyreach:logs`
3. Verify DNS record: `dig skyreach.alexgs.me`
4. Check Traefik routing: `task traefik:logs`
5. Verify Clerk credentials are correctly configured

### Westwood

Westwood is a single-user Twitter timeline analyzer that surfaces
engagement recommendations via Claude. Unlike the other apps on
enceladus, it requires a one-time OAuth bootstrap to store its X tokens
in the database before live mining works.

**Key details:**
- Database `westwood` on the shared Postgres instance (see "Shared
  Postgres"), roles `westwood_migrate` and `westwood_app`
- Two images: the app (`ghcr.io/alexgs/westwood`) connects as
  `westwood_app` (`westwood.env`), which can only read and write rows.
  Migrations run from `ghcr.io/alexgs/westwood-migrations` in the one-shot
  `westwood-migrate` service, as `westwood_migrate` (`westwood-migrate.env`),
  every time compose starts `westwood`; a failed migration keeps
  `westwood` from starting
- The old `westwood-db` container is still running but unused, as a
  rollback, until a follow-up PR removes it
- Sign-in via Clerk hosted UI (production Clerk app, separate from dev)

**First-time bootstrap (one-time, after first deploy):**

From the laptop:
```bash
# Open an SSH tunnel forwarding laptop:5432 to enceladus:127.0.0.1:5432
ssh -L 5432:127.0.0.1:5432 alexgs@enceladus

# In a separate terminal, with DATABASE_URL pointed at localhost:5432:
DATABASE_URL=postgresql://westwood_app:PASSWORD@localhost:5432/westwood \
  task x:bootstrap
```

The OAuth PKCE flow runs on the laptop; the resulting tokens land in the
production database through the tunnel. After this,
live mining works from the deployed instance.

**Deploy updates:**
```bash
task westwood:update     # pulls both images, migrates, restarts Westwood
task westwood:migrate    # run the migrations alone and show their output
```

**View logs:**
```bash
task westwood:logs
```

**Database access:**
```bash
task westwood:db:psql
```

**Troubleshooting:**
If `westwood.alexgs.me` returns 502:
1. Check container status: `docker ps | grep westwood`
2. Check the migrations: `docker compose logs westwood-migrate` — a
   failed migration stops `westwood` from starting
3. Check logs: `task westwood:logs`
4. Verify the database is up: `docker ps | grep postgres` (it should
   say "healthy")
5. Check Traefik routing: `task traefik:logs`

If `westwood.alexgs.me` loads but mining fails:
1. Confirm the account and its tokens exist: `task westwood:db:psql`,
   then `SELECT count(*) FROM account_credentials;`
2. If empty, the bootstrap was never run — see above
3. If present but expired, re-run the bootstrap

### Moneypants

Moneypants is a single-user envelope-budgeting app. It has no sign-in of
its own: oauth2-proxy signs in, and the app trusts the
`X-Auth-Request-Email` header only on requests that also carry the
`X-Proxy-Secret` Traefik adds.

**Key details:**
- Database `moneypants` on the shared Postgres instance (see "Shared
  Postgres"), roles `moneypants_migrate` and `moneypants_app`
- Two images: the app (`ghcr.io/alexgs/moneypants`) connects as
  `moneypants_app` (`moneypants.env`). Migrations run from
  `ghcr.io/alexgs/moneypants-migrations` in the one-shot
  `moneypants-migrate` service, as `moneypants_migrate`
  (`moneypants-migrate.env`), every time compose starts `moneypants`; a
  failed migration keeps `moneypants` from starting
- `MONEYPANTS_PROXY_SECRET` in `.env` fills in both the Traefik headers
  middleware (`moneypants-proxy-secret`) and the app's
  `AUTH_PROXY_SECRET`. Without it the app refuses to start
- `MONEYPANTS_TAG` in `.env` picks the tag for both images: `latest`, or
  a 7-character short commit SHA from Moneypants' `main`
- The reference compose file is `docker-compose.prod.yml` in the
  Moneypants repo; keep the two in step

**Deploy updates:**
```bash
task moneypants:update     # pulls both images, migrates, restarts Moneypants
task moneypants:migrate    # run the migrations alone and show their output
```

**Roll back:** set `MONEYPANTS_TAG` in `.env` to an earlier short SHA,
then `task moneypants:update`. A migration is not undone by this: roll
back only to a version that works with the current schema.

**View logs:**
```bash
task moneypants:logs
```

**Database access:**
```bash
task moneypants:db:psql
```

**Troubleshooting:**
If `moneypants.alexgs.me` returns 502:
1. Check the migrations: `docker compose logs moneypants-migrate`
2. Check logs: `task moneypants:logs`; a bad environment (e.g. a missing
   proxy secret) is reported at startup
3. Verify the database is up: `docker ps | grep postgres`

If every page returns 401 after signing in: the secret Traefik sends and
the app's don't match. Check `MONEYPANTS_PROXY_SECRET` in `.env`, then
`docker compose up -d moneypants` so both pick it up.

### Gold Stars

Gold Stars is a single-user gold star sheet at `stars.alexgs.me`. Like
Moneypants, it has no sign-in of its own: it trusts the
`X-Auth-Request-Email` header only on requests that also carry the
`X-Proxy-Secret` Traefik adds.

**Key details:**
- Database `gold_stars` (with an underscore) on the shared Postgres
  instance, roles `gold_stars_migrate` and `gold_stars_app`. The services,
  images and env files are named `gold-stars`
- Two images: the app (`ghcr.io/alexgs/gold-stars`) connects as
  `gold_stars_app` (`gold-stars.env`). Migrations run from
  `ghcr.io/alexgs/gold-stars-migrations` in the one-shot
  `gold-stars-migrate` service, as `gold_stars_migrate`
  (`gold-stars-migrate.env`), every time compose starts `gold-stars`; a
  failed migration keeps `gold-stars` from starting
- `GOLD_STARS_PROXY_SECRET` in `.env` fills in both the Traefik headers
  middleware (`gold-stars-proxy-secret`) and the app's
  `AUTH_PROXY_SECRET`
- `GOLD_STARS_TAG` in `.env` picks the tag for both images: `latest`, or a
  7-character short commit SHA from `main`
- The reference compose file is `docker-compose.prod.yml` in the
  gold-stars-app repo; keep the two in step

**Deploy updates:**
```bash
task gold-stars:update     # pulls both images, migrates, restarts Gold Stars
task gold-stars:migrate    # run the migrations alone and show their output
```

**Logs and database:** `task gold-stars:logs`, `task gold-stars:db:psql`.

Rolling back and troubleshooting work as for Moneypants, above. The first
deploy is in `docs/deploying.md` in the gold-stars-app repo.

## Directory Structure

```
enceladus/
├── docker-compose.yml      # Service definitions
├── Taskfile.yml           # Task automation commands
├── .env                   # Root environment variables (not committed)
├── *.env                  # Service-specific env files (not committed)
├── traefik/
│   └── traefik.yml       # Traefik configuration
├── letsencrypt/
│   └── acme.json         # Let's Encrypt certificates (not committed)
├── dns/
│   └── alexgs.me.records  # DNS zone (task dns:*)
└── scripts/
    ├── blockstore-snapshot*.sh   # Volume snapshot and prune (cron)
    ├── dns.py                    # task dns:check / dns:diff / dns:apply
    ├── postgres-dump.sh          # Nightly database dumps (cron)
    └── postgres/
        ├── create-app-db.sh      # task db:create-app
        └── row-counts.sql        # task db:row-counts

/mnt/blockstore/            # Block storage volume (not committed)
├── convex/
│   ├── logs/                # Application logs
│   └── search-log/          # Convex search log SQLite DB
├── plausible/
│   ├── db-data/              # Plausible Postgres data
│   ├── event-data/           # Plausible ClickHouse data
│   └── event-logs/           # Plausible ClickHouse logs
├── postgres/                 # Shared Postgres 18 data
├── postgres-dumps/           # Nightly dumps (shared/, plausible/)
└── westwood-db-data/          # Old Westwood Postgres data (until removed)
```

## Security Notes

- Never commit `.env` files or `letsencrypt/acme.json` to git
- Keep `acme.json` with `600` permissions
- Use production API keys in production environments
- Regularly update Docker images for security patches
