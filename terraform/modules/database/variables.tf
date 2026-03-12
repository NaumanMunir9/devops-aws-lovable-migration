variable "name_prefix"               { type = string }
variable "vpc_id"                    { type = string }
variable "private_subnet_ids"        { type = list(string) }
variable "lambda_security_group_id"  { type = string }
variable "kms_key_arn"               { type = string }
variable "aurora_engine_version"     { type = string }
variable "aurora_min_capacity"       { type = number }
variable "aurora_max_capacity"       { type = number }
variable "deletion_protection"       { type = bool }
variable "backup_retention_days"     { type = number }
variable "db_name" {
  type    = string
  default = "appdb"
}
