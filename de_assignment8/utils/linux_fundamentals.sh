#!/usr/bin/env bash
# =============================================================================
# ASSIGNMENT 8 — PART A: LINUX FUNDAMENTALS (Questions 1–8)
# =============================================================================

# ─────────────────────────────────────────────────────────────────────────────
# Q1: FILE NAVIGATION — Create directory structure, navigate, list with details
# ─────────────────────────────────────────────────────────────────────────────
q1_file_navigation() {
  echo "=== Q1: File Navigation ==="

  # Create a full data-platform directory tree
  mkdir -p ~/data_platform/{ingestion/{raw,staging},processing/{scripts,output},monitoring/{logs,alerts},archive/{compressed,old_logs},config,backups}

  # Navigate and list with full details (size, permissions, timestamps)
  cd ~/data_platform || exit 1
  echo "--- Tree view ---"
  find . -maxdepth 3 | sort | sed -e 's|[^/]*/|  |g' -e 's|  \([^  ]\)|└─ \1|'

  echo ""
  echo "--- Long listing with human-readable sizes ---"
  ls -lhR ~/data_platform | head -60

  echo ""
  echo "--- Files sorted by modification time (newest first) ---"
  ls -lht ~/data_platform/**/* 2>/dev/null | head -20

  echo ""
  echo "--- Disk usage per sub-directory ---"
  du -sh ~/data_platform/*/
}

# ─────────────────────────────────────────────────────────────────────────────
# Q2: SEARCH PATTERNS — grep errors across 1000 log files, count, top 10 types
# ─────────────────────────────────────────────────────────────────────────────
q2_search_patterns() {
  echo "=== Q2: Search Patterns with grep ==="
  LOG_DIR="${1:-/var/log}"           # override with your actual log dir

  # Count total ERROR occurrences across all .log files
  echo "--- Total ERROR count across all log files ---"
  grep -rci "ERROR" "$LOG_DIR"/*.log 2>/dev/null | \
    awk -F: '{sum += $2} END {print "Total ERROR lines:", sum}'

  # Show each file's count
  echo ""
  echo "--- Per-file ERROR count (top 10 busiest files) ---"
  grep -rc "ERROR" "$LOG_DIR"/*.log 2>/dev/null | \
    sort -t: -k2 -rn | head -10

  # Extract error message (field after ERROR:) and rank by frequency
  echo ""
  echo "--- Top 10 distinct error types ---"
  grep -rh "ERROR" "$LOG_DIR"/*.log 2>/dev/null | \
    grep -oP 'ERROR[:\s]+\K.*' | \
    sort | uniq -c | sort -rn | head -10

  # Case-insensitive, show line numbers and filenames
  echo ""
  echo "--- Sample ERROR lines with filename + line number ---"
  grep -rn --include="*.log" -i "error" "$LOG_DIR" 2>/dev/null | head -20
}

# ─────────────────────────────────────────────────────────────────────────────
# Q3: TEXT PROCESSING — sed to clean CSV (remove quotes, fix dates, nulls→N/A)
# ─────────────────────────────────────────────────────────────────────────────
q3_text_processing() {
  echo "=== Q3: Text Processing with sed ==="
  INPUT="${1:-data.csv}"
  OUTPUT="${INPUT%.csv}_cleaned.csv"

  sed \
    -e 's/"//g' \
    -e 's/\([0-9]\{2\}\)\/\([0-9]\{2\}\)\/\([0-9]\{4\}\)/\3-\1-\2/g' \
    -e 's/,,/,N\/A,/g' \
    -e 's/,$/,N\/A/' \
    -e 's/^,/N\/A,/' \
    -e 's/[Nn][Uu][Ll][Ll]/N\/A/g' \
    -e '/^[[:space:]]*$/d' \
    "$INPUT" > "$OUTPUT"

  echo "Cleaned CSV written to: $OUTPUT"
  echo "--- First 5 rows of cleaned file ---"
  head -5 "$OUTPUT"
}

# ─────────────────────────────────────────────────────────────────────────────
# Q4: DATA EXTRACTION — awk: specific columns, sum, average
# ─────────────────────────────────────────────────────────────────────────────
q4_data_extraction() {
  echo "=== Q4: Data Extraction with awk ==="
  INPUT="${1:-data.csv}"
  COL="${2:-3}"           # column number to aggregate (default: 3rd)

  echo "--- Extracting columns 1, 2, and $COL ---"
  awk -F',' -v col="$COL" '
    NR==1 { print $1, $2, $col; next }          # header
    { print $1, $2, $col }
  ' OFS=',' "$INPUT" | head -10

  echo ""
  echo "--- Sum and Average of column $COL (skipping header) ---"
  awk -F',' -v col="$COL" '
    NR==1 { next }                               # skip header
    $col ~ /^[0-9.]+$/ {                         # numeric rows only
      sum += $col
      count++
    }
    END {
      printf "Rows processed : %d\n", count
      printf "Sum            : %.2f\n", sum
      printf "Average        : %.2f\n", (count > 0 ? sum/count : 0)
    }
  ' "$INPUT"

  echo ""
  echo "--- Min / Max of column $COL ---"
  awk -F',' -v col="$COL" '
    NR==1 { next }
    $col ~ /^[0-9.]+$/ {
      if (NR==2 || $col < min) min = $col
      if (NR==2 || $col > max) max = $col
    }
    END { printf "Min: %.2f  Max: %.2f\n", min, max }
  ' "$INPUT"
}

# ─────────────────────────────────────────────────────────────────────────────
# Q5: FILE COMPRESSION — find files >30 days, gzip, move to archive
# ─────────────────────────────────────────────────────────────────────────────
q5_file_compression() {
  echo "=== Q5: File Compression ==="
  SOURCE_DIR="${1:-/data/raw}"
  ARCHIVE_DIR="${2:-/data/archive/compressed}"
  mkdir -p "$ARCHIVE_DIR"

  echo "--- Files older than 30 days ---"
  find "$SOURCE_DIR" -type f -mtime +30 | tee /tmp/old_files.txt
  COUNT=$(wc -l < /tmp/old_files.txt)
  echo "Found $COUNT files older than 30 days"

  echo ""
  echo "--- Compressing and archiving ---"
  while IFS= read -r file; do
    if gzip -9 "$file"; then
      mv "${file}.gz" "$ARCHIVE_DIR/"
      echo "Archived: $(basename "${file}.gz")"
    else
      echo "ERROR: Failed to compress $file" >&2
    fi
  done < /tmp/old_files.txt

  echo ""
  echo "--- Archive directory contents ---"
  ls -lh "$ARCHIVE_DIR/" | tail -20
  echo "Total archive size: $(du -sh "$ARCHIVE_DIR" | cut -f1)"
}

# ─────────────────────────────────────────────────────────────────────────────
# Q6: DISK MONITORING — check usage, alert if partition >80%
# ─────────────────────────────────────────────────────────────────────────────
q6_disk_monitoring() {
  echo "=== Q6: Disk Monitoring ==="
  THRESHOLD="${1:-80}"

  echo "--- Current disk usage ---"
  df -hT | column -t

  echo ""
  echo "--- Partitions exceeding ${THRESHOLD}% usage ---"
  ALERT=0
  df -h --output=target,pcent | tail -n +2 | while read -r mount usage; do
    pct="${usage//%/}"
    if (( pct > THRESHOLD )); then
      echo "⚠️  ALERT: $mount is at ${usage} (threshold: ${THRESHOLD}%)"
      ALERT=1
      # In production: send_alert "Disk $mount at $usage"
    fi
  done

  if [[ $ALERT -eq 0 ]]; then
    echo "✅  All partitions are within acceptable limits (<${THRESHOLD}%)"
  fi

  echo ""
  echo "--- Inode usage (hidden killer) ---"
  df -ih | column -t

  echo ""
  echo "--- Top 10 largest directories under /data ---"
  du -sh /data/*/ 2>/dev/null | sort -rh | head -10
}

