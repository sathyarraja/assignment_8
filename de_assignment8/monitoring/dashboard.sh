#!/usr/bin/env bash
# =============================================================================
# monitoring/dashboard.sh — Q29: Monitoring dashboard
# Modes:  --terminal  (default) live terminal UI
#         --html      generate an HTML report file
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

LOG_DIR="${LOG_DIR:-/var/log/de_platform}"
HEARTBEAT_DIR="/tmp/cron_heartbeats"
OUTPUT_HTML="${1:-/tmp/de_dashboard.html}"

# ── ANSI colours ──────────────────────────────────────────────────────────────
R='\033[0;31m' G='\033[0;32m' Y='\033[0;33m' B='\033[0;34m' W='\033[0m' BOLD='\033[1m'

# ─────────────────────────────────────────────────────────────────────────────
# Collect metrics
# ─────────────────────────────────────────────────────────────────────────────
get_job_stats() {
  local log_file="$1"
  local job="$2"
  [[ ! -f "$log_file" ]] && echo "0 0 0 N/A" && return

  local total; total=$(grep -c "STEP START" "$log_file" 2>/dev/null || echo 0)
  local success; success=$(grep -c "pipeline finished\|SUCCEEDED\|completed successfully" "$log_file" 2>/dev/null || echo 0)
  local failure; failure=$(grep -c "FAILED\|Failed\|exit_code=[1-9]" "$log_file" 2>/dev/null || echo 0)

  local last_dur="N/A"
  last_dur=$(grep "duration=" "$log_file" 2>/dev/null | tail -1 | grep -oP 'duration=\K[0-9]+s' || echo "N/A")

  echo "$total $success $failure $last_dur"
}

get_heartbeat_age() {
  local job="$1"
  local hb_file="${HEARTBEAT_DIR}/hb_${job}.ts"
  [[ ! -f "$hb_file" ]] && echo "Never" && return
  local ts; ts=$(cat "$hb_file")
  local age=$(( $(date +%s) - ts ))
  local h=$(( age / 3600 ))
  local m=$(( (age % 3600) / 60 ))
  echo "${h}h${m}m ago"
}

