#!/usr/bin/env bash
# =============================================================================
# monitoring/cron_monitor.sh
# Q23: Check if cron job ran successfully — alert if missed or failed
# Q24: Log rotation — keep last 7 days, compress old logs
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

LOG_DIR="${LOG_DIR:-/var/log/de_platform}"
KEEP_DAYS="${LOG_KEEP_DAYS:-7}"

# =============================================================================
# Q23: CRON JOB MONITOR
# Each monitored job writes a heartbeat: echo "$(date +%s)" > /tmp/hb_<job>.ts
# This script checks that the heartbeat is recent enough.
# =============================================================================

declare -A CRON_JOBS=(
  # job_name → max_age_seconds (how long ago we expect it to have run)
  ["daily_ingestion"]="86400"      # daily — alert if >24h old
  ["hourly_incremental"]="3600"    # hourly
  ["weekly_cleanup"]="604800"      # weekly
)

HEARTBEAT_DIR="/tmp/cron_heartbeats"
mkdir -p "$HEARTBEAT_DIR"

# Call this at the END of each cron job to record a successful run
record_heartbeat() {
  local job_name="${1:?}"
  local hb_file="${HEARTBEAT_DIR}/hb_${job_name}.ts"
  date +%s > "$hb_file"
  log_info "Heartbeat recorded" "job=$job_name ts=$(date '+%Y-%m-%d %H:%M:%S')"
}

# Called by this monitor script
check_cron_job() {
  local job_name="$1"
  local max_age_seconds="$2"
  local hb_file="${HEARTBEAT_DIR}/hb_${job_name}.ts"

  if [[ ! -f "$hb_file" ]]; then
    log_error "No heartbeat found — job may never have run" "job=$job_name"
    send_email_alert \
      "[CRON ALERT] Job ${job_name}: No heartbeat on record" \
      "Job '$job_name' has no recorded heartbeat. It may never have run."
    return 1
  fi

  local last_run; last_run=$(cat "$hb_file")
  local now; now=$(date +%s)
  local age=$(( now - last_run ))
  local age_h=$(( age / 3600 ))
  local age_m=$(( (age % 3600) / 60 ))

  if (( age > max_age_seconds )); then
    log_error "Cron job overdue" \
      "job=$job_name last_run=$(date -d@"$last_run" '+%Y-%m-%d %H:%M:%S') age=${age_h}h${age_m}m"
    send_email_alert \
      "[CRON ALERT] Job ${job_name} overdue by ${age_h}h${age_m}m" \
      "Job: $job_name
Last run: $(date -d@"$last_run" '+%Y-%m-%d %H:%M:%S')
Age: ${age_h}h ${age_m}m
Max allowed: $(( max_age_seconds / 3600 ))h"
    return 1
  fi

  log_info "Cron job OK" \
    "job=$job_name last_run=$(date -d@"$last_run" '+%Y-%m-%d %H:%M:%S') age=${age_h}h${age_m}m"
  return 0
}

check_all_cron_jobs() {
  log_info "Checking all cron jobs..."
  local failures=0
  for job in "${!CRON_JOBS[@]}"; do
    check_cron_job "$job" "${CRON_JOBS[$job]}" || (( failures++ ))
  done
  log_info "Cron monitor complete" "failures=$failures total=${#CRON_JOBS[@]}"
  return $failures
}

# =============================================================================
# Q24: LOG ROTATION — keep last 7 days, compress old logs
# =============================================================================
rotate_logs() {
  local log_dir="${1:-$LOG_DIR}"
  local keep_days="${2:-$KEEP_DAYS}"

  log_info "Starting log rotation" "dir=$log_dir keep_days=$keep_days"

  # 1. Compress any uncompressed .log files that are ≥1 day old
  local compressed=0
  while IFS= read -r logfile; do
    gzip -9 "$logfile" && (( compressed++ ))
    log_info "Compressed" "file=$logfile"
  done < <(find "$log_dir" -name "*.log" -not -name "$(date +%Y-%m-%d)*.log" \
             -mtime +0 -type f)

  # 2. Delete compressed logs older than keep_days
  local deleted=0
  while IFS= read -r old_log; do
    rm -f "$old_log" && (( deleted++ ))
    log_info "Deleted old log" "file=$old_log"
  done < <(find "$log_dir" -name "*.log.gz" -mtime +"$keep_days" -type f)

  # 3. Rotate the active pipeline.log if >50 MB (size-based)
  local active_log="${log_dir}/pipeline.log"
  if [[ -f "$active_log" ]]; then
    local size_mb; size_mb=$(du -m "$active_log" | cut -f1)
    if (( size_mb > 50 )); then
      local rotated="${log_dir}/pipeline_$(date +%Y%m%d_%H%M%S).log"
      mv "$active_log" "$rotated"
      gzip -9 "$rotated" &
      touch "$active_log"   # create new empty log
      log_info "Active log rotated due to size" "size=${size_mb}MB new=$rotated"
    fi
  fi

  log_info "Log rotation complete" \
    "compressed=$compressed deleted=$deleted dir=$log_dir"
}

# ── Entry point ───────────────────────────────────────────────────────────────
case "${1:-check}" in
  check)      check_all_cron_jobs ;;
  check-one)  check_cron_job "${2:?}" "${3:?}" ;;
  heartbeat)  record_heartbeat "${2:?}" ;;
  rotate)     rotate_logs "${2:-$LOG_DIR}" "${3:-$KEEP_DAYS}" ;;
  *)
    echo "Usage: $0 {check|check-one <job> <max_age_s>|heartbeat <job>|rotate [dir] [days]}"
    exit 1 ;;
esac
