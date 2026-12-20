# Enceladus

Deployment and infrastructure-as-code for Enceladus (DigitalOcean Droplet).

## Overview

Enceladus hosts personal web applications using Docker Compose with Traefik as a reverse proxy for automatic HTTPS via Let's Encrypt.

**Current services:**
- **Convex**: Conversation archive application (`convex.alexgs.me`)
- **oauth2-proxy**: GitHub sign-in for apps without their own auth, via Traefik forward-auth. No app uses it at the moment; it moves to `auth.alexgs.me` in Phase 4 of [the restructure plan](../docs/enceladus-restructure-plan.md)
- **Plausible**: Web analytics (`analytics.automatacodex.com`), with its own Postgres and ClickHouse containers
- **Skyreach**: D&D campaign website (`skyreach.alexgs.me`)
- **Traefik**: Reverse proxy with automatic HTTPS
- **Westwood**: Twitter timeline engagement analyzer (`westwood.alexgs.me`)

## Prerequisites

- DigitalOcean Droplet running Ubuntu 24.04
- Docker and Docker Compose installed on the droplet
- DNS records configured (A or CNAME records pointing to droplet IP)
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
cp skyreach.env.example skyreach.env
cp oauth2-proxy.env.example oauth2-proxy.env

# Edit environment files and add your actual API keys and secrets
nano convex.env
nano skyreach.env
nano oauth2-proxy.env
```

**Required credentials for Convex:**
- Clerk authentication keys (production keys from dashboard.clerk.com)
- OpenAI API key
- Anthropic API key
- FontAwesome NPM auth token
- GitHub OAuth client ID and secret

**Required credentials for Skyreach:**
- Clerk authentication keys (production keys from dashboard.clerk.com)

**Required credentials for oauth2-proxy:**
- GitHub OAuth app client ID and secret (callback URL `https://signals.alexgs.me/oauth2/callback` until Phase 4 of the restructure plan changes it)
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
mkdir -p /mnt/blockstore/convex/logs
mkdir -p /mnt/blockstore/convex/search-log
mkdir -p /mnt/blockstore/plausible/db-data
mkdir -p /mnt/blockstore/plausible/event-data
mkdir -p /mnt/blockstore/plausible/event-logs
mkdir -p /mnt/blockstore/westwood-db-data
sudo chown 999:999 /mnt/blockstore/plausible/db-data /mnt/blockstore/westwood-db-data
```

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

## DNS Configuration

Each service requires a DNS record pointing to the Enceladus droplet:

**Option 1 - A Record:**
```
convex.alexgs.me    A    <Enceladus IP>
```

**Option 2 - CNAME (recommended):**
```
enceladus.alexgs.me    A       <Enceladus IP>
convex.alexgs.me       CNAME   enceladus.alexgs.me
skyreach.alexgs.me     CNAME   enceladus.alexgs.me
```

Using CNAME records means you only need to update the IP in one place if it changes.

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
5. Configure DNS (A or CNAME record)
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
enceladus, it requires a one-time OAuth bootstrap to populate its
`x_tokens` table before live mining works.

**Key details:**
- Dedicated Postgres 16 sibling container (`westwood-db`) with data
  on the attached block storage volume at
  `/mnt/blockstore/westwood-db-data`, covered by the daily volume
  snapshots (see "Backups" above).
- Postgres exposes `127.0.0.1:5432` on the droplet host (localhost-only)
  for the bootstrap flow's SSH tunnel
- Flyway migrations run at container entrypoint — slow or failing
  migrations will block container start
- Sign-in via Clerk hosted UI (production Clerk app, separate from dev)

**First-time bootstrap (one-time, after first deploy):**

From the laptop:
```bash
# Open an SSH tunnel forwarding laptop:5432 to enceladus:127.0.0.1:5432
ssh -L 5432:127.0.0.1:5432 alexgs@enceladus

# In a separate terminal, with DATABASE_URL pointed at localhost:5432:
DATABASE_URL=postgresql://westwood:PASSWORD@localhost:5432/westwood \
  task x:bootstrap
```

The OAuth PKCE flow runs on the laptop; the resulting `x_tokens` row
lands in the production database through the tunnel. After this,
live mining works from the deployed instance.

**Deploy updates:**
```bash
task westwood:update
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
2. Check logs: `task westwood:logs` — Flyway migration failures will
   surface here
3. Verify the database is up: `docker ps | grep westwood-db`
4. Check Traefik routing: `task traefik:logs`

If `westwood.alexgs.me` loads but mining fails:
1. Confirm `x_tokens` row exists:
   `task westwood:db:psql` then `SELECT * FROM x_tokens;`
2. If empty, the bootstrap was never run — see above
3. If present but expired, re-run the bootstrap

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
└── scripts/
    └── blockstore-snapshot*.sh   # Volume snapshot and prune (cron)

/mnt/blockstore/            # Block storage volume (not committed)
├── convex/
│   ├── logs/                # Application logs
│   └── search-log/          # Convex search log SQLite DB
├── plausible/
│   ├── db-data/              # Plausible Postgres data
│   ├── event-data/           # Plausible ClickHouse data
│   └── event-logs/           # Plausible ClickHouse logs
└── westwood-db-data/          # Westwood Postgres data
```

## Security Notes

- Never commit `.env` files or `letsencrypt/acme.json` to git
- Keep `acme.json` with `600` permissions
- Use production API keys in production environments
- Regularly update Docker images for security patches
