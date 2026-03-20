#!/usr/bin/env bash
# =============================================================================
# monitoring/process_manager.sh
# Q25: Start/stop/restart Spark job with PID tracking
# Q26: nohup background job with log redirect
# Q27: Find and kill processes running >2 hours (SIGTERM then SIGKILL)
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

PID_DIR="/var/run/de_platform"
LOG_DIR="${LOG_DIR:-/var/log/de_platform}"
SPARK_HOME="${SPARK_HOME:-/opt/spark}"
SPARK_SUBMIT="${SPARK_HOME}/bin/spark-submit"
MAX_AGE_HOURS="${PROCESS_MAX_AGE_HOURS:-2}"

mkdir -p "$PID_DIR" "$LOG_DIR"

# =============================================================================
# Q25: START / STOP / RESTART / STATUS  —  Spark job
# =============================================================================
spark_start() {
  local job_name="${1:?Usage: spark_start <job_name> <jar_or_script>}"
  local job_jar="${2:?}"
  local pid_file="${PID_DIR}/${job_name}.pid"
  local job_log="${LOG_DIR}/${job_name}.log"

  if [[ -f "$pid_file" ]]; then
    local existing_pid; existing_pid=$(cat "$pid_file")
    if kill -0 "$existing_pid" 2>/dev/null; then
      log_warn "Job already running" "job=$job_name pid=$existing_pid"
      return 1
    fi
    rm -f "$pid_file"
  fi

  log_info "Starting Spark job" "job=$job_name jar=$job_jar"

  nohup "$SPARK_SUBMIT" \
    --master "${SPARK_MASTER:-local[*]}" \
    --driver-memory "${SPARK_DRIVER_MEMORY:-2g}" \
    --executor-memory "${SPARK_EXECUTOR_MEMORY:-4g}" \
    --name "$job_name" \
    "$job_jar" \
    >> "$job_log" 2>&1 &

  local pid=$!
  echo "$pid" > "$pid_file"
  log_info "Spark job started" "job=$job_name pid=$pid log=$job_log"
}

spark_stop() {
  local job_name="${1:?}"
  local pid_file="${PID_DIR}/${job_name}.pid"

  if [[ ! -f "$pid_file" ]]; then
    log_warn "No PID file found" "job=$job_name pid_file=$pid_file"
    return 1
  fi

  local pid; pid=$(cat "$pid_file")
  if ! kill -0 "$pid" 2>/dev/null; then
    log_warn "Process not running" "job=$job_name pid=$pid"
    rm -f "$pid_file"; return 1
  fi

  log_info "Sending SIGTERM" "job=$job_name pid=$pid"
  kill -TERM "$pid"

  # Wait up to 30s for graceful shutdown
  local waited=0
  while kill -0 "$pid" 2>/dev/null && (( waited < 30 )); do
    sleep 1; (( waited++ ))
  done

  if kill -0 "$pid" 2>/dev/null; then
    log_warn "Graceful stop timed out — sending SIGKILL" "pid=$pid"
    kill -KILL "$pid"
  fi

  rm -f "$pid_file"
  log_info "Spark job stopped" "job=$job_name pid=$pid"
}

spark_restart() {
  local job_name="${1:?}"
  local job_jar="${2:?}"
  spark_stop "$job_name" || true
  sleep 3
  spark_start "$job_name" "$job_jar"
}

spark_status() {
  local job_name="${1:?}"
  local pid_file="${PID_DIR}/${job_name}.pid"

  if [[ ! -f "$pid_file" ]]; then
    echo "Status: STOPPED (no PID file)"
    return 1
  fi

  local pid; pid=$(cat "$pid_file")
  if kill -0 "$pid" 2>/dev/null; then
    local runtime
    runtime=$(ps -o etime= -p "$pid" 2>/dev/null | tr -d ' ')
    local mem
    mem=$(ps -o %mem= -p "$pid" 2>/dev/null | tr -d ' ')
    echo "Status: RUNNING | PID: $pid | Runtime: $runtime | MEM: ${mem}%"
  else
    echo "Status: DEAD (stale PID $pid)"
    rm -f "$pid_file"; return 1
  fi
}

# =============================================================================
# Q26: BACKGROUND JOB with nohup
# =============================================================================
run_background() {
  local script="${1:?Usage: run_background <script> [args...]}"
  shift
  local job_name; job_name="$(basename "${script%.sh}")"
  local job_log="${LOG_DIR}/${job_name}_$(date +%Y%m%d_%H%M%S).log"
  local pid_file="${PID_DIR}/${job_name}.pid"

  log_info "Launching background job" "script=$script log=$job_log"

  nohup bash "$script" "$@" >> "$job_log" 2>&1 &
  local pid=$!
  echo "$pid" > "$pid_file"

  disown "$pid"    # detach from shell job table

  log_info "Background job running" "pid=$pid log=$job_log"
  echo "PID: $pid"
  echo "Log: $job_log"
  echo "Monitor with: tail -f $job_log"
  echo "Stop with:    kill $pid"
}

