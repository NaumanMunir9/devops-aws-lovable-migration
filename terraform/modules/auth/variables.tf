variable "name_prefix"                     { type = string }
variable "app_name"                         { type = string }
variable "domain_name"                      { type = string }
variable "mfa_enabled"                      { type = bool }
variable "token_validity_hours"             { type = number }
variable "refresh_token_validity_days"      { type = number }
variable "kms_key_arn"                      { type = string }
