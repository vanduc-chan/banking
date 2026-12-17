# ============================================================
# VPC 3-Tier Multi-AZ (Public + Private App + Private Data)
# ============================================================
locals {
  name_prefix = "${var.project_name}-${var.environment}"
  azs         = slice(data.aws_availability_zones.available.names, 0, 3)
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 5.13"

  name = "${local.name_prefix}-vpc"
  cidr = var.vpc_cidr
  azs  = local.azs

  # 3 Public Subnets (cho AWS NLB & NAT Gateway)
  public_subnets = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]

  # 3 Private App Subnets (cho EKS Worker Nodes)
  private_subnets = ["10.0.11.0/24", "10.0.12.0/24", "10.0.13.0/24"]

  # 3 Private Data Subnets (cho RDS, ElastiCache, Amazon MQ — tách biệt hoàn toàn)
  database_subnets                   = ["10.0.21.0/24", "10.0.22.0/24", "10.0.23.0/24"]
  create_database_subnet_group       = true
  create_database_subnet_route_table = true

  enable_dns_hostnames = true
  enable_dns_support   = true

  # NAT Gateway cho Private Subnets ra internet (pull image, update)
  enable_nat_gateway     = true
  single_nat_gateway     = var.single_nat_gateway
  one_nat_gateway_per_az = !var.single_nat_gateway

  # Tag bắt buộc để AWS Load Balancer Controller & EKS tự nhận diện Subnet
  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = 1
    "kubernetes.io/cluster/${local.name_prefix}-eks" = "shared"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = 1
    "kubernetes.io/cluster/${local.name_prefix}-eks" = "shared"
  }
}
