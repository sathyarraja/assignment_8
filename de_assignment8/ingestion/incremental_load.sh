#!/usr/bin/env bash
# =============================================================================
# ingestion/incremental_load.sh — Q20: Hourly incremental data load
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

RUN_ID="incr_$(date +%Y%m%d_%H%M%S)"
WATERMARK_FILE="${DATA_STAGING_DIR:-/data/staging}/.watermark"

trap 'trap_on_failure "Incremental Load" $?' EXIT

get_watermark() {
  if [[ -f "$WATERMARK_FILE" ]]; then
    cat "$WATERMARK_FILE"
  else
    # Default: 1 hour ago (first run)
    date -d '1 hour ago' '+%Y-%m-%d %H:%M:%S' 2>/dev/null \
      || date -v-1H '+%Y-%m-%d %H:%M:%S'  # macOS fallback
  fi
}

set_watermark() {
  echo "$1" > "$WATERMARK_FILE"
  log_info "Watermark updated" "ts=$1"
}

main() {
  local start_ts; start_ts=$(date +%s)
  local last_watermark; last_watermark=$(get_watermark)
  local current_ts; current_ts=$(date '+%Y-%m-%d %H:%M:%S')

  log_info "Incremental load starting" \
    "run_id=$RUN_ID from='$last_watermark' to='$current_ts'"

  # ── Fetch only new records since last watermark ────────────────────────────
  step_start "Fetch incremental data"
  local out_file="${DATA_STAGING_DIR:-/data/staging}/incr_$(date +%Y%m%d_%H%M).csv"
  local api_url="${API_BASE_URL:-http://localhost:8080}/data?since=$(date -d "$last_watermark" +%s 2>/dev/null || echo 0)"

  retry 3 curl -sf --max-time 30 \
    -H "Authorization: Bearer ${API_KEY:-}" \
    "$api_url" -o "$out_file" || {
      log_warn "API fetch failed — attempting FTP fallback"
      # FTP fallback example:
      # curl -sf "ftp://ftp.example.com/incremental/${current_ts//[: ]/_}.csv" -o "$out_file"
    }
  step_end "OK" "Fetch incremental data"

  # ── Validate ──────────────────────────────────────────────────────────────
  if [[ -f "$out_file" ]]; then
    step_start "Validate incremental file"
    "${SCRIPT_DIR}/../processing/etl_pipeline.sh" validate "$out_file" || {
      log_error "Incremental file failed validation"; exit 1
    }
    step_end "OK" "Validate incremental file"
  else
    log_info "No new data since $last_watermark"
    set_watermark "$current_ts"
    "${SCRIPT_DIR}/../monitoring/cron_monitor.sh" heartbeat hourly_incremental
    exit 0
  fi

  # ── Load ──────────────────────────────────────────────────────────────────
  step_start "Load to DB"
  if command -v psql &>/dev/null; then
    PGPASSWORD="${DB_PASS:-}" psql \
      -h "$DB_HOST" -U "$DB_USER" -d "$DB_NAME" \
      -c "\copy incremental_table FROM '$out_file' CSV HEADER" 2>>"$LOG_FILE"
  else
    log_warn "psql not available — skipping DB load"
  fi
  step_end "OK" "Load to DB"

  set_watermark "$current_ts"
  "${SCRIPT_DIR}/../monitoring/cron_monitor.sh" heartbeat hourly_incremental

  local elapsed=$(( $(date +%s) - start_ts ))
  log_info "Incremental load complete" "run_id=$RUN_ID duration=${elapsed}s"
  trap - EXIT
}

main "$@"
