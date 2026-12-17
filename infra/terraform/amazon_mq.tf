# ============================================================
# Amazon MQ for RabbitMQ (Dùng cho V3 / Phase 8)
# Lưu ý: Amazon MQ BẮT BUỘC dùng AMQPS (TLS) trên cổng 5671
# ============================================================
resource "random_password" "mq_password" {
  count   = var.enable_amazon_mq ? 1 : 0
  length  = 24
  special = false
}

resource "aws_mq_broker" "rabbitmq" {
  count = var.enable_amazon_mq ? 1 : 0

  broker_name        = "${local.name_prefix}-rabbitmq"
  engine_type        = "RabbitMQ"
  engine_version     = "3.13"
  host_instance_type = var.mq_host_instance_type
  deployment_mode    = var.mq_deployment_mode

  # Đặt trong Private Data Subnets (SINGLE_INSTANCE nhận 1 subnet; CLUSTER_MULTI_AZ nhận >= 2 subnets)
  publicly_accessible = false
  subnet_ids          = var.mq_deployment_mode == "SINGLE_INSTANCE" ? [module.vpc.database_subnets[0]] : slice(module.vpc.database_subnets, 0, 2)
  security_groups     = [aws_security_group.mq[0].id]

  auto_minor_version_upgrade = true

  user {
    username = "banking"
    password = random_password.mq_password[0].result
  }

  logs {
    general = true
  }
}
