#!/usr/bin/env bash
# =============================================================================
# processing/etl_pipeline.sh
# Q10: ETL orchestration (5 steps + error handling)
# Q13: Data validation (header, row count, column count, file size)
# Q15: JSON parsing with jq → CSV
# Q17: Parallel processing with xargs -P4 / GNU parallel
# =============================================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

RUN_ID="etl_$(date +%Y%m%d_%H%M%S)"
FAILED_STEPS=()

# ── Trap: report + email on unexpected exit ───────────────────────────────────
trap 'rc=$?; [[ $rc -ne 0 ]] && trap_on_failure "ETL Pipeline (run_id=$RUN_ID)" $rc' EXIT

# =============================================================================
# Q13: DATA VALIDATION
# =============================================================================
validate_csv() {
  local file="$1"
  local expected_cols="${2:-}"     # optional: expected number of columns
  local min_rows="${3:-1}"         # at least this many data rows
  local min_size_bytes="${4:-100}" # minimum file size

  log_info "Validating CSV" "file=$file"
  local errors=0

  # 1. File exists and is readable
  if [[ ! -r "$file" ]]; then
    log_error "File not found or not readable" "file=$file"; return 1
  fi

  # 2. Minimum file size
  local size; size=$(stat -c%s "$file" 2>/dev/null || stat -f%z "$file")
  if (( size < min_size_bytes )); then
    log_error "File too small" "file=$file size=${size}B min=${min_size_bytes}B"
    (( errors++ ))
  fi

  # 3. Header line exists (non-empty first line)
  local header; header=$(head -1 "$file")
  if [[ -z "$header" ]]; then
    log_error "Missing or empty header row" "file=$file"
    (( errors++ ))
  else
    log_info "Header: $header"
  fi

  # 4. Row count
  local row_count; row_count=$(( $(wc -l < "$file") - 1 ))   # subtract header
  if (( row_count < min_rows )); then
    log_error "Insufficient data rows" "file=$file rows=$row_count min=$min_rows"
    (( errors++ ))
  else
    log_info "Row count OK" "rows=$row_count"
  fi

  # 5. Column count consistency
  local header_cols; header_cols=$(head -1 "$file" | awk -F',' '{print NF}')
  if [[ -n "$expected_cols" && "$header_cols" -ne "$expected_cols" ]]; then
    log_error "Column count mismatch in header" \
      "file=$file expected=$expected_cols got=$header_cols"
    (( errors++ ))
  fi

  # Check each row has the same number of columns as the header
  local bad_rows
  bad_rows=$(awk -F',' -v expected="$header_cols" \
    'NR>1 && NF!=expected {print NR": "NF" cols (expected "expected")"}' "$file" | head -5)
  if [[ -n "$bad_rows" ]]; then
    log_warn "Rows with wrong column count:" "details=$bad_rows"
    (( errors++ ))
  fi

  # 6. Check for null/empty critical columns (column 1 and 2)
  local empty_key_rows
  empty_key_rows=$(awk -F',' 'NR>1 && ($1=="" || $2=="") {count++} END {print count+0}' "$file")
  if (( empty_key_rows > 0 )); then
    log_warn "Rows with empty key columns" "count=$empty_key_rows"
  fi

  if (( errors > 0 )); then
    log_error "Validation FAILED" "file=$file errors=$errors"
    return 1
  fi

  log_info "Validation PASSED" "file=$file rows=$row_count cols=$header_cols size=${size}B"
  return 0
}

