terraform {
  required_version = ">= 1.6.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.65"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Khi mới thực hành, Terraform lưu state ở file local (terraform.tfstate).
  # Trên Production thật của team, bỏ comment block backend "s3" bên dưới sau khi tạo S3 bucket:
  # backend "s3" {
  #   bucket       = "banking-prod-tfstate-<account-id>"
  #   key          = "prod/terraform.tfstate"
  #   region       = "ap-southeast-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = var.project_name
      Environment = var.environment
      ManagedBy   = "Terraform"
    }
  }
}

data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" {
  state = "available"
}
