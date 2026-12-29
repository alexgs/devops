# DevOps

Personal infrastructure repository for managing self-hosted web applications on DigitalOcean using Docker Compose and Traefik.

## Overview

This repo contains infrastructure-as-code, deployment configurations, and operational documentation for running several personal projects on a DigitalOcean Droplet (Enceladus). Key technologies include:

- **Traefik** as a reverse proxy with automatic HTTPS via Let's Encrypt
- **Docker Compose** for service orchestration
- **Task** (go-task) for deployment automation
- **PostgreSQL** for persistent storage
- **DigitalOcean** for hosting

## Structure

- `enceladus/` — Production infrastructure for the Enceladus droplet: Docker Compose, Traefik, oauth2-proxy and backup scripts
- `daphnis/` — Retired: configuration for the Daphnis droplet, which no longer exists. Kept for reference.
- `docker-images/` — Custom Docker images for local development (Node.js and Flyway environments)
- `docs/` — Reference docs for PostgreSQL and deployment procedures

## Deployed Applications

All on Enceladus:

- **Convex** — Personal Claude conversation archive (`convex.alexgs.me`)
- **Gold Stars** — One-tap gold star sheet (`stars.alexgs.me`)
- **Moneypants** — Envelope budgeting on an append-only ledger (`moneypants.alexgs.me`)
- **Plausible** — Web analytics (`analytics.automatacodex.com`)
- **Skyreach** — D&D campaign website (`skyreach.alexgs.me`)
- **Westwood** — Twitter timeline engagement analyzer (`westwood.alexgs.me`)

## License

MIT License — see [LICENSE](LICENSE) for details.

