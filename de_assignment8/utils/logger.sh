#!/usr/bin/env bash
# =============================================================================
# utils/logger.sh — Q11: Logging with timestamp, levels, file rotation
# Source this file in other scripts: source "$(dirname "$0")/../utils/logger.sh"
# =============================================================================

# ── Configuration (override via environment or .env) ──────────────────────────
LOG_DIR="${LOG_DIR:-/var/log/de_platform}"
LOG_FILE="${LOG_FILE:-${LOG_DIR}/pipeline.log}"
LOG_MAX_SIZE_MB="${LOG_MAX_SIZE_MB:-50}"      # rotate when file exceeds 50 MB
LOG_KEEP_DAYS="${LOG_KEEP_DAYS:-7}"           # keep rotated logs for 7 days
LOG_LEVEL="${LOG_LEVEL:-INFO}"               # DEBUG < INFO < WARN < ERROR

# Numeric levels for comparison
declare -A _LOG_LEVELS=([DEBUG]=0 [INFO]=1 [WARN]=2 [ERROR]=3)

# ANSI colours (disabled when not a terminal)
if [[ -t 2 ]]; then
  _CLR_RESET='\033[0m'
  _CLR_DEBUG='\033[0;36m'    # cyan
  _CLR_INFO='\033[0;32m'     # green
  _CLR_WARN='\033[0;33m'     # yellow
  _CLR_ERROR='\033[0;31m'    # red
fi

# ── Internal: initialise log directory ────────────────────────────────────────
_init_log_dir() {
  mkdir -p "$LOG_DIR" || { echo "FATAL: cannot create $LOG_DIR" >&2; exit 1; }
}

# ── Internal: rotate log if it exceeds LOG_MAX_SIZE_MB ───────────────────────
_rotate_if_needed() {
  [[ ! -f "$LOG_FILE" ]] && return
  local size_mb
  size_mb=$(du -m "$LOG_FILE" | cut -f1)
  if (( size_mb >= LOG_MAX_SIZE_MB )); then
    local ts; ts=$(date '+%Y%m%d_%H%M%S')
    mv "$LOG_FILE" "${LOG_FILE%.log}_${ts}.log"
    gzip -9 "${LOG_FILE%.log}_${ts}.log" &
    # Remove rotated logs older than LOG_KEEP_DAYS
    find "$LOG_DIR" -name "*.log.gz" -mtime +"$LOG_KEEP_DAYS" -delete
  fi
}

# ── Public: log MESSAGE at LEVEL ──────────────────────────────────────────────
# Usage: log INFO "Loaded 42 rows"
#        log ERROR "Connection refused" "retry_count=3"
log() {
  local level="${1:-INFO}"
  local message="$2"
  shift 2
  local extras="$*"           # optional key=value context pairs

  # Level filtering
  local lvl_num="${_LOG_LEVELS[$level]:-1}"
  local cfg_num="${_LOG_LEVELS[$LOG_LEVEL]:-1}"
  (( lvl_num < cfg_num )) && return 0

  _init_log_dir
  _rotate_if_needed

  local ts; ts=$(date '+%Y-%m-%d %H:%M:%S')
  local script; script=$(basename "${BASH_SOURCE[1]:-$0}")
  local lineno="${BASH_LINENO[0]:-?}"

  local entry="${ts} | ${level} | ${script}:${lineno} | ${message}"
  [[ -n "$extras" ]] && entry+=" | ${extras}"

  # Write to file
  echo "$entry" >> "$LOG_FILE"

  # Echo to stderr with colour
  local clr_var="_CLR_${level}"
  printf "%b%s%b\n" "${!clr_var:-}" "$entry" "${_CLR_RESET:-}" >&2
}

# ── Convenience wrappers ──────────────────────────────────────────────────────
log_debug() { log DEBUG "$@"; }
log_info()  { log INFO  "$@"; }
log_warn()  { log WARN  "$@"; }
log_error() { log ERROR "$@"; }

# ── Log a command and its exit code ───────────────────────────────────────────
log_cmd() {
  local description="$1"; shift
  log_info "Running: $description" "cmd=$*"
  if "$@"; then
    log_info "Success: $description"
    return 0
  else
    local rc=$?
    log_error "Failed:  $description" "exit_code=$rc"
    return $rc
  fi
}

# ── Log the start/end of a pipeline step ─────────────────────────────────────
STEP_START_TS=""
step_start() {
  STEP_START_TS=$(date +%s)
  log_info "STEP START ▶ $1"
}
step_end() {
  local status="${1:-OK}"
  local elapsed=$(( $(date +%s) - STEP_START_TS ))
  log_info "STEP END   ◀ $2  status=${status}  duration=${elapsed}s"
}

# ── Demo / self-test ──────────────────────────────────────────────────────────
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  LOG_DIR="/tmp/de_logs" LOG_FILE="/tmp/de_logs/test.log" LOG_LEVEL="DEBUG"
  log_debug "Debug message — only visible when LOG_LEVEL=DEBUG"
  log_info  "Informational message" "rows=1000"
  log_warn  "Warning: slow query" "duration_ms=4500"
  log_error "Connection timeout" "host=db.prod retry=3"
  step_start "Load customers"
  sleep 1
  step_end "OK" "Load customers"
  echo ""
  echo "Log file: /tmp/de_logs/test.log"
  cat /tmp/de_logs/test.log
fi
