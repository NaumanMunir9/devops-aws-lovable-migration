output "cluster_endpoint" { value = aws_rds_cluster.main.endpoint       sensitive = true }
output "proxy_endpoint"   { value = aws_db_proxy.main.endpoint          sensitive = true }
output "db_name"          { value = aws_rds_cluster.main.database_name }
output "db_secret_arn"    { value = aws_secretsmanager_secret.db_credentials.arn }
output "aurora_sg_id"     { value = aws_security_group.aurora.id }
