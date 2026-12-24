#!/bin/sh
# Nightly database maintenance, at 02:00 UTC like the Azure and AWS deployments.
# "maintenance.sh" waits for each run; "maintenance.sh run" runs once now.
# The database connection comes from the PG* environment variables.
set -u

RUN_AT=7200 # seconds after midnight UTC

log() { echo "$(date -u '+%Y-%m-%dT%H:%M:%SZ') maintenance: $*"; }

sql() { psql -X -q -At -v ON_ERROR_STOP=1 -v days="$EVENT_RETENTION_DAYS"; }

run() {
  if [ "$MAINTENANCE_ENABLED" != true ]; then
    log "disabled (MAINTENANCE_ENABLED=$MAINTENANCE_ENABLED), nothing to do"
    return 0
  fi
  # Zero would delete every event.
  case "$EVENT_RETENTION_DAYS" in
    '' | 0* | *[!0-9]*)
      log "FAILED: EVENT_RETENTION_DAYS must be a whole number of days, 1 or more, not '$EVENT_RETENTION_DAYS'"
      return 1
      ;;
  esac
  log "run started, keeping $EVENT_RETENTION_DAYS days of events"
  if ! deleted=$(sql <<'SQL'
WITH gone AS (
  DELETE FROM events WHERE created_at < now() - make_interval(days => :days) RETURNING 1
)
SELECT count(*) FROM gone;
SQL
  ); then
    log "FAILED: could not delete old events"
    return 1
  fi
  log "deleted $deleted events"
  if [ "$deleted" -gt 1000 ]; then
    if ! echo 'VACUUM ANALYZE;' | sql; then
      log "FAILED: VACUUM ANALYZE"
      return 1
    fi
    log "vacuumed the database"
  fi
  log "run finished"
}

if [ "${1:-}" = run ]; then
  run
  exit
fi

trap 'exit 0' TERM INT

if [ "$MAINTENANCE_ENABLED" = true ]; then
  log "scheduled daily at 02:00 UTC, keeping $EVENT_RETENTION_DAYS days of events"
else
  log "disabled (MAINTENANCE_ENABLED=$MAINTENANCE_ENABLED), no runs will be made"
fi

while :; do
  wait_for=$(((RUN_AT - $(date +%s) % 86400 + 86400) % 86400))
  [ "$wait_for" -gt 0 ] || wait_for=86400
  sleep "$wait_for" &
  wait $!
  run || log "will try again at the next scheduled run"
done
