variable "name_prefix"           { type = string }
variable "domain_name"           { type = string }
variable "route53_zone_id"       { type = string }
variable "kms_key_arn"           { type = string }
variable "api_gateway_url"       { type = string }
variable "waf_rate_limit"        { type = number }
variable "waf_enable_managed_rules" { type = bool }
