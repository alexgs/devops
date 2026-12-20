#!/usr/bin/env bash
set -euo pipefail

# Delete daily block storage snapshots older than RETENTION_DAYS.
# Invoked daily by cron via `task cron:blockstore-snapshot-prune`.
#
# Only names made by the daily snapshot job are candidates, matched
# exactly: `blockstore-YYYYMMDD-HHMMSS`, and the older
# `westwood-db-YYYYMMDD-HHMMSS` from before the rename. Every other
# snapshot (manual ones like `pre-restructure-phase3-...`, or anything
# made outside these scripts) is never touched.
#
# Set DRY_RUN=1 to print what would be deleted, and what is kept,
# without deleting anything (`task blockstore:prune-dry-run`).

RETENTION_DAYS=7
CUTOFF_TS=$(date -u -d "${RETENTION_DAYS} days ago" +%s)
DRY_RUN="${DRY_RUN:-0}"
DAILY_NAME='^(blockstore|westwood-db)-[0-9]{8}-[0-9]{6}$'

ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# Read the whole list first, so a doctl failure stops the script
# instead of looking like an empty list.
SNAPSHOTS=$(doctl compute snapshot list \
  --resource volume \
  --format ID,Name,CreatedAt \
  --no-header)

while read -r SNAP_ID NAME CREATED_AT; do
  [ -n "${SNAP_ID:-}" ] || continue

  if ! [[ "$NAME" =~ $DAILY_NAME ]]; then
    if [ "$DRY_RUN" = 1 ]; then echo "keep    $NAME (not a daily snapshot)"; fi
    continue
  fi

  CREATED_TS=$(date -u -d "$CREATED_AT" +%s)
  if [ "$CREATED_TS" -lt "$CUTOFF_TS" ]; then
    if [ "$DRY_RUN" = 1 ]; then
      echo "DELETE  $NAME ($SNAP_ID), created $CREATED_AT"
    else
      echo "$(ts) deleting $NAME ($SNAP_ID), created $CREATED_AT"
      doctl compute snapshot delete "$SNAP_ID" --force
    fi
  else
    if [ "$DRY_RUN" = 1 ]; then echo "keep    $NAME (younger than ${RETENTION_DAYS} days)"; fi
  fi
done <<< "$SNAPSHOTS"

if [ "$DRY_RUN" = 1 ]; then
  echo "(dry run: nothing deleted)"
fi
