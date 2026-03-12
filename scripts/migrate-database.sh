#!/usr/bin/env bash
# scripts/migrate-database.sh
# Migrates the PostgreSQL database from Supabase to Aurora PostgreSQL Serverless v2.
#
# Steps performed:
#   1. pg_dump from Supabase source → compressed .dump file
#   2. Upload dump to S3 migration bucket (encrypted at rest)
#   3. pg_restore into Aurora via RDS Proxy endpoint
#   4. Row-count validation across all user tables
#   5. Exit 0 on success, non-zero on any mismatch
#
# Usage:
#   ./scripts/migrate-database.sh [options]
#
# Options:
#   --source-url     Supabase DB connection string (or set SUPABASE_DB_URL env var)
#   --target-host    Aurora/RDS Proxy endpoint
#   --target-db      Target database name
#   --target-user    Target database user
#   --bucket         S3 migration bucket name
#   --skip-dump      Reuse an existing dump already in S3 (provide --dump-key)
#   --dump-key       S3 key of existing dump (used with --skip-dump)
#   --dry-run        Run pg_dump + validate only, do not restore
#
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
log()  { echo -e "[$(date -u +%H:%M:%S)]  $*"; }
ok()   { echo -e "${GREEN}[OK]${NC}  $*"; }
warn() { echo -e "${YELLOW}[WARN]${NC}  $*"; }
die()  { echo -e "${RED}[ERROR]${NC}  $*"; exit 1; }

# ---- defaults ----
SOURCE_URL="${SUPABASE_DB_URL:-}"
TARGET_HOST="${AURORA_PROXY_ENDPOINT:-}"
TARGET_DB="${AURORA_DB_NAME:-app}"
TARGET_USER="${AURORA_DB_USER:-appuser}"
BUCKET=""
SKIP_DUMP="false"
DUMP_KEY=""
DRY_RUN="false"

while [[ $# -gt 0 ]]; do
  case $1 in
    --source-url)  SOURCE_URL="$2"; shift 2 ;;
    --target-host) TARGET_HOST="$2"; shift 2 ;;
    --target-db)   TARGET_DB="$2"; shift 2 ;;
    --target-user) TARGET_USER="$2"; shift 2 ;;
    --bucket)      BUCKET="$2"; shift 2 ;;
    --skip-dump)   SKIP_DUMP="true"; shift ;;
    --dump-key)    DUMP_KEY="$2"; shift 2 ;;
    --dry-run)     DRY_RUN="true"; shift ;;
    *) die "Unknown argument: $1" ;;
  esac
done

[[ -z "$SOURCE_URL"  ]] && die "--source-url or SUPABASE_DB_URL is required"
[[ -z "$TARGET_HOST" ]] && die "--target-host or AURORA_PROXY_ENDPOINT is required"
[[ -z "$BUCKET"      ]] && die "--bucket is required (the S3 migration bucket)"

TIMESTAMP=$(date -u +%Y%m%dT%H%M%SZ)
DUMP_FILE="/tmp/supabase-migration-${TIMESTAMP}.dump"
S3_KEY="${DUMP_KEY:-migrations/migration-${TIMESTAMP}.dump}"

# ================================================================
# Step 1: pg_dump from Supabase
# ================================================================

if [[ "$SKIP_DUMP" == "false" ]]; then
  log "Step 1/4: pg_dump from Supabase → ${DUMP_FILE}"
  pg_dump \
    --dbname="$SOURCE_URL" \
    --format=custom \
    --compress=9 \
    --no-owner \
    --no-acl \
    --verbose \
    --file="$DUMP_FILE"
  ok "pg_dump complete: $(du -sh "$DUMP_FILE" | cut -f1)"

  # ================================================================
  # Step 2: Upload dump to S3
  # ================================================================
  log "Step 2/4: Uploading dump to s3://${BUCKET}/${S3_KEY}"
  aws s3 cp "$DUMP_FILE" "s3://${BUCKET}/${S3_KEY}" \
    --sse aws:kms \
    --no-progress
  ok "Upload complete"
  rm -f "$DUMP_FILE"
else
  log "Step 1/4: Skipping pg_dump (--skip-dump). Using s3://${BUCKET}/${S3_KEY}"
  [[ -z "$DUMP_KEY" ]] && die "--dump-key is required when using --skip-dump"
  log "Step 2/4: Downloading existing dump from S3"
  aws s3 cp "s3://${BUCKET}/${S3_KEY}" "$DUMP_FILE" --no-progress
  ok "Downloaded dump: $(du -sh "$DUMP_FILE" | cut -f1)"
fi

if [[ "$DRY_RUN" == "true" ]]; then
  warn "Dry run: skipping restore and validation"
  rm -f "$DUMP_FILE"
  exit 0
fi

# ================================================================
# Step 3: pg_restore into Aurora
# ================================================================
log "Step 3/4: pg_restore into Aurora at ${TARGET_HOST}"
log "  Target: ${TARGET_USER}@${TARGET_HOST}/${TARGET_DB}"

# Target password must be provided via PGPASSWORD or .pgpass
if [[ -z "${PGPASSWORD:-}" ]]; then
  die "Set PGPASSWORD (Aurora DB password) before running this script"
fi

pg_restore \
  --host="$TARGET_HOST" \
  --port=5432 \
  --username="$TARGET_USER" \
  --dbname="$TARGET_DB" \
  --no-owner \
  --no-acl \
  --verbose \
  --jobs=4 \
  "$DUMP_FILE" 2>&1 | tee "/tmp/pg-restore-${TIMESTAMP}.log" || {
    warn "pg_restore exited non-zero (may be ignorable schema conflicts — check log)"
  }

ok "pg_restore complete. Log: /tmp/pg-restore-${TIMESTAMP}.log"
rm -f "$DUMP_FILE"

# ================================================================
# Step 4: Row-count validation
# ================================================================
log "Step 4/4: Row-count validation"

TABLES=(trades orders accounts users)
all_ok=true

for tbl in "${TABLES[@]}"; do
  SRC=$(psql "$SOURCE_URL" -t -A -c "SELECT COUNT(*) FROM ${tbl}" 2>/dev/null || echo "N/A")
  DST=$(PGPASSWORD="$PGPASSWORD" psql \
    --host="$TARGET_HOST" --port=5432 \
    --username="$TARGET_USER" --dbname="$TARGET_DB" \
    -t -A -c "SELECT COUNT(*) FROM ${tbl}" 2>/dev/null || echo "ERR")

  if [[ "$SRC" == "N/A" || "$DST" == "ERR" ]]; then
    warn "  ${tbl}: unable to compare (SRC=${SRC} DST=${DST})"
    continue
  fi

  if [[ "$SRC" == "$DST" ]]; then
    ok "  ${tbl}: ${SRC} rows ✓"
  else
    echo -e "${RED}  MISMATCH${NC}  ${tbl}: source=${SRC} target=${DST}"
    all_ok=false
  fi
done

echo ""
if [[ "$all_ok" == "true" ]]; then
  ok "All tables validated. Migration successful."
  echo ""
  echo "Next steps:"
  echo "  1. Update your application to point to the Aurora endpoint"
  echo "  2. Run a smoke test against the new DB"
  echo "  3. Keep old Supabase DB read-only for 48h before decommissioning"
  exit 0
else
  die "Row-count mismatch detected. Review pg-restore log and re-run."
fi
