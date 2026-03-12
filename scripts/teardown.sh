#!/usr/bin/env bash
# scripts/teardown.sh
# Destroys all AWS infrastructure for this deployment.
# Requires explicit confirmation — irreversible.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
TF_DIR="${REPO_ROOT}/terraform"
ENVIRONMENT="${1:-staging}"

RED='\033[0;31m'; YELLOW='\033[1;33m'; NC='\033[0m'

echo ""
echo -e "${RED}=== TEARDOWN ===${NC}"
echo ""
echo "  Environment : ${ENVIRONMENT}"
echo "  Directory   : ${TF_DIR}"
echo ""
echo -e "${YELLOW}This will permanently destroy ALL infrastructure including:${NC}"
echo "  • Aurora PostgreSQL cluster (final snapshot will be taken)"
echo "  • Lambda functions and API Gateway"
echo "  • CloudFront distribution and S3 buckets"
echo "  • Cognito User Pool and all registered users"
echo "  • VPC, subnets, and networking"
echo "  • KMS keys (7-day pending deletion)"
echo ""

read -r -p "Type the environment name to confirm destruction (${ENVIRONMENT}): " CONFIRM

if [[ "$CONFIRM" != "$ENVIRONMENT" ]]; then
  echo "Confirmation mismatch. Aborting."
  exit 1
fi

VAR_FILE="${TF_DIR}/environments/${ENVIRONMENT}.tfvars"
if [[ ! -f "$VAR_FILE" ]]; then
  echo "Error: tfvars file not found: ${VAR_FILE}"
  exit 1
fi

echo ""
echo "Initializing Terraform..."
(cd "$TF_DIR" && terraform init -input=false)

echo ""
echo "Running terraform destroy..."
(cd "$TF_DIR" && terraform destroy \
  -var-file="environments/${ENVIRONMENT}.tfvars" \
  -input=false)

echo ""
echo "Teardown complete."
