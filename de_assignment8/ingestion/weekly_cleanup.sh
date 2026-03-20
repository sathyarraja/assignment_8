#!/usr/bin/env bash
# =============================================================================
# ingestion/weekly_cleanup.sh — Q21: Weekly cleanup (Sunday midnight)
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

ARCHIVE_DIR="${ARCHIVE_DIR:-/data/archive}"
RAW_DIR="${DATA_RAW_DIR:-/data/raw}"
STAGING_DIR="${DATA_STAGING_DIR:-/data/staging}"
RAW_RETENTION_DAYS=30
STAGING_RETENTION_DAYS=7
ARCHIVE_RETENTION_DAYS=90

trap 'trap_on_failure "Weekly Cleanup" $?' EXIT

main() {
  log_info "Weekly cleanup starting" "date=$(date '+%Y-%m-%d')"

  # 1. Archive raw files >30 days
  step_start "Archive old raw files"
  local archived=0
  while IFS= read -r file; do
    local dest="${ARCHIVE_DIR}/raw/$(date +%Y%m)"
    mkdir -p "$dest"
    gzip -9 "$file" && mv "${file}.gz" "$dest/"
    (( archived++ ))
  done < <(find "$RAW_DIR" -type f -mtime +"$RAW_RETENTION_DAYS" 2>/dev/null)
  log_info "Archived raw files" "count=$archived"
  step_end "OK" "Archive old raw files"

  # 2. Delete stale staging files
  step_start "Cleanup staging"
  local deleted
  deleted=$(find "$STAGING_DIR" -type f -mtime +"$STAGING_RETENTION_DAYS" -print -delete | wc -l)
  log_info "Deleted staging files" "count=$deleted"
  step_end "OK" "Cleanup staging"

  # 3. Prune very old archives
  step_start "Prune old archives"
  local pruned
  pruned=$(find "$ARCHIVE_DIR" -type f -name "*.gz" \
    -mtime +"$ARCHIVE_RETENTION_DAYS" -print -delete | wc -l)
  log_info "Pruned archive files" "count=$pruned"
  step_end "OK" "Prune old archives"

  # 4. Clean up temp files
  step_start "Remove temp files"
  find /tmp -name "de_platform_*" -mtime +1 -delete 2>/dev/null || true
  find /tmp -name "*.csv" -mtime +1 -delete 2>/dev/null || true
  step_end "OK" "Remove temp files"

  # 5. Report disk savings
  local free_space; free_space=$(df -h "${RAW_DIR}" | awk 'NR==2{print $4}')
  log_info "Weekly cleanup complete" \
    "archived=$archived deleted=$deleted pruned=$pruned free_space=$free_space"

  "${SCRIPT_DIR}/../monitoring/cron_monitor.sh" heartbeat weekly_cleanup
  trap - EXIT
}

main "$@"
