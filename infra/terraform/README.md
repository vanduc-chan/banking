# Dựng Hạ Tầng Full AWS Managed HA Bằng Terraform (Cho Người Mới)

Thư mục này chứa toàn bộ mã nguồn Infrastructure as Code (IaC) bằng **Terraform** để tự động tạo trọn bộ hạ tầng Production HA trên AWS chỉ trong ~20 phút:
- **VPC 3-Tier Multi-AZ** (Public / Private App / Private Data Subnets + NAT Gateway)
- **Amazon EKS 1.31** (Control Plane HA 3 AZs + 2 Node Groups: `system-ondemand` + `workload-spot` + EBS CSI Driver + OIDC)
- **Amazon RDS PostgreSQL 15 Multi-AZ** (Primary + Standby 2 AZs, bắt buộc SSL, mã hóa ổ đĩa)
- **Amazon ElastiCache Redis 7.1 Multi-AZ** (Replication Group + Automatic Failover + TLS `rediss://` + AUTH token)
- **Amazon MQ for RabbitMQ 3.13** (AMQPS TLS 5671 — có thể bật/tắt cho V2/V3)
- **Amazon ECR** (6 repositories + scan on push + lifecycle giữ 10 bản)
- **AWS Secrets Manager** (tự động sinh mật khẩu ngẫu nhiên & đóng gói sẵn `DATABASE_URL`, `REDIS_URL`, `RABBITMQ_URL`)
- **IAM OIDC Roles** cho **GitHub Actions** (push ECR không cần Access Key) và **External Secrets Operator (IRSA)**.

---

## Bước 1: Cài đặt công cụ trên máy Windows/Mac/Linux

1. **AWS CLI v2**: Tải từ [docs.aws.amazon.com/cli](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html)
   - Kiểm tra: `aws --version`
   - Đăng nhập bằng IAM User có quyền Administrator (tránh dùng Root Account):
     ```bash
     aws configure
     # Nhập Access Key ID, Secret Access Key, Region: ap-southeast-1, Output: json
     aws sts get-caller-identity
     ```
2. **Terraform (>= 1.6)**:
   - Windows (PowerShell): `winget install Hashicorp.Terraform`
   - Mac: `brew install terraform`
   - Kiểm tra: `terraform -version`
3. **kubectl & Helm**:
   - Windows: `winget install Kubernetes.kubectl Helm.Helm`

---

## Bước 2: Cấu hình file biến `terraform.tfvars`

```bash
cd infra/terraform
cp terraform.tfvars.example terraform.tfvars
```

Mở `terraform.tfvars` và sửa dòng quan trọng nhất:
```hcl
github_repo = "ten-github-cua-ban/banking-demo"
```
*(Nếu chỉ muốn chạy bản **V2** không dùng RabbitMQ để tiết kiệm thêm chi phí, đổi `enable_amazon_mq = false`.)*

---

## Bước 3: Khởi tạo & Triển khai Hạ tầng

```bash
# 1. Tải các provider AWS & module chính thức
terraform init

# 2. Xem trước danh sách tài nguyên AWS sẽ được tạo (KHÔNG tốn tiền)
terraform plan

# 3. Tạo toàn bộ hạ tầng trên AWS (mất khoảng 18 - 25 phút vì EKS + RDS Multi-AZ + ElastiCache)
terraform apply
# Gõ "yes" khi được hỏi xác nhận
```

> **Lưu ý nếu gặp lỗi `EntityAlreadyExists` ở `aws_iam_openid_connect_provider.github`:**  
> Nghĩa là tài khoản AWS của bạn trước đó đã tạo sẵn GitHub OIDC Provider. Bạn chỉ cần import nó vào Terraform state:
> ```bash
> terraform import aws_iam_openid_connect_provider.github arn:aws:iam::<AWS_ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com
> terraform apply
> ```

---

## Bước 4: Kết nối `kubectl` & Lấy thông tin Output

Sau khi `terraform apply` báo `Apply complete!`:

```bash
# Xem tất cả outputs (ECR URLs, RDS endpoint, Redis endpoint, IAM Role ARNs)
terraform output

# Chạy lệnh kết nối kubectl vào EKS
aws eks update-kubeconfig --region ap-southeast-1 --name banking-prod-eks

# Kiểm tra các Worker Nodes đang chạy ở nhiều AZ khác nhau
kubectl get nodes -L topology.kubernetes.io/zone,role
```

Lưu lại 2 giá trị quan trọng từ `terraform output`:
1. `github_actions_role_arn` → dán vào GitHub Repo **Settings → Secrets → `AWS_ROLE_ARN`**.
2. `eso_irsa_role_arn` → dùng khi cài **External Secrets Operator** trên EKS để tự đồng bộ `DATABASE_URL`, `REDIS_URL`, `RABBITMQ_URL` từ AWS Secrets Manager.

---

## Bước 5: Dọn dẹp toàn bộ hạ tầng (BẮT BUỘC khi thực hành xong!)

> **QUAN TRỌNG:** Phải xóa hết LoadBalancer (Ingress) và PVC trong Kubernetes **TRƯỚC** khi chạy `terraform destroy`, nếu không AWS sẽ báo lỗi VPC còn phụ thuộc (`DependencyViolation`) và không xóa được!

```bash
# 1. Xóa Ingress/NLB và PVC trong EKS trước
kubectl delete ingress --all -A
helm uninstall ingress-nginx -n ingress-nginx || true
kubectl delete pvc --all -A

# Đợi ~2 phút để AWS giải phóng Network Load Balancer

# 2. Xóa toàn bộ hạ tầng AWS bằng 1 lệnh duy nhất
cd infra/terraform
terraform destroy
# Gõ "yes" để xác nhận
```

Sau khi `terraform destroy` xong, vào AWS Console kiểm tra mục **EC2 → Load Balancers**, **EC2 → Volumes**, **VPC → NAT Gateways**, **RDS**, **ElastiCache** để chắc chắn không còn tài nguyên nào sót lại.
