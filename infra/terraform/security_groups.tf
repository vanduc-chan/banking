# ============================================================
# Security Groups — Nguyên tắc Least Privilege (SG Chaining)
# Chỉ cho phép EKS Worker Nodes truy cập Data Layer
# ============================================================

# 1. Security Group cho Amazon RDS PostgreSQL (Port 5432)
resource "aws_security_group" "rds" {
  name        = "${local.name_prefix}-rds-sg"
  description = "Allow PostgreSQL 5432 ONLY from EKS Worker Nodes"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "PostgreSQL from EKS Nodes"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [module.eks.node_security_group_id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 2. Security Group cho Amazon ElastiCache Redis (Port 6379)
resource "aws_security_group" "redis" {
  name        = "${local.name_prefix}-redis-sg"
  description = "Allow Redis 6379 ONLY from EKS Worker Nodes"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "Redis TLS from EKS Nodes"
    from_port       = 6379
    to_port         = 6379
    protocol        = "tcp"
    security_groups = [module.eks.node_security_group_id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 3. Security Group cho Amazon MQ RabbitMQ (Port 5671 AMQPS)
resource "aws_security_group" "mq" {
  count       = var.enable_amazon_mq ? 1 : 0
  name        = "${local.name_prefix}-mq-sg"
  description = "Allow AMQPS 5671 ONLY from EKS Worker Nodes"
  vpc_id      = module.vpc.vpc_id

  ingress {
    description     = "AMQPS from EKS Nodes"
    from_port       = 5671
    to_port         = 5671
    protocol        = "tcp"
    security_groups = [module.eks.node_security_group_id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
