# ============================================================
# Security Groups
# ============================================================

resource "aws_security_group" "aurora" {
  name        = "${var.name_prefix}-aurora-sg"
  description = "Aurora PostgreSQL — only RDS Proxy can connect"
  vpc_id      = var.vpc_id

  ingress {
    description     = "PostgreSQL from RDS Proxy"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.rds_proxy.id]
  }

  egress {
    description = "Deny all outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = []
    # Aurora cluster nodes do not need outbound internet access
  }

  tags = { Name = "${var.name_prefix}-aurora-sg" }
}

resource "aws_security_group" "rds_proxy" {
  name        = "${var.name_prefix}-rds-proxy-sg"
  description = "RDS Proxy — only Lambda can connect"
  vpc_id      = var.vpc_id

  ingress {
    description     = "PostgreSQL from Lambda"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [var.lambda_security_group_id]
  }

  egress {
    description     = "PostgreSQL to Aurora"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.aurora.id]
  }

  tags = { Name = "${var.name_prefix}-rds-proxy-sg" }
}

# ============================================================
# Secrets Manager — Aurora master credentials
# ============================================================

resource "random_password" "db_password" {
  length           = 32
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
  # Excludes @ / \ " ' which break psql connection strings
}

resource "aws_secretsmanager_secret" "db_credentials" {
  name        = "${var.name_prefix}/aurora/master-credentials"
  description = "Aurora PostgreSQL master credentials"
  kms_key_id  = var.kms_key_arn

  recovery_window_in_days = 7
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id

  secret_string = jsonencode({
    username             = "dbadmin"
    password             = random_password.db_password.result
    engine               = "postgres"
    host                 = aws_rds_cluster.main.endpoint
    port                 = 5432
    dbname               = var.db_name
    dbInstanceIdentifier = aws_rds_cluster.main.cluster_identifier
  })
}

# ============================================================
# Aurora PostgreSQL Serverless v2
# ============================================================

resource "aws_db_subnet_group" "main" {
  name        = "${var.name_prefix}-db-subnet-group"
  subnet_ids  = var.private_subnet_ids
  description = "Private subnets for Aurora cluster — no public access"
}

resource "aws_rds_cluster" "main" {
  cluster_identifier      = "${var.name_prefix}-aurora-cluster"
  engine                  = "aurora-postgresql"
  engine_version          = var.aurora_engine_version
  engine_mode             = "provisioned" # Serverless v2 uses 'provisioned' mode with scaling config
  database_name           = var.db_name
  master_username         = "dbadmin"
  master_password         = random_password.db_password.result
  db_subnet_group_name    = aws_db_subnet_group.main.name
  vpc_security_group_ids  = [aws_security_group.aurora.id]
  skip_final_snapshot     = false
  final_snapshot_identifier = "${var.name_prefix}-final-snapshot"
  deletion_protection     = var.deletion_protection
  backup_retention_period = var.backup_retention_days
  preferred_backup_window = "03:00-04:00" # UTC — off-peak for US East

  # Encryption at rest with CMK
  storage_encrypted = true
  kms_key_id        = var.kms_key_arn

  # Enhanced monitoring + CloudWatch logs
  enabled_cloudwatch_logs_exports = ["postgresql"]

  serverlessv2_scaling_configuration {
    min_capacity = var.aurora_min_capacity
    max_capacity = var.aurora_max_capacity
  }

  lifecycle {
    ignore_changes = [master_password] # Managed via Secrets Manager rotation
  }
}

resource "aws_rds_cluster_instance" "main" {
  count              = 1 # Start with 1 writer; add read replica when read throughput requires it
  identifier         = "${var.name_prefix}-aurora-instance-${count.index}"
  cluster_identifier = aws_rds_cluster.main.id
  instance_class     = "db.serverless" # Required for Serverless v2
  engine             = aws_rds_cluster.main.engine
  engine_version     = aws_rds_cluster.main.engine_version

  performance_insights_enabled          = true
  performance_insights_kms_key_id       = var.kms_key_arn
  performance_insights_retention_period = 7
  monitoring_interval                   = 60 # Enhanced monitoring every 60s
}

# ============================================================
# RDS Proxy — connection pooling for Lambda
# ============================================================

resource "aws_iam_role" "rds_proxy" {
  name = "${var.name_prefix}-rds-proxy-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "rds.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "rds_proxy" {
  role = aws_iam_role.rds_proxy.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_secretsmanager_secret.db_credentials.arn
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Decrypt"]
        Resource = var.kms_key_arn
        Condition = {
          StringEquals = { "kms:ViaService" = "secretsmanager.${data.aws_region.current.name}.amazonaws.com" }
        }
      }
    ]
  })
}

data "aws_region" "current" {}

resource "aws_db_proxy" "main" {
  name                   = "${var.name_prefix}-rds-proxy"
  debug_logging          = false
  engine_family          = "POSTGRESQL"
  idle_client_timeout    = 1800 # 30 min — Lambda invocations can be far apart
  require_tls            = true
  role_arn               = aws_iam_role.rds_proxy.arn
  vpc_security_group_ids = [aws_security_group.rds_proxy.id]
  vpc_subnet_ids         = var.private_subnet_ids

  auth {
    auth_scheme = "SECRETS"
    description = "Aurora master credentials"
    iam_auth    = "DISABLED" # Use Secrets Manager auth; IAM auth requires RDS SDK calls
    secret_arn  = aws_secretsmanager_secret.db_credentials.arn
  }
}

resource "aws_db_proxy_default_target_group" "main" {
  db_proxy_name = aws_db_proxy.main.name

  connection_pool_config {
    connection_borrow_timeout    = 120  # Seconds to wait for a connection from pool
    max_connections_percent      = 90
    max_idle_connections_percent = 50
  }
}

resource "aws_db_proxy_target" "main" {
  db_cluster_identifier = aws_rds_cluster.main.cluster_identifier
  db_proxy_name         = aws_db_proxy.main.name
  target_group_name     = aws_db_proxy_default_target_group.main.name
}
