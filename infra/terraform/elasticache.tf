# ============================================================
# Amazon ElastiCache for Redis — Multi-AZ HA + Automatic Failover
# ============================================================
resource "random_password" "redis_auth_token" {
  length  = 32
  special = false # Alphanumeric an toàn cho rediss://:TOKEN@host:6379/0
}

resource "aws_elasticache_subnet_group" "redis" {
  name       = "${local.name_prefix}-redis-subnet-group"
  subnet_ids = module.vpc.database_subnets
}

resource "aws_elasticache_replication_group" "redis" {
  replication_group_id = "${local.name_prefix}-redis"
  description          = "Banking Production Redis Multi-AZ HA"

  engine               = "redis"
  engine_version       = "7.1"
  node_type            = var.redis_node_type
  port                 = 6379
  parameter_group_name = "default.redis7"

  # Multi-AZ HA: 1 Primary + 1 Replica ở 2 AZ khác nhau, tự động failover
  num_cache_clusters         = var.redis_num_cache_clusters
  automatic_failover_enabled = var.redis_num_cache_clusters >= 2
  multi_az_enabled           = var.redis_num_cache_clusters >= 2

  subnet_group_name  = aws_elasticache_subnet_group.redis.name
  security_group_ids = [aws_security_group.redis.id]

  # Bảo mật chuẩn Production: mã hóa đường truyền (TLS rediss://) + mã hóa ổ đĩa + AUTH token
  transit_encryption_enabled = true
  at_rest_encryption_enabled = true
  auth_token                 = random_password.redis_auth_token.result

  auto_minor_version_upgrade = true
  snapshot_retention_limit   = 1
}
