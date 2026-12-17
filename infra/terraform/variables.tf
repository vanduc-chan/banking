 variable "aws_region" {
  description = "AWS Region triển khai (Singapore gần Việt Nam nhất)"
  type        = string
  default     = "ap-southeast-1"
}

variable "project_name" {
  description = "Tên dự án dùng làm prefix cho toàn bộ tài nguyên AWS"
  type        = string
  default     = "banking"
}

variable "environment" {
  description = "Môi trường (prod / staging / dev)"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  description = "Dải IP CIDR của VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "single_nat_gateway" {
  description = "true = 1 NAT Gateway (tiết kiệm ~$65/tháng trong gói $200); false = 3 NAT Gateway (Multi-AZ NAT chuẩn Enterprise)"
  type        = bool
  default     = true
}

# ============================================================
# Amazon EKS
# ============================================================
variable "eks_cluster_version" {
  description = "Phiên bản Kubernetes trên Amazon EKS"
  type        = string
  default     = "1.31"
}

variable "eks_system_instance_types" {
  description = "Instance type cho Node Group On-Demand (chạy hệ thống CoreDNS, ArgoCD, Ingress)"
  type        = list(string)
  default     = ["t3.medium"]
}

variable "eks_workload_instance_types" {
  description = "Danh sách Instance types cho Node Group Spot (đa dạng để giảm rủi ro thu hồi Spot)"
  type        = list(string)
  default     = ["t3.large", "t3a.large", "m5.large"]
}

# ============================================================
# Amazon RDS PostgreSQL (Multi-AZ HA)
# ============================================================
variable "rds_instance_class" {
  description = "Cấu hình máy chủ RDS PostgreSQL (db.t4g.micro tiết kiệm nhất cho $200)"
  type        = string
  default     = "db.t4g.micro"
}

variable "rds_multi_az" {
  description = "Bật Multi-AZ HA cho RDS PostgreSQL (Primary + Standby ở 2 AZ khác nhau)"
  type        = bool
  default     = true
}

variable "rds_db_name" {
  description = "Tên database chính của Banking"
  type        = string
  default     = "banking"
}

variable "rds_username" {
  description = "Username master của RDS"
  type        = string
  default     = "banking"
}

# ============================================================
# Amazon ElastiCache Redis (Multi-AZ HA)
# ============================================================
variable "redis_node_type" {
  description = "Cấu hình node ElastiCache Redis"
  type        = string
  default     = "cache.t4g.micro"
}

variable "redis_num_cache_clusters" {
  description = "Số node Redis (>= 2 để bật Multi-AZ & Automatic Failover)"
  type        = number
  default     = 2
}

# ============================================================
# Amazon MQ for RabbitMQ (Dùng cho V3 / Phase 8)
# ============================================================
variable "enable_amazon_mq" {
  description = "true = tạo Amazon MQ RabbitMQ (cho V3/Phase 8); false = bỏ qua nếu chỉ chạy V2"
  type        = bool
  default     = true
}

variable "mq_deployment_mode" {
  description = "SINGLE_INSTANCE (hỗ trợ mq.t3.micro rẻ ~$0.67/ngày) hoặc CLUSTER_MULTI_AZ (bắt buộc mq.m5.large trở lên ~$16/ngày)"
  type        = string
  default     = "SINGLE_INSTANCE"
}

variable "mq_host_instance_type" {
  description = "Instance type cho Amazon MQ (mq.t3.micro cho SINGLE_INSTANCE; mq.m5.large cho CLUSTER_MULTI_AZ)"
  type        = string
  default     = "mq.t3.micro"
}

# ============================================================
# GitHub Actions OIDC (CI/CD không cần AWS Access Key tĩnh)
# ============================================================
variable "github_repo" {
  description = "Repo GitHub của bạn theo dạng 'owner/repo-name' (ví dụ: nguyenvana/banking-demo)"
  type        = string
  default     = "your-github-username/banking-demo"
}
