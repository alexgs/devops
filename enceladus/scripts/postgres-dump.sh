#!/usr/bin/env bash
set -uo pipefail
# No `set -e`: one failed dump must not stop the others. Failures are
# counted, and the script exits non-zero at the end so they show in
# ~/cron.log.

# Nightly logical dumps of every Postgres database on enceladus.
# Invoked daily by cron at 05:45 UTC via `task cron:postgres-dump`, just
# before the 06:00 volume snapshot, so each snapshot includes fresh dumps.
# Run by hand with `task db:dump`.
#
# Layout (folders mode 700, files mode 600; the dumps hold app secrets
# such as Westwood's X tokens):
#
#   /mnt/blockstore/postgres-dumps/
#     shared/      the shared `postgres` instance
#       <db>-<timestamp>.dump      pg_dump -Fc, one per database
#       globals-<timestamp>.sql    roles (with password hashes)
#     plausible/   Plausible's own `plausible_db` instance, same layout
#
# Each file is written as .tmp and renamed only when the dump succeeded,
# so a failed dump never looks complete. Dumps older than RETENTION_DAYS
# are deleted; only files matching these names are ever touched.
#
# Restore one database (e.g. into a freshly created, empty database):
#   docker exec -i postgres pg_restore -U postgres -d <db> --no-owner \
#     --no-acl --role=<db>_migrate --exit-on-error < <db>-<timestamp>.dump

DUMP_ROOT="${DUMP_ROOT:-/mnt/blockstore/postgres-dumps}"
RETENTION_DAYS=7
TS=$(date -u +%Y%m%d-%H%M%S)
FAILURES=0

# Instances to dump: "<container> <folder>". Containers may be overridden
# only for testing.
INSTANCES=(
  "${SHARED_CONTAINER:-postgres} shared"
  "${PLAUSIBLE_CONTAINER:-plausible_db} plausible"
)

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) postgres-dump: $*"; }
fail() { log "FAILED: $*"; FAILURES=$((FAILURES + 1)); }

umask 077

# Write the output of a command to FILE, atomically: FILE.tmp first, then
# rename on success. Usage: write_atomic FILE command...
write_atomic() {
  local file=$1; shift
  if "$@" > "$file.tmp"; then
    mv "$file.tmp" "$file"
    log "wrote $file ($(du -h "$file" | cut -f1))"
  else
    rm -f "$file.tmp"
    fail "$file"
  fi
}

dump_instance() {
  local container=$1 dir="$DUMP_ROOT/$2" dbs db

  if ! mkdir -p "$dir" || ! chmod 700 "$DUMP_ROOT" "$dir"; then
    fail "can't create $dir"
    return
  fi

  if ! dbs=$(docker exec "$container" psql -U postgres -X -At -d postgres -c \
      "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1" \
      </dev/null); then
    fail "can't list databases in $container"
    return
  fi

  for db in $dbs; do
    write_atomic "$dir/$db-$TS.dump" \
      docker exec "$container" pg_dump -U postgres -Fc "$db"
  done

  write_atomic "$dir/globals-$TS.sql" \
    docker exec "$container" pg_dumpall -U postgres --globals-only
}

for instance in "${INSTANCES[@]}"; do
  # shellcheck disable=SC2086  # split "<container> <folder>"
  dump_instance $instance
done

# Prune: only our own file names, in our own folders. Leftover .tmp files
# from an interrupted run are cleared after a day.
for instance in "${INSTANCES[@]}"; do
  dir="$DUMP_ROOT/${instance#* }"
  [ -d "$dir" ] || continue
  find "$dir" -maxdepth 1 -type f \
    \( -name '*-[0-9]*-[0-9]*.dump' -o -name 'globals-[0-9]*-[0-9]*.sql' \) \
    -mmin +$((RETENTION_DAYS * 24 * 60)) -print -delete \
    | sed "s/^/$(date -u +%Y-%m-%dT%H:%M:%SZ) postgres-dump: pruned /"
  find "$dir" -maxdepth 1 -type f -name '*.tmp' -mmin +$((24 * 60)) -delete
done

if [ "$FAILURES" -gt 0 ]; then
  log "$FAILURES failure(s)"
  exit 1
fi
log "done"
