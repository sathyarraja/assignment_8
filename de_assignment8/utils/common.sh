#!/usr/bin/env bash
# =============================================================================
# utils/common.sh — Shared utilities: retry, email, config loading
# Q14: Retry with exponential backoff | Q16: Email notification | Q18: .env config
# Source in other scripts: source "$(dirname "$0")/../utils/common.sh"
# =============================================================================

# ── Guard against double-sourcing ─────────────────────────────────────────────
[[ -n "${_COMMON_SOURCED:-}" ]] && return 0
_COMMON_SOURCED=1

# Bring in logger if not already loaded
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=utils/logger.sh
source "${SCRIPT_DIR}/logger.sh" 2>/dev/null || true

# =============================================================================
# Q18: CONFIG MANAGEMENT — load variables from .env file
# =============================================================================
# Usage: load_config /opt/etl/config/prod.env
load_config() {
  local env_file="${1:-${SCRIPT_DIR}/../config/.env}"

  if [[ ! -f "$env_file" ]]; then
    log_warn "Config file not found: $env_file — using defaults"
    return 1
  fi

  log_info "Loading config from: $env_file"

  # Read each non-comment, non-empty line; export the variable
  while IFS= read -r line || [[ -n "$line" ]]; do
    # Skip comments and blank lines
    [[ "$line" =~ ^[[:space:]]*# ]] && continue
    [[ -z "${line// /}" ]] && continue

    # Strip leading/trailing whitespace
    line="${line#"${line%%[! ]*}"}"

    # Validate KEY=VALUE format (keys must be valid shell identifiers)
    if [[ "$line" =~ ^([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      local key="${BASH_REMATCH[1]}"
      local val="${BASH_REMATCH[2]}"
      # Remove surrounding quotes from value if present
      val="${val%\"}"
      val="${val#\"}"
      val="${val%\'}"
      val="${val#\'}"
      export "$key=$val"
      log_debug "Config loaded: $key=***"   # don't log secrets in plain text
    fi
  done < "$env_file"

  log_info "Config loaded successfully"
}

# =============================================================================
# Q14: RETRY LOGIC — exponential backoff (1s, 2s, 4s, 8s, …)
# =============================================================================
# Usage: retry 4 my_function arg1 arg2
#        retry 5 curl -sf https://api.example.com/health
retry() {
  local max_attempts="${1:-4}"
  shift
  local cmd=("$@")
  local attempt=1
  local delay=1

  while (( attempt <= max_attempts )); do
    log_info "Attempt ${attempt}/${max_attempts}: ${cmd[*]}"

    if "${cmd[@]}"; then
      log_info "Command succeeded on attempt $attempt"
      return 0
    fi

    local exit_code=$?
    log_warn "Attempt $attempt failed (exit $exit_code)"

    if (( attempt < max_attempts )); then
      log_info "Retrying in ${delay}s… (exponential backoff)"
      sleep "$delay"
      delay=$(( delay * 2 ))   # 1 → 2 → 4 → 8 → …
    fi

    (( attempt++ ))
  done

  log_error "All $max_attempts attempts failed for: ${cmd[*]}"
  return 1
}

# =============================================================================
# Q16: EMAIL NOTIFICATION — send alert on job failure
# =============================================================================
# Prerequisites: mailutils (sendmail/mail command) or configure SMTP_* vars
# for curl-based sending (no local MTA required).
# Usage: send_email_alert "ETL job failed" "Step 3 error: connection refused"
send_email_alert() {
  local subject="${1:-[ALERT] Pipeline Failure}"
  local body="${2:-No details provided}"
  local recipient="${EMAIL_RECIPIENT:-ops@example.com}"
  local sender="${EMAIL_SENDER:-etl-alerts@example.com}"

  local hostname; hostname=$(hostname -f 2>/dev/null || hostname)
  local timestamp; timestamp=$(date '+%Y-%m-%d %H:%M:%S %Z')

  local full_body
  full_body=$(cat <<EOF
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
 DATA ENGINEERING PIPELINE ALERT
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Time      : $timestamp
Host      : $hostname
Subject   : $subject
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━

$body

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
Log file  : ${LOG_FILE:-/var/log/de_platform/pipeline.log}
Run ID    : ${RUN_ID:-unknown}
━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
EOF
)

  log_info "Sending alert email" "to=$recipient subject=$subject"

  # ── Method 1: local mail command ────────────────────────────────────────────
  if command -v mail &>/dev/null; then
    echo "$full_body" | mail -s "$subject" \
      -a "From: $sender" \
      -a "Content-Type: text/plain; charset=utf-8" \
      "$recipient"
    local rc=$?
    [[ $rc -eq 0 ]] && log_info "Email sent via mail command" && return 0
    log_warn "mail command failed (exit $rc), trying curl..."
  fi

  # ── Method 2: curl + SMTP (no local MTA needed) ──────────────────────────
  if command -v curl &>/dev/null && [[ -n "${SMTP_HOST:-}" ]]; then
    curl --silent --url "smtp://${SMTP_HOST}:${SMTP_PORT:-587}" \
      --ssl-reqd \
      --user "${SMTP_USER}:${SMTP_PASS}" \
      --mail-from "$sender" \
      --mail-rcpt "$recipient" \
      -T <(printf "From: %s\r\nTo: %s\r\nSubject: %s\r\n\r\n%s\r\n" \
                  "$sender" "$recipient" "$subject" "$full_body")
    local rc=$?
    [[ $rc -eq 0 ]] && log_info "Email sent via curl+SMTP" && return 0
    log_error "curl SMTP failed (exit $rc)"
  fi

  # ── Method 3: write to a "mail queue" file for external delivery ──────────
  local queue_file="/tmp/email_queue_$(date +%s).txt"
  printf "TO=%s\nSUBJECT=%s\nBODY=%s\n" \
    "$recipient" "$subject" "$full_body" > "$queue_file"
  log_warn "Email could not be sent; queued at $queue_file"
  return 1
}

# Convenience: call on any script EXIT when RUN_STATUS is set to FAILED
trap_on_failure() {
  local job_name="${1:-$(basename "$0")}"
  local exit_code="${2:-$?}"
  if [[ $exit_code -ne 0 ]]; then
    send_email_alert \
      "[FAILURE] ${job_name} exited with code ${exit_code}" \
      "$(tail -20 "${LOG_FILE:-/dev/null}" 2>/dev/null)"
  fi
}

# =============================================================================
# Self-test
# =============================================================================
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo "=== Testing retry() ==="
  retry 3 bash -c 'echo "Simulating failure"; exit 1' || true

  echo ""
  echo "=== Testing send_email_alert() (will queue to /tmp) ==="
  send_email_alert "Test Alert" "This is a test from common.sh self-test."

  echo ""
  echo "=== Testing load_config() ==="
  TMPENV=$(mktemp /tmp/test.XXXXXX.env)
  cat > "$TMPENV" <<'ENVEOF'
# Test config
DB_HOST=db.prod.example.com
DB_PORT=5432
DB_NAME=warehouse
API_KEY="super_secret_key"
ENVEOF
  load_config "$TMPENV"
  echo "DB_HOST=$DB_HOST  DB_PORT=$DB_PORT  DB_NAME=$DB_NAME"
  rm "$TMPENV"
fi
