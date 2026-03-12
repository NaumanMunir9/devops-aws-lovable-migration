# ============================================================
# App endpoints — primary outputs for frontend configuration
# ============================================================

output "cloudfront_domain_name" {
  description = "CloudFront distribution domain (use this to verify before DNS cutover)"
  value       = module.frontend.cloudfront_domain_name
}

output "app_url" {
  description = "Application URL (custom domain after DNS cutover)"
  value       = "https://${var.domain_name}"
}

output "api_gateway_endpoint" {
  description = "API Gateway base URL — set as VITE_API_BASE_URL in frontend"
  value       = module.compute.api_gateway_url
}

# ============================================================
# Auth — Cognito
# ============================================================

output "cognito_user_pool_id" {
  description = "Cognito User Pool ID — set as VITE_COGNITO_USER_POOL_ID"
  value       = module.auth.user_pool_id
}

output "cognito_client_id" {
  description = "Cognito App Client ID — set as VITE_COGNITO_CLIENT_ID"
  value       = module.auth.client_id
}

output "cognito_domain" {
  description = "Cognito hosted UI domain (for OAuth flows)"
  value       = module.auth.cognito_domain
}

# ============================================================
# Database
# ============================================================

output "aurora_cluster_endpoint" {
  description = "Aurora cluster writer endpoint (use via RDS Proxy in production — not directly)"
  value       = module.database.cluster_endpoint
  sensitive   = true
}

output "rds_proxy_endpoint" {
  description = "RDS Proxy endpoint — connections from Lambda go here"
  value       = module.database.proxy_endpoint
  sensitive   = true
}

output "db_secret_arn" {
  description = "Secrets Manager ARN containing Aurora credentials"
  value       = module.database.db_secret_arn
}

# ============================================================
# Migration
# ============================================================

output "migration_bucket_name" {
  description = "S3 bucket for pg_dump migration artifacts"
  value       = aws_s3_bucket.migration.id
}

# ============================================================
# Infrastructure
# ============================================================

output "vpc_id" {
  description = "VPC ID"
  value       = module.networking.vpc_id
}

output "kms_key_arn" {
  description = "KMS CMK ARN used for all encryption"
  value       = aws_kms_key.main.arn
}

output "aws_region" {
  description = "Deployment region"
  value       = var.aws_region
}

# Quick-reference block printed after apply
output "next_steps" {
  description = "Copy-paste instructions for next steps after terraform apply"
  value       = <<-EOT

    ============================================================
    NEXT STEPS
    ============================================================

    1. Set frontend environment variables (GitHub Actions Secrets or .env.production):
       VITE_AWS_REGION=${var.aws_region}
       VITE_COGNITO_USER_POOL_ID=${module.auth.user_pool_id}
       VITE_COGNITO_CLIENT_ID=${module.auth.client_id}
       VITE_API_BASE_URL=${module.compute.api_gateway_url}

    2. Run database migration:
       ./scripts/migrate-database.sh

    3. Test against CloudFront domain before DNS cutover:
       https://${module.frontend.cloudfront_domain_name}

    4. After validation, apply DNS cutover:
       terraform apply -target=module.frontend.aws_route53_record.app

    5. Verify at: https://${var.domain_name}
    ============================================================
  EOT
}