# =============================================================================
# Q27: FIND AND KILL PROCESSES RUNNING LONGER THAN $MAX_AGE_HOURS HOURS
# =============================================================================
kill_hanging_processes() {
  local age_hours="${1:-$MAX_AGE_HOURS}"
  local pattern="${2:-}"           # optional: only kill processes matching name
  local dry_run="${3:-false}"

  log_info "Scanning for processes older than ${age_hours}h" "pattern=${pattern:-any}"

  local age_seconds=$(( age_hours * 3600 ))
  local now; now=$(date +%s)
  local killed=0

  while IFS= read -r line; do
    local pid elapsed_str user cmd
    pid=$(echo "$line" | awk '{print $1}')
    elapsed_str=$(echo "$line" | awk '{print $2}')
    user=$(echo "$line" | awk '{print $3}')
    cmd=$(echo "$line" | awk '{$1=$2=$3=""; print $0}' | sed 's/^ *//')

    # Parse elapsed time format: [[DD-]HH:]MM:SS
    local elapsed_seconds
    elapsed_seconds=$(awk -v e="$elapsed_str" '
      BEGIN {
        n = split(e, a, "[-:]")
        if (n == 4) s = a[1]*86400 + a[2]*3600 + a[3]*60 + a[4]
        else if (n == 3) s = a[1]*3600 + a[2]*60 + a[3]
        else if (n == 2) s = a[1]*60 + a[2]
        else s = a[1]
        print s
      }')

    if (( elapsed_seconds < age_seconds )); then continue; fi
    if [[ -n "$pattern" && "$cmd" != *"$pattern"* ]]; then continue; fi
    # Never kill system processes (PID 1 or processes owned by root)
    [[ "$pid" -le 1 ]] && continue
    [[ "$user" == "root" ]] && { log_warn "Skipping root process" "pid=$pid cmd=$cmd"; continue; }

    local elapsed_h=$(( elapsed_seconds / 3600 ))
    local elapsed_m=$(( (elapsed_seconds % 3600) / 60 ))

    log_warn "Found hanging process" \
      "pid=$pid user=$user elapsed=${elapsed_h}h${elapsed_m}m cmd=${cmd:0:60}"

    if [[ "$dry_run" == "true" ]]; then
      echo "[DRY-RUN] Would kill PID $pid (${elapsed_h}h${elapsed_m}m): $cmd"
      continue
    fi

    # Step 1: SIGTERM — graceful shutdown
    log_info "Sending SIGTERM" "pid=$pid"
    kill -TERM "$pid" 2>/dev/null || continue

    # Wait up to 30s
    local wait=0
    while kill -0 "$pid" 2>/dev/null && (( wait < 30 )); do
      sleep 1; (( wait++ ))
    done

    # Step 2: SIGKILL if still alive
    if kill -0 "$pid" 2>/dev/null; then
      log_warn "SIGTERM ignored — sending SIGKILL" "pid=$pid"
      kill -KILL "$pid" 2>/dev/null || true
    fi

    log_info "Process killed" "pid=$pid cmd=${cmd:0:60}"
    (( killed++ ))

  done < <(ps -eo pid,etime,user,args --no-headers 2>/dev/null | grep -v 'ps -eo')

  log_info "Hanging process cleanup complete" "killed=$killed"
}

# ── Entry point ───────────────────────────────────────────────────────────────
case "${1:-help}" in
  start)    spark_start   "${2:?}" "${3:?}" ;;
  stop)     spark_stop    "${2:?}" ;;
  restart)  spark_restart "${2:?}" "${3:?}" ;;
  status)   spark_status  "${2:?}" ;;
  bg)       run_background "${2:?}" "${@:3}" ;;
  kill-old) kill_hanging_processes "${2:-$MAX_AGE_HOURS}" "${3:-}" "${4:-false}" ;;
  kill-dry) kill_hanging_processes "${2:-$MAX_AGE_HOURS}" "${3:-}" "true" ;;
  *)
    cat <<USAGE
Usage: $0 <command> [args]

  start   <job_name> <jar>       Start Spark job
  stop    <job_name>             Stop Spark job (SIGTERM → SIGKILL)
  restart <job_name> <jar>       Restart Spark job
  status  <job_name>             Show job status and PID
  bg      <script> [args...]     Run script in background (nohup)
  kill-old [hours] [pattern]     Kill processes older than N hours
  kill-dry [hours] [pattern]     Dry-run: show what would be killed
USAGE
    ;;
esac
