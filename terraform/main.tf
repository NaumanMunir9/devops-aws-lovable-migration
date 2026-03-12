locals {
  name_prefix = "${var.app_name}-${var.environment}"

  # Aurora requires a DB subnet group spanning at least 2 AZs
  private_subnet_ids = module.networking.private_subnet_ids
  public_subnet_ids  = module.networking.public_subnet_ids
}

# ============================================================
# KMS — Customer Managed Key (CMK)
# Must be created before all other modules that use encryption
# ============================================================

resource "aws_kms_key" "main" {
  description             = "${local.name_prefix} — application CMK"
  deletion_window_in_days = 30
  enable_key_rotation     = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "EnableRootAccountAccess"
        Effect = "Allow"
        Principal = {
          AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root"
        }
        Action   = "kms:*"
        Resource = "*"
      },
      {
        Sid    = "AllowCloudWatchLogs"
        Effect = "Allow"
        Principal = {
          Service = "logs.${var.aws_region}.amazonaws.com"
        }
        Action = [
          "kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*",
          "kms:GenerateDataKey*", "kms:DescribeKey"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_kms_alias" "main" {
  name          = "alias/${local.name_prefix}-key"
  target_key_id = aws_kms_key.main.key_id
}

# ============================================================
# Data sources
# ============================================================

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

# ============================================================
# Networking
# ============================================================

module "networking" {
  source = "./modules/networking"

  name_prefix        = local.name_prefix
  vpc_cidr           = var.vpc_cidr
  availability_zones = var.availability_zones
}

# ============================================================
# Database — Aurora PostgreSQL Serverless v2 + RDS Proxy
# ============================================================

module "database" {
  source = "./modules/database"

  name_prefix                  = local.name_prefix
  vpc_id                       = module.networking.vpc_id
  private_subnet_ids           = local.private_subnet_ids
  lambda_security_group_id     = module.compute.lambda_security_group_id
  kms_key_arn                  = aws_kms_key.main.arn
  aurora_engine_version        = var.aurora_engine_version
  aurora_min_capacity          = var.aurora_min_capacity
  aurora_max_capacity          = var.aurora_max_capacity
  deletion_protection          = var.aurora_deletion_protection
  backup_retention_days        = var.aurora_backup_retention_days
}

# ============================================================
# Auth — Cognito User Pool
# ============================================================

module "auth" {
  source = "./modules/auth"

  name_prefix                      = local.name_prefix
  app_name                         = var.app_name
  domain_name                      = var.domain_name
  mfa_enabled                      = var.cognito_mfa_enabled
  token_validity_hours             = var.cognito_token_validity_hours
  refresh_token_validity_days      = var.cognito_refresh_token_validity_days
  kms_key_arn                      = aws_kms_key.main.arn
}

# ============================================================
# Compute — Lambda + API Gateway HTTP API v2
# ============================================================

module "compute" {
  source = "./modules/compute"

  name_prefix              = local.name_prefix
  aws_region               = var.aws_region
  vpc_id                   = module.networking.vpc_id
  private_subnet_ids       = local.private_subnet_ids
  kms_key_arn              = aws_kms_key.main.arn
  db_proxy_endpoint        = module.database.proxy_endpoint
  db_name                  = module.database.db_name
  db_secret_arn            = module.database.db_secret_arn
  cognito_user_pool_id     = module.auth.user_pool_id
  cognito_user_pool_arn    = module.auth.user_pool_arn
  lambda_runtime           = var.lambda_runtime
  lambda_memory_mb         = var.lambda_memory_mb
  lambda_timeout_seconds   = var.lambda_timeout_seconds
}

# ============================================================
# Frontend — S3 + CloudFront + WAF + ACM + Route 53
# ============================================================

module "frontend" {
  source = "./modules/frontend"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  name_prefix          = local.name_prefix
  domain_name          = var.domain_name
  route53_zone_id      = var.route53_zone_id
  api_gateway_url      = module.compute.api_gateway_url
  waf_rate_limit       = var.waf_rate_limit
  enable_managed_rules = var.waf_enable_managed_rules
  kms_key_arn          = aws_kms_key.main.arn
}

# ============================================================
# Migration S3 bucket (pg_dump artifacts)
# ============================================================

resource "random_id" "migration_bucket_suffix" {
  byte_length = 4
}

locals {
  migration_bucket_name = var.migration_s3_bucket_name != "" ? var.migration_s3_bucket_name : "${local.name_prefix}-migration-${random_id.migration_bucket_suffix.hex}"
}

resource "aws_s3_bucket" "migration" {
  bucket        = local.migration_bucket_name
  force_destroy = true # Migration bucket can be destroyed; dump files are transient
}

resource "aws_s3_bucket_server_side_encryption_configuration" "migration" {
  bucket = aws_s3_bucket.migration.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.main.arn
    }
  }
}

resource "aws_s3_bucket_public_access_block" "migration" {
  bucket                  = aws_s3_bucket.migration.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "migration" {
  bucket = aws_s3_bucket.migration.id

  rule {
    id     = "expire-dump-files"
    status = "Enabled"

    expiration {
      days = 7 # Migration dumps expire after 7 days — do not leave sensitive DB exports indefinitely
    }
  }
}
