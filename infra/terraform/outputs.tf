output "vpc_id" {
  description = "ID của VPC"
  value       = module.vpc.vpc_id
}

output "eks_cluster_name" {
  description = "Tên cụm Amazon EKS"
  value       = module.eks.cluster_name
}

output "eks_configure_kubectl" {
  description = "Lệnh kết nối kubectl vào cụm EKS"
  value       = "aws eks update-kubeconfig --region ${var.aws_region} --name ${module.eks.cluster_name}"
}

output "rds_endpoint" {
  description = "Hostname của Amazon RDS PostgreSQL Multi-AZ"
  value       = module.rds.db_instance_address
}

output "redis_primary_endpoint" {
  description = "Primary Endpoint của Amazon ElastiCache Redis Multi-AZ"
  value       = aws_elasticache_replication_group.redis.primary_endpoint_address
}

output "amazon_mq_endpoint" {
  description = "AMQPS Endpoint của Amazon MQ RabbitMQ"
  value       = var.enable_amazon_mq ? aws_mq_broker.rabbitmq[0].instances[0].endpoints[0] : "disabled"
}

output "ecr_repository_urls" {
  description = "URL của 6 Amazon ECR Repositories"
  value       = { for k, v in aws_ecr_repository.services : k => v.repository_url }
}

output "secrets_manager_secret_name" {
  description = "Tên Secret trên AWS Secrets Manager (chứa DATABASE_URL, REDIS_URL, RABBITMQ_URL)"
  value       = aws_secretsmanager_secret.app_secrets.name
}

output "eso_irsa_role_arn" {
  description = "IAM Role ARN gắn vào ServiceAccount của External Secrets Operator"
  value       = module.eso_irsa.iam_role_arn
}

output "github_actions_role_arn" {
  description = "IAM Role ARN dán vào GitHub Repository Secret 'AWS_ROLE_ARN'"
  value       = aws_iam_role.github_actions_ecr.arn
}

output "reverse_proxy_public_ip" {
  description = "Public IP cố định của EC2 Reverse Proxy (truy cập web Banking tại http://<IP>)"
  value       = aws_eip.proxy.public_ip
}

output "banking_web_url" {
  description = "URL truy cập Web Banking qua EC2 Reverse Proxy"
  value       = "http://${aws_eip.proxy.public_ip}"
}
