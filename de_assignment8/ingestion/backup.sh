#!/usr/bin/env bash
# =============================================================================
# ingestion/backup.sh — Q9: Daily PostgreSQL backup → compress → upload S3/GCS
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${SCRIPT_DIR}/../utils/logger.sh"
source "${SCRIPT_DIR}/../utils/common.sh"
load_config "${SCRIPT_DIR}/../config/.env"

# ── Defaults (overridden by .env) ─────────────────────────────────────────────
DB_HOST="${DB_HOST:-localhost}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:-warehouse}"
DB_USER="${DB_USER:-postgres}"
BACKUP_DIR="${BACKUP_DIR:-/data/backups}"
S3_BUCKET="${S3_BUCKET:-s3://my-data-bucket/backups}"
RETENTION_DAYS=30

# ── Unique run id ─────────────────────────────────────────────────────────────
RUN_ID="backup_$(date +%Y%m%d_%H%M%S)"
DUMP_FILE="${BACKUP_DIR}/${DB_NAME}_${RUN_ID}.sql"
COMPRESSED="${DUMP_FILE}.gz"

# ── Trap: email on any error ──────────────────────────────────────────────────
trap 'trap_on_failure "PostgreSQL Backup" $?' EXIT

# ─────────────────────────────────────────────────────────────────────────────
main() {
  step_start "Initialise backup directory"
  mkdir -p "$BACKUP_DIR"
  step_end "OK" "Initialise backup directory"

  # ── 1. Dump ────────────────────────────────────────────────────────────────
  step_start "pg_dump ${DB_NAME}"
  log_info "Dumping database" "host=$DB_HOST db=$DB_NAME user=$DB_USER"

  PGPASSWORD="${DB_PASS:-}" pg_dump \
    --host="$DB_HOST" \
    --port="$DB_PORT" \
    --username="$DB_USER" \
    --format=plain \
    --no-password \
    --verbose \
    "$DB_NAME" > "$DUMP_FILE" 2>>"${LOG_FILE}"

  local dump_size; dump_size=$(du -sh "$DUMP_FILE" | cut -f1)
  log_info "Dump complete" "file=$DUMP_FILE size=$dump_size"
  step_end "OK" "pg_dump ${DB_NAME}"

  # ── 2. Compress ────────────────────────────────────────────────────────────
  step_start "Compress dump"
  gzip -9 "$DUMP_FILE"
  local comp_size; comp_size=$(du -sh "$COMPRESSED" | cut -f1)
  log_info "Compressed" "file=$COMPRESSED size=$comp_size"
  step_end "OK" "Compress dump"

  # ── 3. Upload to S3 ───────────────────────────────────────────────────────
  step_start "Upload to S3"
  if command -v aws &>/dev/null; then
    retry 3 aws s3 cp "$COMPRESSED" "${S3_BUCKET}/${DB_NAME}/" \
      --storage-class STANDARD_IA \
      --region "${AWS_REGION:-us-east-1}"
    log_info "Uploaded to S3" "path=${S3_BUCKET}/${DB_NAME}/$(basename "$COMPRESSED")"
  else
    log_warn "aws CLI not found — skipping S3 upload"
  fi
  step_end "OK" "Upload to S3"

  # ── 3b. Upload to GCS (optional) ──────────────────────────────────────────
  if command -v gsutil &>/dev/null && [[ -n "${GCS_BUCKET:-}" ]]; then
    step_start "Upload to GCS"
    retry 3 gsutil cp "$COMPRESSED" "${GCS_BUCKET}/${DB_NAME}/"
    log_info "Uploaded to GCS" "path=${GCS_BUCKET}/${DB_NAME}/"
    step_end "OK" "Upload to GCS"
  fi

  # ── 4. Prune old local backups ────────────────────────────────────────────
  step_start "Prune old backups (>${RETENTION_DAYS} days)"
  local pruned
  pruned=$(find "$BACKUP_DIR" -name "*.sql.gz" -mtime +"$RETENTION_DAYS" -print -delete | wc -l)
  log_info "Pruned $pruned old backup(s)"
  step_end "OK" "Prune old backups"

  # ── 5. Verify backup integrity ────────────────────────────────────────────
  step_start "Verify backup integrity"
  if gzip -t "$COMPRESSED"; then
    log_info "Integrity check passed" "file=$COMPRESSED"
  else
    log_error "Integrity check FAILED" "file=$COMPRESSED"
    exit 1
  fi
  step_end "OK" "Verify backup integrity"

  log_info "Backup job completed successfully" "run_id=$RUN_ID"
  # Reset trap — success path
  trap - EXIT
}

main "$@"