# ─────────────────────────────────────────────────────────────────────────────
# TERMINAL DASHBOARD
# ─────────────────────────────────────────────────────────────────────────────
render_terminal() {
  clear
  local now; now=$(date '+%Y-%m-%d %H:%M:%S')

  printf "${BOLD}${B}╔══════════════════════════════════════════════════════════════╗${W}\n"
  printf "${BOLD}${B}║        DATA ENGINEERING PLATFORM — MONITORING DASHBOARD     ║${W}\n"
  printf "${BOLD}${B}║  Host: %-20s   %s  ║${W}\n" "$(hostname -s)" "$now"
  printf "${BOLD}${B}╚══════════════════════════════════════════════════════════════╝${W}\n\n"

  # ── System metrics ────────────────────────────────────────────────────────
  printf "${BOLD}SYSTEM${W}\n"
  printf "  CPU:    %s\n" "$(top -bn1 | grep 'Cpu(s)' | awk '{print $2}')%% user"
  printf "  Memory: %s\n" "$(free -h | awk 'NR==2{printf "%s used / %s total (%.0f%%)", $3,$2,$3/$2*100}')"
  printf "  Disk:   %s\n" "$(df -h / | awk 'NR==2{printf "%s used / %s total (%s)", $3,$2,$5}')"
  printf "  Load:   %s\n\n" "$(uptime | grep -oP 'load average: \K.*')"

  # ── Job status table ──────────────────────────────────────────────────────
  printf "${BOLD}%-25s %-10s %-8s %-8s %-12s %-14s${W}\n" \
    "JOB" "STATUS" "SUCCESS" "FAILED" "LAST_DUR" "LAST_RUN"
  printf '%s\n' "──────────────────────────────────────────────────────────────────"

  declare -A JOB_LOGS=(
    ["daily_ingestion"]="${LOG_DIR}/daily_ingest_$(date +%Y%m%d).log"
    ["hourly_incremental"]="${LOG_DIR}/incremental_$(date +%Y%m%d).log"
    ["weekly_cleanup"]="${LOG_DIR}/weekly_cleanup_$(date +%Y%m%d).log"
    ["backup"]="${LOG_DIR}/backup_$(date +%Y%m%d).log"
    ["e2e_pipeline"]="${LOG_DIR}/pipeline.log"
  )

  for job in "${!JOB_LOGS[@]}"; do
    local log_file="${JOB_LOGS[$job]}"
    read -r total success failure last_dur <<< "$(get_job_stats "$log_file" "$job")"
    local last_run; last_run=$(get_heartbeat_age "$job")
    local status_color="$G"
    local status_text="OK"
    [[ "$failure" -gt 0 ]] && { status_color="$R"; status_text="WARN"; }
    [[ "$last_run" == "Never" ]] && { status_color="$Y"; status_text="UNKNOWN"; }

    printf "${status_color}%-25s %-10s${W} %-8s %-8s %-12s %-14s\n" \
      "$job" "$status_text" "$success" "$failure" "$last_dur" "$last_run"
  done

  # ── Recent errors ─────────────────────────────────────────────────────────
  printf "\n${BOLD}RECENT ERRORS (last 5)${W}\n"
  grep -rh "ERROR" "${LOG_DIR}"/*.log 2>/dev/null | \
    awk '{print NR". "$0}' | tail -5 | \
    while IFS= read -r line; do printf "  ${R}%s${W}\n" "$line"; done

  # ── Running processes ─────────────────────────────────────────────────────
  printf "\n${BOLD}RUNNING ETL PROCESSES${W}\n"
  ps aux | grep -E 'spark|etl|pipeline|python' | grep -v grep | \
    awk '{printf "  PID:%-7s CPU:%-6s MEM:%-6s %s\n", $2, $3, $4, substr($11,1,50)}' | head -8

  printf "\n${Y}Refreshing every 30s — Ctrl+C to exit${W}\n"
}

# ─────────────────────────────────────────────────────────────────────────────
# HTML DASHBOARD (Q29)
# ─────────────────────────────────────────────────────────────────────────────
render_html() {
  local output="${1:-/tmp/de_dashboard.html}"
  local now; now=$(date '+%Y-%m-%d %H:%M:%S')

  # Collect data
  local cpu; cpu=$(top -bn1 | grep 'Cpu(s)' | awk '{print $2}')
  local mem_used; mem_used=$(free -h | awk 'NR==2{print $3}')
  local mem_total; mem_total=$(free -h | awk 'NR==2{print $2}')
  local disk; disk=$(df -h / | awk 'NR==2{print $5}')
  local load; load=$(uptime | grep -oP 'load average: \K[0-9.]+')

  cat > "$output" <<HTML
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="refresh" content="60">
<title>DE Platform Dashboard — $now</title>
<style>
  *{box-sizing:border-box;margin:0;padding:0}
  body{font-family:'Segoe UI',Roboto,sans-serif;background:#0f172a;color:#e2e8f0;padding:20px}
  h1{color:#38bdf8;margin-bottom:4px;font-size:1.6rem}
  .subtitle{color:#64748b;font-size:.85rem;margin-bottom:24px}
  .grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:16px;margin-bottom:28px}
  .card{background:#1e293b;border-radius:10px;padding:18px;border-left:4px solid #38bdf8}
  .card.warn{border-color:#f59e0b}
  .card.error{border-color:#ef4444}
  .card.ok{border-color:#22c55e}
  .card-label{font-size:.75rem;color:#94a3b8;text-transform:uppercase;letter-spacing:.05em}
  .card-value{font-size:1.8rem;font-weight:700;margin:4px 0;color:#f1f5f9}
  .card-sub{font-size:.8rem;color:#64748b}
  table{width:100%;border-collapse:collapse;background:#1e293b;border-radius:10px;overflow:hidden;margin-bottom:28px}
  th{background:#0f172a;padding:12px 16px;text-align:left;font-size:.8rem;color:#94a3b8;text-transform:uppercase}
  td{padding:12px 16px;border-top:1px solid #334155;font-size:.875rem}
  tr:hover td{background:#263044}
  .badge{display:inline-block;padding:3px 10px;border-radius:20px;font-size:.75rem;font-weight:600}
  .badge.ok{background:#14532d;color:#86efac}
  .badge.warn{background:#78350f;color:#fde68a}
  .badge.error{background:#7f1d1d;color:#fca5a5}
  .badge.unknown{background:#1e3a5f;color:#93c5fd}
  .section-title{color:#94a3b8;font-size:.8rem;text-transform:uppercase;letter-spacing:.1em;margin-bottom:12px}
  pre{background:#0f172a;padding:16px;border-radius:8px;font-size:.8rem;color:#94a3b8;overflow-x:auto;max-height:200px;overflow-y:auto}
  .ts{color:#475569;font-size:.8rem}
</style>
</head>
<body>
<h1>🚀 Data Engineering Platform</h1>
<p class="subtitle">Generated: $now &nbsp;|&nbsp; Host: $(hostname -f) &nbsp;|&nbsp; Auto-refresh: 60s</p>

<div class="grid">
  <div class="card"><div class="card-label">CPU Usage</div>
    <div class="card-value">${cpu}%</div><div class="card-sub">1-min load: $load</div></div>
  <div class="card"><div class="card-label">Memory</div>
    <div class="card-value">$mem_used</div><div class="card-sub">Total: $mem_total</div></div>
  <div class="card"><div class="card-label">Disk Used</div>
    <div class="card-value">$disk</div><div class="card-sub">Root filesystem</div></div>
  <div class="card ok"><div class="card-label">Active Cron Jobs</div>
    <div class="card-value">$(crontab -l 2>/dev/null | grep -vc '^#')</div><div class="card-sub">Scheduled tasks</div></div>
</div>

<p class="section-title">Job Status</p>
<table>
  <thead><tr><th>Job</th><th>Status</th><th>Last Run</th><th>Last Duration</th><th>Log</th></tr></thead>
  <tbody>
HTML

  declare -A JOB_LOGS2=(
    ["daily_ingestion"]="${LOG_DIR}/daily_ingest_$(date +%Y%m%d).log"
    ["hourly_incremental"]="${LOG_DIR}/incremental_$(date +%Y%m%d).log"
    ["weekly_cleanup"]="${LOG_DIR}/weekly_cleanup_$(date +%Y%m%d).log"
    ["backup"]="${LOG_DIR}/backup_$(date +%Y%m%d).log"
  )

  for job in "${!JOB_LOGS2[@]}"; do
    local log_file="${JOB_LOGS2[$job]}"
    read -r total success failure last_dur <<< "$(get_job_stats "$log_file" "$job")"
    local last_run; last_run=$(get_heartbeat_age "$job")
    local badge="unknown"; local badge_text="Unknown"
    [[ "$failure" -gt 0 ]] && { badge="error"; badge_text="Failed"; }
    [[ "$success" -gt 0 && "$failure" -eq 0 ]] && { badge="ok"; badge_text="OK"; }
    [[ "$last_run" == "Never" ]] && { badge="unknown"; badge_text="Never ran"; }

    echo "  <tr><td>$job</td>
         <td><span class=\"badge $badge\">$badge_text</span></td>
         <td class=\"ts\">$last_run</td>
         <td>$last_dur</td>
         <td><a href=\"$log_file\" style=\"color:#38bdf8\">View log</a></td></tr>" >> "$output"
  done

  cat >> "$output" <<HTML
  </tbody>
</table>

<p class="section-title">Recent Log Activity</p>
<pre>$(tail -30 "${LOG_DIR}/pipeline.log" 2>/dev/null | sed 's/</\&lt;/g;s/>/\&gt;/g')</pre>

<p class="section-title">Disk Usage</p>
<pre>$(df -hT 2>/dev/null)</pre>

<p class="section-title">Top Processes by Memory</p>
<pre>$(ps aux --sort=-%mem 2>/dev/null | head -10)</pre>

</body></html>
HTML

  log_info "HTML dashboard generated" "file=$output"
  echo "$output"
}

# ── Entry point ───────────────────────────────────────────────────────────────
case "${1:---terminal}" in
  --html)
    render_html "${2:-/tmp/de_dashboard.html}"
    ;;
  --terminal)
    while true; do
      render_terminal
      sleep 30
    done
    ;;
  --once)
    render_terminal
    ;;
  *)
    echo "Usage: $0 [--terminal|--html [output.html]|--once]"
    ;;
esac
