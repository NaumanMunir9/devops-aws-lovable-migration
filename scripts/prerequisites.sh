#!/usr/bin/env bash
# scripts/prerequisites.sh
# Validates that all required tools, versions, and AWS credentials are present
# before attempting a deployment.
set -euo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
PASS="${GREEN}✓${NC}"; FAIL="${RED}✗${NC}"; WARN="${YELLOW}⚠${NC}"

errors=0

check() {
  local label="$1"; local cmd="$2"; local version_arg="${3:---version}"
  if command -v "$cmd" &>/dev/null; then
    local ver; ver="$("$cmd" "$version_arg" 2>&1 | head -1)"
    echo -e "  ${PASS}  ${label}: ${ver}"
  else
    echo -e "  ${FAIL}  ${label}: NOT FOUND — install ${cmd}"
    (( errors++ ))
  fi
}

echo ""
echo "=== Prerequisite Check ==="
echo ""

echo "--- Required tools ---"
check  "AWS CLI v2"      aws        "--version"
check  "Terraform"       terraform  "version"
check  "Node.js"         node       "--version"
check  "npm"             npm        "--version"
check  "psql"            psql       "--version"
check  "pg_dump"         pg_dump    "--version"
check  "pg_restore"      pg_restore "--version"
echo ""

# AWS credentials
echo "--- AWS credentials ---"
if aws sts get-caller-identity &>/dev/null; then
  ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
  REGION=$(aws configure get region || echo "not set")
  echo -e "  ${PASS}  Authenticated as account ${ACCOUNT} / region ${REGION}"
else
  echo -e "  ${FAIL}  AWS credentials not configured — run: aws configure"
  (( errors++ ))
fi
echo ""

# Terraform version constraint
echo "--- Version constraints ---"
TF_VERSION=$(terraform version -json 2>/dev/null | python3 -c "import sys,json;print(json.load(sys.stdin)['terraform_version'])" 2>/dev/null || terraform version | grep -oP '\d+\.\d+\.\d+' | head -1)
TF_MAJOR=$(echo "$TF_VERSION" | cut -d. -f1)
TF_MINOR=$(echo "$TF_VERSION" | cut -d. -f2)
if [[ "$TF_MAJOR" -ge 1 && "$TF_MINOR" -ge 7 ]]; then
  echo -e "  ${PASS}  Terraform ${TF_VERSION} meets minimum 1.7"
else
  echo -e "  ${FAIL}  Terraform ${TF_VERSION} is below minimum 1.7"
  (( errors++ ))
fi

NODE_VER=$(node --version | tr -d 'v')
NODE_MAJOR=$(echo "$NODE_VER" | cut -d. -f1)
if [[ "$NODE_MAJOR" -ge 20 ]]; then
  echo -e "  ${PASS}  Node.js ${NODE_VER} meets minimum 20"
else
  echo -e "  ${FAIL}  Node.js ${NODE_VER} is below minimum 20"
  (( errors++ ))
fi
echo ""

# Summary
if [[ $errors -eq 0 ]]; then
  echo -e "${GREEN}All prerequisites satisfied. Ready to deploy.${NC}"
  echo ""
else
  echo -e "${RED}${errors} prerequisite(s) failed. Resolve before deploying.${NC}"
  echo ""
  exit 1
fi
