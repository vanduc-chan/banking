# ============================================================
# 1. Amazon ECR — 6 Private Repositories cho Banking Microservices
# ============================================================
locals {
  ecr_services = [
    "auth-service",
    "account-service",
    "transfer-service",
    "notification-service",
    "frontend",
    "api-producer",
  ]
}

resource "aws_ecr_repository" "services" {
  for_each = toset(local.ecr_services)

  name                 = "${var.project_name}/${each.value}"
  image_tag_mutability = "MUTABLE"
  force_delete         = true # Giúp terraform destroy xóa sạch kể cả khi còn image

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

# Tự động giữ tối đa 10 image gần nhất mỗi repo để tiết kiệm chi phí lưu trữ
resource "aws_ecr_lifecycle_policy" "services" {
  for_each   = aws_ecr_repository.services
  repository = each.value.name

  policy = jsonencode({
    rules = [
      {
        rulePriority = 1
        description  = "Keep last 10 images"
        selection = {
          tagStatus   = "any"
          countType   = "imageCountMoreThan"
          countNumber = 10
        }
        action = {
          type = "expire"
        }
      }
    ]
  })
}

# ============================================================
# 2. AWS Secrets Manager — Lưu toàn bộ Connection Strings an toàn
# ============================================================
resource "aws_secretsmanager_secret" "app_secrets" {
  name                    = "${var.project_name}/${var.environment}/app-secrets"
  description             = "Database, Redis, RabbitMQ connection strings for Banking Microservices"
  recovery_window_in_days = 0 # Xóa ngay khi terraform destroy (trên Prod thật nên để 7-30 ngày)
}

locals {
  # Chuẩn TLS cho toàn bộ Full AWS Managed Services
  database_url = "postgresql://${var.rds_username}:${random_password.rds_password.result}@${module.rds.db_instance_address}:5432/${var.rds_db_name}?sslmode=require"
  redis_url    = "rediss://:${random_password.redis_auth_token.result}@${aws_elasticache_replication_group.redis.primary_endpoint_address}:6379/0"
  rabbitmq_url = var.enable_amazon_mq ? replace(
    aws_mq_broker.rabbitmq[0].instances[0].endpoints[0],
    "amqps://",
    "amqps://banking:${random_password.mq_password[0].result}@"
  ) : ""
}

resource "aws_secretsmanager_secret_version" "app_secrets" {
  secret_id = aws_secretsmanager_secret.app_secrets.id
  secret_string = jsonencode({
    DATABASE_URL = local.database_url
    REDIS_URL    = local.redis_url
    RABBITMQ_URL = local.rabbitmq_url
    PG_HOST      = module.rds.db_instance_address
    PG_USER      = var.rds_username
    PG_PASSWORD  = random_password.rds_password.result
    PG_DB        = var.rds_db_name
  })
}

# ============================================================
# 3. IAM Role (IRSA) cho External Secrets Operator (ESO) trên EKS
# ============================================================
resource "aws_iam_policy" "eso_secrets_read" {
  name        = "${local.name_prefix}-eso-secrets-read"
  description = "Allow External Secrets Operator to read banking secrets"

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "secretsmanager:GetSecretValue",
          "secretsmanager:DescribeSecret"
        ]
        Resource = [aws_secretsmanager_secret.app_secrets.arn]
      }
    ]
  })
}

module "eso_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.44"

  role_name = "${local.name_prefix}-external-secrets"

  role_policy_arns = {
    secrets_read = aws_iam_policy.eso_secrets_read.arn
  }

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["banking:banking-eso-sa", "external-secrets:external-secrets"]
    }
  }
}

# ============================================================
# 4. GitHub Actions OIDC Provider & IAM Role (Push ECR không cần Access Key)
# ============================================================
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1", "1c58a3a8518e8759bf075b76b750d4f2df264fcd"]
}

resource "aws_iam_role" "github_actions_ecr" {
  name = "${local.name_prefix}-github-actions-ecr"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Principal = {
          Federated = aws_iam_openid_connect_provider.github.arn
        }
        Action = "sts:AssumeRoleWithWebIdentity"
        Condition = {
          StringEquals = {
            "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          }
          StringLike = {
            "token.actions.githubusercontent.com:sub" = [
              "repo:${var.github_repo}:*",
              "repo:${split("/", var.github_repo)[0]}@*/${split("/", var.github_repo)[1]}@*:*"
            ]
          }
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "github_actions_ecr" {
  role       = aws_iam_role.github_actions_ecr.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryPowerUser"
}
