# ============================================================
# Amazon RDS PostgreSQL Multi-AZ HA (Primary + Standby 2 AZs)
# ============================================================
resource "random_password" "rds_password" {
  length  = 24
  special = false # Tránh ký tự đặc biệt gây lỗi URL encoding trong DATABASE_URL
}

module "rds" {
  source  = "terraform-aws-modules/rds/aws"
  version = "~> 6.9"

  identifier = "${local.name_prefix}-postgres"

  engine               = "postgres"
  engine_version       = "15"
  family               = "postgres15"
  major_engine_version = "15"
  instance_class       = var.rds_instance_class

  allocated_storage     = 20
  max_allocated_storage = 50
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name  = var.rds_db_name
  username = var.rds_username
  password = random_password.rds_password.result
  port     = 5432

  # Không dùng RDS managed secret vì chúng ta tự gom vào 1 Secret chung cho ESO
  manage_master_user_password = false

  # HA: Tự động tạo Standby ở AZ khác, đồng bộ dữ liệu synchronous, failover < 60s
  multi_az = var.rds_multi_az

  # Đặt trong Private Database Subnets (không có Public IP)
  db_subnet_group_name   = module.vpc.database_subnet_group_name
  vpc_security_group_ids = [aws_security_group.rds.id]
  publicly_accessible    = false

  # Backup & Maintenance
  backup_retention_period = 7
  deletion_protection     = false # Để false khi thực hành để chạy terraform destroy dễ dàng
  skip_final_snapshot     = true  # Trên Production thật của công ty hãy đổi thành false!

  # Bắt buộc kết nối TLS/SSL (rds.force_ssl và max_connections là static parameter → bắt buộc pending-reboot)
  parameters = [
    {
      name         = "rds.force_ssl"
      value        = "1"
      apply_method = "pending-reboot"
    },
    {
      name         = "max_connections"
      value        = "300"
      apply_method = "pending-reboot"
    }
  ]
}
