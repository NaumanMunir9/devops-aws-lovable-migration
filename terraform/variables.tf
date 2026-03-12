# ============================================================
# Core
# ============================================================

variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "Primary AWS region for all resources. ACM/CloudFront require us-east-1."
}

variable "app_name" {
  type        = string
  description = "Short lowercase slug for the application — used as a name prefix for all resources."

  validation {
    condition     = can(regex("^[a-z0-9-]{2,24}$", var.app_name))
    error_message = "app_name must be 2-24 characters, lowercase letters, digits, and hyphens only."
  }
}

variable "environment" {
  type        = string
  description = "Deployment environment."
  default     = "production"

  validation {
    condition     = contains(["production", "staging"], var.environment)
    error_message = "environment must be 'production' or 'staging'."
  }
}

variable "domain_name" {
  type        = string
  description = "Fully-qualified domain name for the application (e.g. app.mytradingplatform.com). Must be in a Route 53 hosted zone in this account."
}

variable "route53_zone_id" {
  type        = string
  description = "Route 53 hosted zone ID for the domain. Used for ACM DNS validation and API/app records."
}

# ============================================================
# Networking
# ============================================================

variable "vpc_cidr" {
  type        = string
  default     = "10.0.0.0/16"
  description = "CIDR block for the application VPC."
}

variable "availability_zones" {
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b", "us-east-1c"]
  description = "AZs to deploy subnets in. Minimum 2 required for Aurora and RDS Proxy."
}

# ============================================================
# Database (Aurora PostgreSQL Serverless v2)
# ============================================================

variable "aurora_engine_version" {
  type        = string
  default     = "15.4"
  description = "Aurora PostgreSQL engine version. Must be compatible with Supabase source version."
}

variable "aurora_min_capacity" {
  type        = number
  default     = 0.5
  description = "Minimum Aurora Serverless v2 capacity in ACUs. Set to 0 to scale-to-zero (staging only — cold starts ~30s)."

  validation {
    condition     = var.aurora_min_capacity >= 0 && var.aurora_min_capacity <= 128
    error_message = "aurora_min_capacity must be between 0 and 128 ACUs."
  }
}

variable "aurora_max_capacity" {
  type        = number
  default     = 4
  description = "Maximum Aurora Serverless v2 capacity in ACUs. 1 ACU ≈ 2GB RAM."
}

variable "aurora_deletion_protection" {
  type        = bool
  default     = true
  description = "Enable deletion protection on the Aurora cluster. Set to false only for staging teardown."
}

variable "aurora_backup_retention_days" {
  type        = number
  default     = 7
  description = "Number of days to retain Aurora automated backups."
}

# ============================================================
# Compute (Lambda)
# ============================================================

variable "lambda_runtime" {
  type        = string
  default     = "nodejs20.x"
  description = "Lambda runtime. Node.js 20.x is the current LTS."
}

variable "lambda_memory_mb" {
  type        = number
  default     = 512
  description = "Lambda function memory in MB. Also scales CPU proportionally."
}

variable "lambda_timeout_seconds" {
  type        = number
  default     = 29
  description = "Lambda timeout. Must be < API Gateway timeout (30s). API GW returns 504 after 29s."
}

# ============================================================
# Auth (Cognito)
# ============================================================

variable "cognito_mfa_enabled" {
  type        = bool
  default     = false
  description = "Enable TOTP-based MFA for Cognito. Recommended for production trading platforms."
}

variable "cognito_token_validity_hours" {
  type        = number
  default     = 1
  description = "Cognito access token validity in hours."
}

variable "cognito_refresh_token_validity_days" {
  type        = number
  default     = 30
  description = "Cognito refresh token validity in days."
}

# ============================================================
# WAF
# ============================================================

variable "waf_rate_limit" {
  type        = number
  default     = 2000
  description = "WAF rate-based rule: max requests per 5-minute window per IP."
}

variable "waf_enable_managed_rules" {
  type        = bool
  default     = true
  description = "Enable AWS Managed Rules (AWSManagedRulesCommonRuleSet + KnownBadInputs) on CloudFront WAF."
}

# ============================================================
# Migration
# ============================================================

variable "supabase_db_url" {
  type        = string
  sensitive   = true
  description = "Supabase PostgreSQL connection string. Used only during migration — not stored in state after migration completes."
  default     = ""
}

variable "migration_s3_bucket_name" {
  type        = string
  description = "S3 bucket for pg_dump artifacts during migration. Must be globally unique."
  default     = ""
  # If empty, auto-generated: <app_name>-migration-<random_hex>
}
