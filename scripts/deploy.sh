#!/usr/bin/env bash
# scripts/deploy.sh
# Full deployment: Lambda packaging → terraform plan → apply
#
# Usage:
#   ./scripts/deploy.sh [--env staging|production] [--auto-approve]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ENVIRONMENT="staging"
AUTO_APPROVE=""

# ---- parse args ----
while [[ $# -gt 0 ]]; do
  case $1 in
    --env)        ENVIRONMENT="$2"; shift 2 ;;
    --auto-approve) AUTO_APPROVE="-auto-approve"; shift ;;
    *) echo "Unknown arg: $1"; exit 1 ;;
  esac
done

echo ""
echo "=== Deploy: environment=${ENVIRONMENT} ==="
echo ""

# Prerequisites
"${SCRIPT_DIR}/prerequisites.sh"

# ---- Build Lambda packages ----
echo "--- Building Lambda packages ---"

build_lambda() {
  local name="$1"
  local dir="${REPO_ROOT}/lambda/${name}"
  echo "  Building ${name}..."
  (cd "$dir" && npm ci --omit=dev --silent)
  echo "  ${name} dependencies installed"
}

build_lambda "api-handler"
echo ""

# ---- Terraform ----
TF_DIR="${REPO_ROOT}/terraform"
VAR_FILE="${TF_DIR}/environments/${ENVIRONMENT}.tfvars"

if [[ ! -f "$VAR_FILE" ]]; then
  echo "Error: tfvars file not found: ${VAR_FILE}"
  echo "Create it from terraform/environments/staging.tfvars.example"
  exit 1
fi

echo "--- Terraform init ---"
(cd "$TF_DIR" && terraform init -input=false)
echo ""

echo "--- Terraform validate ---"
(cd "$TF_DIR" && terraform validate)
echo ""

echo "--- Terraform plan ---"
(cd "$TF_DIR" && terraform plan \
  -var-file="environments/${ENVIRONMENT}.tfvars" \
  -out="tfplan-${ENVIRONMENT}" \
  -input=false)
echo ""

echo "--- Terraform apply ---"
# shellcheck disable=SC2086
(cd "$TF_DIR" && terraform apply \
  ${AUTO_APPROVE} \
  "tfplan-${ENVIRONMENT}")
echo ""

# ---- Post-deploy: sync frontend build ----
echo "--- Sync frontend to S3 ---"
BUCKET=$(cd "$TF_DIR" && terraform output -raw frontend_bucket_name 2>/dev/null || echo "")
CF_ID=$(cd   "$TF_DIR" && terraform output -raw cloudfront_distribution_id 2>/dev/null || echo "")

if [[ -n "$BUCKET" && -d "${REPO_ROOT}/frontend/dist" ]]; then
  echo "  Syncing frontend/dist → s3://${BUCKET}"
  aws s3 sync "${REPO_ROOT}/frontend/dist/" "s3://${BUCKET}/" \
    --delete \
    --cache-control "public, max-age=31536000, immutable" \
    --exclude "index.html"

  aws s3 cp "${REPO_ROOT}/frontend/dist/index.html" \
    "s3://${BUCKET}/index.html" \
    --cache-control "no-cache, no-store, must-revalidate"

  echo "  Invalidating CloudFront distribution ${CF_ID}"
  aws cloudfront create-invalidation \
    --distribution-id "$CF_ID" \
    --paths "/*" \
    --query 'Invalidation.Id' \
    --output text
else
  echo "  Skipping S3 sync (no frontend/dist found)"
fi

echo ""
echo "=== Deploy complete ==="
(cd "$TF_DIR" && terraform output)
