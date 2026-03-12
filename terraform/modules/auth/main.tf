# ============================================================
# Cognito User Pool
# ============================================================

resource "aws_cognito_user_pool" "main" {
  name = "${var.name_prefix}-user-pool"

  # Password policy — reasonable defaults for a trading platform
  password_policy {
    minimum_length                   = 10
    require_lowercase                = true
    require_numbers                  = true
    require_symbols                  = true
    require_uppercase                = true
    temporary_password_validity_days = 7
  }

  # Allow email-based sign-in (mirrors Supabase default)
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  # Account recovery via email
  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email_first"
      priority = 1
    }
  }

  # MFA (optional — enabled for production trading platforms)
  mfa_configuration = var.mfa_enabled ? "OPTIONAL" : "OFF"

  dynamic "software_token_mfa_configuration" {
    for_each = var.mfa_enabled ? [1] : []
    content {
      enabled = true
    }
  }

  # User attributes — keep minimal, match Supabase user_metadata columns
  schema {
    name                = "email"
    attribute_data_type = "String"
    required            = true
    mutable             = true

    string_attribute_constraints {
      min_length = 5
      max_length = 254
    }
  }

  # Email configuration (SES for production to avoid Cognito quotas)
  email_configuration {
    email_sending_account = "COGNITO_DEFAULT"
    # Switch to DEVELOPER + SES ARN for production sends > 50/day
  }

  # Token validity
  user_pool_add_ons {
    advanced_security_mode = "AUDIT" # ENFORCED for stricter protection on financial data
  }

  tags = { Name = "${var.name_prefix}-user-pool" }
}

# ============================================================
# Cognito User Pool Client (app client for the React SPA)
# ============================================================

resource "aws_cognito_user_pool_client" "spa" {
  name         = "${var.name_prefix}-spa-client"
  user_pool_id = aws_cognito_user_pool.main.id

  # SPA uses Authorization Code + PKCE — no client secret (public client)
  generate_secret = false

  explicit_auth_flows = [
    "ALLOW_USER_PASSWORD_AUTH",   # Direct username/password for migration compatibility
    "ALLOW_USER_SRP_AUTH",        # Preferred for production (SRP = no password over wire)
    "ALLOW_REFRESH_TOKEN_AUTH",
  ]

  # Token validity
  access_token_validity  = var.token_validity_hours
  id_token_validity      = var.token_validity_hours
  refresh_token_validity = var.refresh_token_validity_days

  token_validity_units {
    access_token  = "hours"
    id_token      = "hours"
    refresh_token = "days"
  }

  # OAuth 2.0 settings (for hosted UI / social login expansion)
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["email", "openid", "profile"]
  callback_urls                        = ["https://${var.domain_name}/callback", "http://localhost:5173/callback"]
  logout_urls                          = ["https://${var.domain_name}", "http://localhost:5173"]

  supported_identity_providers = ["COGNITO"]

  prevent_user_existence_errors = "ENABLED" # Don't reveal whether email exists (security)

  read_attributes  = ["email", "email_verified", "name", "updated_at"]
  write_attributes = ["email", "name"]
}

# ============================================================
# Cognito Domain (required for hosted UI)
# ============================================================

resource "aws_cognito_user_pool_domain" "main" {
  domain       = "${var.name_prefix}-auth"
  user_pool_id = aws_cognito_user_pool.main.id
}