# ─────────────────────────────────────────────────────────────────────────────
# Q7: PERMISSION MANAGEMENT — set 644 for data files, 755 for scripts
# ─────────────────────────────────────────────────────────────────────────────
q7_permissions() {
  echo "=== Q7: Permission Management ==="
  DATA_DIR="${1:-/data}"
  SCRIPTS_DIR="${2:-/opt/etl/scripts}"

  # 644 = rw-r--r-- : owner can read/write; group/others can only read
  # Good for data files: prevents accidental modification by others;
  # readable by the ETL service user running as a different UID.
  echo "--- Setting 644 on all data files (CSV, JSON, Parquet, log) ---"
  find "$DATA_DIR" -type f \( -name "*.csv" -o -name "*.json" \
       -o -name "*.parquet" -o -name "*.log" \) \
    -exec chmod 644 {} \; -exec echo "644 → {}" \;

  # 755 = rwxr-xr-x : owner can read/write/execute; others can read/execute
  # Needed for shell scripts so cron, systemd, and other users can run them
  # without giving write access (which would be a security risk).
  echo ""
  echo "--- Setting 755 on all shell scripts ---"
  find "$SCRIPTS_DIR" -type f -name "*.sh" \
    -exec chmod 755 {} \; -exec echo "755 → {}" \;

  # Directories: 755 so they're traversable
  find "$DATA_DIR" "$SCRIPTS_DIR" -type d -exec chmod 755 {} \;

  echo ""
  echo "--- Verify permissions ---"
  ls -l "$DATA_DIR"/*.csv 2>/dev/null | head -5
  ls -l "$SCRIPTS_DIR"/*.sh 2>/dev/null | head -5

  echo ""
  echo "EXPLANATION:"
  echo "  644 (data files): Owner rw-, Group r--, Others r--"
  echo "    → The ETL service owns data; others can read but not corrupt files."
  echo "  755 (scripts):    Owner rwx, Group r-x, Others r-x"
  echo "    → cron/systemd can execute scripts; no one but owner can edit them."
  echo "  Never use 777 — it allows any process to overwrite critical files."
}

# ─────────────────────────────────────────────────────────────────────────────
# Q8: PROCESS MONITORING — ps, top, find top 5 memory consumers
# ─────────────────────────────────────────────────────────────────────────────
q8_process_monitoring() {
  echo "=== Q8: Process Monitoring ==="

  echo "--- Top 5 memory-consuming processes (ps) ---"
  ps aux --sort=-%mem | awk '
    NR==1 { print }        # header
    NR>1  { print }
  ' | head -6 | column -t

  echo ""
  echo "--- Top 5 CPU-consuming processes (ps) ---"
  ps aux --sort=-%cpu | head -6 | column -t

  echo ""
  echo "--- Memory breakdown per process (custom format) ---"
  ps -eo pid,ppid,user,%mem,%cpu,vsz,rss,stat,comm \
    --sort=-%mem | head -11

  echo ""
  echo "--- System-wide memory overview ---"
  free -h

  echo ""
  echo "--- Real-time snapshot (top, batch mode, 1 iteration) ---"
  top -b -n1 | head -20

  # htop is interactive; can only show the command to launch it
  echo ""
  echo "--- htop (interactive, run manually) ---"
  echo "  htop -s PERCENT_MEM    # sort by memory"
  echo "  htop -s PERCENT_CPU    # sort by CPU"
  echo "  Press F6 to change sort field interactively"

  echo ""
  echo "--- Processes consuming >5% memory ---"
  ps aux | awk 'NR>1 && $4>5 {printf "PID: %-8s User: %-12s MEM: %s%%  CMD: %s\n", $2, $1, $4, $11}'
}

# ─────────────────────────────────────────────────────────────────────────────
# MAIN — run a specific question or all
# ─────────────────────────────────────────────────────────────────────────────
case "${1:-all}" in
  q1) q1_file_navigation ;;
  q2) q2_search_patterns "$2" ;;
  q3) q3_text_processing "$2" ;;
  q4) q4_data_extraction "$2" "$3" ;;
  q5) q5_file_compression "$2" "$3" ;;
  q6) q6_disk_monitoring "$2" ;;
  q7) q7_permissions "$2" "$3" ;;
  q8) q8_process_monitoring ;;
  all)
    q1_file_navigation
    q6_disk_monitoring
    q8_process_monitoring
    ;;
  *)
    echo "Usage: $0 {q1|q2|q3|q4|q5|q6|q7|q8|all} [args...]"
    ;;
esac
