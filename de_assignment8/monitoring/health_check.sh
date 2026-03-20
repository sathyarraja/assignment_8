#!/usr/bin/env bash
# =============================================================================
# monitoring/health_check.sh — Q12: API health check, restart on failure, alert
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

# ── Configurable targets ──────────────────────────────────────────────────────
declare -A SERVICES=(
  ["etl-api"]="${API_BASE_URL:-http://localhost:8080}/health"
  ["spark-master"]="${SPARK_MASTER_URL:-http://localhost:8080}"
  ["postgres"]="${DB_HOST:-localhost}:${DB_PORT:-5432}"
)

SERVICE_NAME="${1:-etl-api}"
CHECK_INTERVAL="${2:-60}"          # seconds between checks
MAX_FAILURES="${3:-3}"             # consecutive failures before restart
HTTP_TIMEOUT=10

# ── State tracking ────────────────────────────────────────────────────────────
CONSECUTIVE_FAILURES=0
STATE_FILE="/tmp/health_${SERVICE_NAME}.state"

# ─────────────────────────────────────────────────────────────────────────────
check_http_endpoint() {
  local url="$1"
  local http_code
  http_code=$(curl -sf -o /dev/null -w "%{http_code}" \
    --max-time "$HTTP_TIMEOUT" --connect-timeout 5 "$url" 2>/dev/null)
  local rc=$?

  if [[ $rc -eq 0 && ("$http_code" == "200" || "$http_code" == "204") ]]; then
    return 0
  else
    log_warn "HTTP check failed" "url=$url http_code=$http_code curl_rc=$rc"
    return 1
  fi
}

check_tcp_port() {
  local host="${1%%:*}"
  local port="${1##*:}"
  if timeout 5 bash -c ">/dev/tcp/$host/$port" 2>/dev/null; then
    return 0
  else
    log_warn "TCP check failed" "host=$host port=$port"
    return 1
  fi
}

is_healthy() {
  local svc="$1"
  local endpoint="${SERVICES[$svc]:-}"

  if [[ -z "$endpoint" ]]; then
    log_warn "Unknown service: $svc"; return 1
  fi

  if [[ "$endpoint" =~ ^https?:// ]]; then
    check_http_endpoint "$endpoint"
  else
    check_tcp_port "$endpoint"
  fi
}

restart_service() {
  local svc="$1"
  log_warn "Attempting to restart service: $svc"

  # ── Try systemd ────────────────────────────────────────────────────────────
  if command -v systemctl &>/dev/null && systemctl list-units --type=service | grep -q "$svc"; then
    log_info "Restarting via systemctl" "service=$svc"
    systemctl restart "$svc" && {
      log_info "systemctl restart succeeded" "service=$svc"
      return 0
    }
  fi

  # ── Try service command ───────────────────────────────────────────────────
  if command -v service &>/dev/null; then
    service "$svc" restart && {
      log_info "service restart succeeded" "service=$svc"
      return 0
    }
  fi

  # ── Try a registered restart script ───────────────────────────────────────
  local restart_script="/opt/etl/scripts/restart_${svc}.sh"
  if [[ -x "$restart_script" ]]; then
    "$restart_script" && {
      log_info "Custom restart script succeeded" "script=$restart_script"
      return 0
    }
  fi

  log_error "Could not restart service — no valid restart method found" "service=$svc"
  return 1
}

send_health_alert() {
  local svc="$1"
  local status="$2"
  local details="$3"
  send_email_alert \
    "[HEALTH] Service ${status}: ${svc}" \
    "Service : $svc
Status  : $status
Details : $details
Time    : $(date '+%Y-%m-%d %H:%M:%S')
Host    : $(hostname -f)"
}

# ─────────────────────────────────────────────────────────────────────────────
run_check() {
  local svc="$1"
  log_info "Health check" "service=$svc"

  if is_healthy "$svc"; then
    log_info "Service is healthy" "service=$svc"
    CONSECUTIVE_FAILURES=0
    echo "0" > "$STATE_FILE"
  else
    CONSECUTIVE_FAILURES=$(( CONSECUTIVE_FAILURES + 1 ))
    echo "$CONSECUTIVE_FAILURES" > "$STATE_FILE"
    log_warn "Health check failed" "service=$svc failures=$CONSECUTIVE_FAILURES"

    if (( CONSECUTIVE_FAILURES >= MAX_FAILURES )); then
      log_error "Service down after $CONSECUTIVE_FAILURES consecutive failures" "service=$svc"
      send_health_alert "$svc" "DOWN" "$CONSECUTIVE_FAILURES consecutive failures"

      if restart_service "$svc"; then
        sleep 15  # wait for service to come up
        if is_healthy "$svc"; then
          log_info "Service recovered after restart" "service=$svc"
          send_health_alert "$svc" "RECOVERED" "Restarted and healthy"
          CONSECUTIVE_FAILURES=0
          echo "0" > "$STATE_FILE"
        else
          log_error "Service still down after restart" "service=$svc"
          send_health_alert "$svc" "CRITICAL" "Restart failed — manual intervention required"
        fi
      fi
    fi
  fi
}

# ── Continuous monitoring loop ────────────────────────────────────────────────
main() {
  log_info "Starting health monitor" "service=$SERVICE_NAME interval=${CHECK_INTERVAL}s"
  [[ -f "$STATE_FILE" ]] && CONSECUTIVE_FAILURES=$(cat "$STATE_FILE")

  while true; do
    run_check "$SERVICE_NAME"
    sleep "$CHECK_INTERVAL"
  done
}

# ── One-shot mode (for cron) ──────────────────────────────────────────────────
case "${1:-}" in
  --once)
    SERVICE_NAME="${2:-etl-api}"
    [[ -f "$STATE_FILE" ]] && CONSECUTIVE_FAILURES=$(cat "$STATE_FILE")
    run_check "$SERVICE_NAME"
    ;;
  --all)
    for svc in "${!SERVICES[@]}"; do
      [[ -f "/tmp/health_${svc}.state" ]] && \
        CONSECUTIVE_FAILURES=$(cat "/tmp/health_${svc}.state") || CONSECUTIVE_FAILURES=0
      run_check "$svc"
    done
    ;;
  *)
    main
    ;;
esac
