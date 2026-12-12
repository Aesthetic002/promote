#!/usr/bin/env bash
# Fire the scheduled-post publisher on the LOCAL dev server, the same call
# cron-job.org makes in production. Publishes any post whose status is
# SCHEDULED and whose scheduledAt is in the past (max 5 per run).
#
# Usage:  bash scripts/demo-publish.sh            # uses NEXTAUTH_URL from .env
#         BASE_URL=http://localhost:3000 bash scripts/demo-publish.sh
#
# The cron secret is read from .env and sent as a Bearer header; it is never
# printed. The script refuses to run against anything but localhost.
set -euo pipefail

cd "$(dirname "$0")/.."

read_env() {
  # Last assignment wins; strips surrounding quotes and a trailing CR.
  grep -E "^[[:space:]]*(export[[:space:]]+)?$1=" .env | tail -n 1 \
    | sed -E "s/^[^=]*=//; s/\r$//; s/^\"(.*)\"$/\1/; s/^'(.*)'$/\1/"
}

[ -f .env ] || { echo "error: .env not found" >&2; exit 1; }

CRON_SECRET="$(read_env CRON_SECRET || true)"
[ -n "$CRON_SECRET" ] || { echo "error: CRON_SECRET is not set in .env" >&2; exit 1; }

BASE_URL="${BASE_URL:-$(read_env NEXTAUTH_URL || true)}"
BASE_URL="${BASE_URL:-http://localhost:3000}"
BASE_URL="${BASE_URL%/}"

case "$BASE_URL" in
  http://localhost:*|http://127.0.0.1:*) ;;
  *) echo "error: refusing to call non-local URL: $BASE_URL" >&2; exit 1 ;;
esac

echo "→ Publishing due scheduled posts via $BASE_URL/api/cron/publish ..."
curl -sS --fail-with-body --max-time 300 \
  -H "Authorization: Bearer ${CRON_SECRET}" \
  "$BASE_URL/api/cron/publish"
echo
