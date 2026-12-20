#!/usr/bin/env bash
set -euo pipefail

# Create (or bring up to date) an app's database and roles on the shared
# `postgres` instance. Run via `task db:create-app APP=<name>`.
#
#   <app>_migrate  LOGIN, owns the database and schema; used by Flyway
#   <app>_app      LOGIN, may connect and read/write rows; used by the app
#
# Safe to run again: roles and the database are created only if missing,
# and the grants are reapplied, which also covers tables that already
# exist (e.g. after a pg_restore). Run it again after restoring a dump.
#
# Passwords are asked for only when a role is created, and are sent to
# psql on stdin rather than as arguments, so they never appear in the
# process list or in shell history.
# They must be URL-safe ([A-Za-z0-9._~-], at least 24 characters), since
# they go into DATABASE_URL and JDBC URLs without URL-encoding.
# Generate one with: openssl rand -base64 32 | tr '+/' '-_' | tr -d '='

CONTAINER="${PG_CONTAINER:-postgres}"   # override only for testing
APP="${1:-}"

if ! [[ "$APP" =~ ^[a-z][a-z0-9_]{0,40}$ ]]; then
  echo "usage: $0 <app>   (lowercase letters, digits and underscores, starting with a letter)" >&2
  exit 1
fi

MIGRATE_ROLE="${APP}_migrate"
APP_ROLE="${APP}_app"

# Runs SQL from stdin (`-i`). Only for the here-doc below.
psql_super() {
  docker exec -i "$CONTAINER" psql -U postgres -X -v ON_ERROR_STOP=1 "$@"
}

# A query that needs no input. No `-i`, and stdin from /dev/null, so it
# can't swallow what the user types (or pipes) for the password prompts.
psql_query() {
  docker exec "$CONTAINER" psql -U postgres -X -v ON_ERROR_STOP=1 -At -d postgres -c "$1" </dev/null
}

role_exists() {
  [ "$(psql_query "SELECT 1 FROM pg_roles WHERE rolname = '$1'")" = 1 ]
}

ask_password() {
  local role=$1 pw pw2
  while :; do
    if ! read -rsp "Password for new role $role: " pw; then
      echo >&2; echo "error: no input for the password of $role" >&2
      exit 1
    fi
    echo >&2
    if ! [[ "$pw" =~ ^[A-Za-z0-9._~-]{24,}$ ]]; then
      echo "  must be at least 24 characters of A-Z a-z 0-9 . _ ~ -" >&2
      continue
    fi
    if ! read -rsp "Again: " pw2; then
      echo >&2; echo "error: no input for the password of $role" >&2
      exit 1
    fi
    echo >&2
    [ "$pw" = "$pw2" ] && break
    echo "  passwords didn't match" >&2
  done
  printf '%s' "$pw"
}

MIGRATE_PW=""
APP_PW=""
if role_exists "$MIGRATE_ROLE"; then
  echo "Role $MIGRATE_ROLE exists; keeping its password."
else
  MIGRATE_PW=$(ask_password "$MIGRATE_ROLE")
fi
if role_exists "$APP_ROLE"; then
  echo "Role $APP_ROLE exists; keeping its password."
else
  APP_PW=$(ask_password "$APP_ROLE")
fi

# Passwords and names are already restricted to characters that need no
# quoting, so they can go into \set safely.
psql_super -d postgres -q <<SQL
\set db '$APP'
\set migrate_role '$MIGRATE_ROLE'
\set app_role '$APP_ROLE'
\set migrate_pw '$MIGRATE_PW'
\set app_pw '$APP_PW'

SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'migrate_role', :'migrate_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'migrate_role') \gexec

SELECT format('CREATE ROLE %I LOGIN PASSWORD %L', :'app_role', :'app_pw')
WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = :'app_role') \gexec

SELECT format('CREATE DATABASE %I OWNER %I', :'db', :'migrate_role')
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = :'db') \gexec

-- Only the app's own roles (and superusers) may connect.
REVOKE ALL ON DATABASE :"db" FROM PUBLIC;
GRANT CONNECT, TEMPORARY ON DATABASE :"db" TO :"app_role";

\connect :db

-- In Postgres 15+, the public schema belongs to the database owner
-- (here the migrate role), and PUBLIC can't create objects in it.
GRANT USAGE ON SCHEMA public TO :"app_role";

-- Tables and sequences the migrate role creates later.
ALTER DEFAULT PRIVILEGES FOR ROLE :"migrate_role" IN SCHEMA public
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO :"app_role";
ALTER DEFAULT PRIVILEGES FOR ROLE :"migrate_role" IN SCHEMA public
  GRANT USAGE, SELECT ON SEQUENCES TO :"app_role";

-- Tables and sequences that already exist.
GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO :"app_role";
GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO :"app_role";
SQL

echo "Database $APP is ready: owner $MIGRATE_ROLE, app role $APP_ROLE."
if [ -n "$MIGRATE_PW$APP_PW" ]; then
  echo "Save the new password(s) in the password manager now."
fi
