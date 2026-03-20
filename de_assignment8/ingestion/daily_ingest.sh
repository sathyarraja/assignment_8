#!/usr/bin/env bash
# =============================================================================
# ingestion/daily_ingest.sh
# Q19: Daily 2AM cron ingestion job
# Q22: Conditional scheduling — skip on holidays
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

RUN_ID="daily_ingest_$(date +%Y%m%d)"
TODAY=$(date +%Y-%m-%d)
HOLIDAY_FILE="${HOLIDAY_FILE:-${SCRIPT_DIR}/../config/holidays.txt}"

trap 'trap_on_failure "Daily Ingestion" $?' EXIT

# =============================================================================
# Q22: HOLIDAY CHECK
# =============================================================================
is_holiday() {
  local today="$1"
  [[ ! -f "$HOLIDAY_FILE" ]] && return 1   # no holiday file → not a holiday

  # holidays.txt format: one date per line — YYYY-MM-DD  # optional comment
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" =~ ^[[:space:]]*# ]] && continue   # skip comments
    [[ -z "${line// /}" ]] && continue             # skip blank lines
    local date_part; date_part=$(echo "$line" | awk '{print $1}')
    [[ "$date_part" == "$today" ]] && return 0     # found — it's a holiday
  done < "$HOLIDAY_FILE"
  return 1
}

main() {
  log_info "Daily ingestion starting" "run_id=$RUN_ID date=$TODAY"

  # ── Holiday gate ──────────────────────────────────────────────────────────
  if is_holiday "$TODAY"; then
    log_info "Today ($TODAY) is a holiday — skipping ingestion" "run_id=$RUN_ID"
    # Still record heartbeat so cron monitor knows we ran (intentionally skipped)
    "${SCRIPT_DIR}/../monitoring/cron_monitor.sh" heartbeat daily_ingestion || true
    exit 0
  fi

  # ── Delegate to main ETL pipeline ────────────────────────────────────────
  log_info "Running ETL pipeline for $TODAY"
  "${SCRIPT_DIR}/../processing/etl_pipeline.sh" pipeline

  # ── Record successful run heartbeat ──────────────────────────────────────
  "${SCRIPT_DIR}/../monitoring/cron_monitor.sh" heartbeat daily_ingestion || true

  log_info "Daily ingestion complete" "run_id=$RUN_ID"
  trap - EXIT
}

main "$@"
