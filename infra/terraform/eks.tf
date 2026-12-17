# ============================================================
# Amazon EKS Cluster (Control Plane HA 3 AZs + Managed Node Groups)
# ============================================================
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "~> 20.24"

  cluster_name    = "${local.name_prefix}-eks"
  cluster_version = var.eks_cluster_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Cho phép kubectl từ máy local (trên Enterprise thật có thể giới hạn IP công ty)
  cluster_endpoint_public_access  = true
  cluster_endpoint_private_access = true

  # Cấp quyền admin EKS cho IAM user/role đang chạy terraform apply
  enable_cluster_creator_admin_permissions = true

  # Bật OIDC Provider để các Pod dùng IRSA (External Secrets, EBS CSI, ALB Controller)
  enable_irsa = true

  # Các Add-on chuẩn của EKS
  cluster_addons = {
    coredns = {
      most_recent = true
    }
    kube-proxy = {
      most_recent = true
    }
    vpc-cni = {
      most_recent = true
    }
    aws-ebs-csi-driver = {
      most_recent              = true
      service_account_role_arn = module.ebs_csi_irsa.iam_role_arn
    }
  }

  # 2 Node Groups tách biệt (chuẩn Production HA tối ưu chi phí)
  eks_managed_node_groups = {
    # Nhóm 1: On-Demand ổn định (chạy CoreDNS, ArgoCD, External Secrets, Ingress)
    system = {
      name           = "system-ondemand"
      instance_types = var.eks_system_instance_types
      capacity_type  = "ON_DEMAND"

      min_size     = 1
      max_size     = 2
      desired_size = 1

      disk_size = 30
      labels = {
        role = "system"
      }
    }

    # Nhóm 2: Spot đa dạng instance (chạy Microservices, Kong, Monitoring)
    workload = {
      name           = "workload-spot"
      instance_types = var.eks_workload_instance_types
      capacity_type  = "SPOT"

      min_size     = 2
      max_size     = 5
      desired_size = 2

      disk_size = 50
      labels = {
        role = "workload"
      }
    }
  }
}

# IAM Role (IRSA) cho AWS EBS CSI Driver để EKS tự tạo ổ cứng gp3
module "ebs_csi_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts-eks"
  version = "~> 5.44"

  role_name             = "${local.name_prefix}-ebs-csi-driver"
  attach_ebs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }
}
