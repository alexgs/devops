#!/usr/bin/env bash
set -euo pipefail

# Snapshot the whole block storage volume mounted at /mnt/blockstore.
#
# Usage:
#   blockstore-snapshot.sh            # daily snapshot, named blockstore-<timestamp>;
#                                     # deleted by the prune after 7 days
#   blockstore-snapshot.sh <prefix>   # manual snapshot, named <prefix>-<timestamp>;
#                                     # the prune never deletes it
#
# Cron runs the first form via `task cron:blockstore-snapshot`. The
# second is `task blockstore:snapshot NAME=<prefix>`, e.g. before a
# risky change: NAME=pre-restructure-phase3.
#
# Requires (loaded by Task's dotenv directive from enceladus/.env):
#   - DIGITALOCEAN_ACCESS_TOKEN  (scoped: volume:rw, snapshot:rw)
#   - BLOCKSTORE_VOLUME_ID       (UUID from `doctl compute volume list`)

: "${BLOCKSTORE_VOLUME_ID:?BLOCKSTORE_VOLUME_ID is not set; see enceladus/.env.example}"

PREFIX="${1:-blockstore}"

if [ "$#" -gt 0 ]; then
  # A manual snapshot must not look like one the prune deletes.
  case "$PREFIX" in
    blockstore | westwood-db)
      echo "error: '$PREFIX' snapshots are deleted by the prune after 7 days;" >&2
      echo "       pick another name, or run 'task cron:blockstore-snapshot' for a daily one" >&2
      exit 1
      ;;
  esac
  if ! [[ "$PREFIX" =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
    echo "error: snapshot prefix may contain only lowercase letters, digits and hyphens" >&2
    exit 1
  fi
fi

NAME="${PREFIX}-$(date -u +%Y%m%d-%H%M%S)"
echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) creating snapshot $NAME"
doctl compute volume snapshot "$BLOCKSTORE_VOLUME_ID" --snapshot-name "$NAME"