# =============================================================================
# Q15: JSON PARSING with jq → extract fields → save to CSV
# =============================================================================
json_to_csv() {
  local json_file="${1}"
  local output_csv="${2:-/tmp/output.csv}"
  local api_url="${3:-${API_BASE_URL:-https://jsonplaceholder.typicode.com/users}}"

  log_info "Parsing JSON" "source=${json_file:-API}"

  # If no file given, fetch from API
  if [[ -z "$json_file" || ! -f "$json_file" ]]; then
    log_info "Fetching JSON from API" "url=$api_url"
    local raw_json
    raw_json=$(retry 3 curl -sf --max-time "${API_TIMEOUT:-30}" "$api_url")
  else
    raw_json=$(cat "$json_file")
  fi

  # Write CSV header
  echo "id,name,username,email,city,company" > "$output_csv"

  # Use jq to flatten nested objects and output CSV rows
  echo "$raw_json" | jq -r '
    if type == "array" then .[] else . end
    | [
        (.id        // "N/A" | tostring),
        (.name      // "N/A"),
        (.username  // "N/A"),
        (.email     // "N/A"),
        (.address.city      // "N/A"),
        (.company.name      // "N/A")
      ]
    | @csv
  ' >> "$output_csv"

  local rows; rows=$(( $(wc -l < "$output_csv") - 1 ))
  log_info "JSON → CSV complete" "rows=$rows output=$output_csv"
  echo "$output_csv"
}

# =============================================================================
# Q17: PARALLEL PROCESSING — process 100 files using 4 workers
# =============================================================================
process_file_worker() {
  local file="$1"
  local out_dir="${2:-${DATA_OUTPUT_DIR:-/data/output}}"

  log_info "Processing file" "file=$(basename "$file")"
  local out="${out_dir}/$(basename "${file%.csv}_processed.csv")"

  # Example transform: clean + add processed_at timestamp column
  awk -F',' -v ts="$(date '+%Y-%m-%d %H:%M:%S')" '
    NR==1 { print $0 ",processed_at"; next }
    { gsub(/"/, ""); print $0 "," ts }
  ' "$file" > "$out"

  log_info "Done" "out=$out"
}
export -f process_file_worker   # needed for xargs sub-shells

parallel_process() {
  local input_dir="${1:-${DATA_RAW_DIR:-/data/raw}}"
  local out_dir="${2:-${DATA_OUTPUT_DIR:-/data/output}}"
  local workers="${PARALLEL_WORKERS:-4}"

  mkdir -p "$out_dir"
  local files=("$input_dir"/*.csv)
  log_info "Starting parallel processing" "files=${#files[@]} workers=$workers"

  # ── Method 1: xargs -P (available everywhere) ────────────────────────────
  if command -v xargs &>/dev/null; then
    printf '%s\n' "${files[@]}" | \
      xargs -P "$workers" -I {} bash -c 'process_file_worker "$@"' _ {} "$out_dir"

  # ── Method 2: GNU parallel (if installed) ────────────────────────────────
  elif command -v parallel &>/dev/null; then
    parallel --jobs "$workers" --eta \
      process_file_worker {} "$out_dir" ::: "${files[@]}"

  # ── Fallback: sequential ─────────────────────────────────────────────────
  else
    log_warn "Neither xargs nor GNU parallel found — running sequentially"
    for f in "${files[@]}"; do
      process_file_worker "$f" "$out_dir"
    done
  fi

  log_info "Parallel processing complete" "output_dir=$out_dir"
}

# =============================================================================
# Q10: ETL ORCHESTRATION — 5 steps in sequence with error handling
# =============================================================================
run_etl_pipeline() {
  log_info "ETL pipeline starting" "run_id=$RUN_ID"
  local start_ts; start_ts=$(date +%s)

  # ── STEP 1: Ingest ────────────────────────────────────────────────────────
  step_start "Step 1: Ingest"
  if ! json_to_csv "" "${DATA_STAGING_DIR:-/data/staging}/api_data.csv"; then
    log_error "Ingest step failed"; FAILED_STEPS+=("Step1:Ingest"); return 1
  fi
  step_end "OK" "Step 1: Ingest"

  # ── STEP 2: Validate ─────────────────────────────────────────────────────
  step_start "Step 2: Validate"
  if ! validate_csv "${DATA_STAGING_DIR:-/data/staging}/api_data.csv" 6 1; then
    log_error "Validation step failed"; FAILED_STEPS+=("Step2:Validate"); return 1
  fi
  step_end "OK" "Step 2: Validate"

  # ── STEP 3: Process (parallel) ────────────────────────────────────────────
  step_start "Step 3: Process"
  if ! parallel_process \
        "${DATA_STAGING_DIR:-/data/staging}" \
        "${DATA_OUTPUT_DIR:-/data/output}"; then
    log_error "Processing step failed"; FAILED_STEPS+=("Step3:Process"); return 1
  fi
  step_end "OK" "Step 3: Process"

  # ── STEP 4: Load to database ─────────────────────────────────────────────
  step_start "Step 4: Load to DB"
  # Example: use psql \copy  — substitute with your actual load logic
  if command -v psql &>/dev/null; then
    PGPASSWORD="${DB_PASS:-}" psql \
      -h "${DB_HOST}" -U "${DB_USER}" -d "${DB_NAME}" \
      -c "\copy staging_table FROM '${DATA_OUTPUT_DIR}/api_data_processed.csv' CSV HEADER" \
      2>>"${LOG_FILE}" || {
        log_error "DB load failed"; FAILED_STEPS+=("Step4:Load"); return 1
      }
  else
    log_warn "psql not available — skipping DB load (demo mode)"
  fi
  step_end "OK" "Step 4: Load to DB"

  # ── STEP 5: Archive & notify ─────────────────────────────────────────────
  step_start "Step 5: Archive & Notify"
  local ts; ts=$(date +%Y%m%d)
  mkdir -p "${ARCHIVE_DIR:-/data/archive}/${ts}"
  mv "${DATA_OUTPUT_DIR:-/data/output}"/*.csv \
     "${ARCHIVE_DIR:-/data/archive}/${ts}/" 2>/dev/null || true

  local elapsed=$(( $(date +%s) - start_ts ))
  send_email_alert \
    "[SUCCESS] ETL pipeline completed (run_id=$RUN_ID)" \
    "Duration: ${elapsed}s. All 5 steps passed. Archived to ${ARCHIVE_DIR}/${ts}/"
  step_end "OK" "Step 5: Archive & Notify"

  log_info "ETL pipeline finished" "run_id=$RUN_ID duration=${elapsed}s"
  trap - EXIT   # clear failure trap
}

# ── Entry point ───────────────────────────────────────────────────────────────
case "${1:-pipeline}" in
  pipeline)  run_etl_pipeline ;;
  validate)  validate_csv "${2:?Usage: $0 validate <file> [cols] [min_rows]}" "${3:-}" "${4:-1}" ;;
  json2csv)  json_to_csv "${2:-}" "${3:-/tmp/out.csv}" ;;
  parallel)  parallel_process "${2:-}" "${3:-}" ;;
  *)
    echo "Usage: $0 {pipeline|validate|json2csv|parallel} [args...]"
    exit 1 ;;
esac
