# 02. Hướng Dẫn Click-Ops Từng Bước Trên AWS Console (Cho Người Mới)

> Tài liệu này hướng dẫn bạn **tự tay bấm từng nút trên giao diện Web AWS Console** để dựng trọn bộ hạ tầng **Full AWS Managed HA** (giống hệt kiến trúc Terraform). Cách làm này rất phù hợp cho người mới để hiểu sâu bản chất từng dịch vụ AWS trước khi tự động hóa bằng Terraform.

> **Lưu ý trước khi bắt đầu:**  
> Nhìn góc trên bên phải AWS Console, chọn đúng Region **`Asia Pacific (Singapore) ap-southeast-1`** trước khi tạo bất kỳ tài nguyên nào!

---

## Phần 0: Cài cảnh báo ngân sách \$200 (Làm đầu tiên!)

1. Gõ **`Budgets`** trên thanh tìm kiếm AWS → chọn **AWS Budgets**.
2. Bấm **Create budget** → chọn **Use a template (simplified)** → **Monthly cost budget**.
3. Đặt tên: `banking-200-credit-guard`.
4. Nhập số tiền: **`180`** (USD).
5. Nhập **Email** của bạn → bấm **Create budget** (AWS tự gửi mail cảnh báo khi chạm 85% và 100%).

---

## Phần 1: Tạo VPC Multi-AZ (Dùng Wizard — 2 phút xong!)

1. Tìm **`VPC`** → chọn **VPC** → bấm nút cam **Create VPC**.
2. Chọn mục **`VPC and more`** *(rất tiện cho người mới vì AWS tự tạo Subnets, Route Tables, IGW, NAT Gateway cùng lúc)*.
3. Điền thông tin:
   - **Name tag auto-generation**: `banking-prod`
   - **IPv4 CIDR block**: `10.0.0.0/16`
   - **Number of Availability Zones (AZs)**: **`3`** (hoặc `2` tối thiểu cho HA)
   - **Number of public subnets**: **`3`**
   - **Number of private subnets**: **`3`**
   - **NAT gateways (\$)**: chọn **`In 1 AZ`** *(để tiết kiệm \$65/tháng trong gói \$200; trên production ngân hàng thật mới chọn `1 per AZ`)*.
   - **VPC endpoints**: chọn `None` (hoặc `S3 Gateway` miễn phí).
   - Giữ nguyên tích **Enable DNS hostnames** và **Enable DNS resolution**.
4. Bấm **Create VPC** → đợi ~2 phút cho đến khi toàn bộ dấu tích xanh hiện lên.

> **Ghi chú:** Để AWS Load Balancer tự nhận diện Subnet của EKS, vào mục **VPC → Subnets**, chọn từng **Public Subnet** → tab **Tags** → thêm tag `kubernetes.io/role/elb` = `1`. Với **Private Subnet**, thêm tag `kubernetes.io/role/internal-elb` = `1`.

---

## Phần 2: Tạo Amazon ECR (Kho chứa 6 Docker Images)

1. Tìm **`ECR`** → chọn **Elastic Container Registry** → menu trái chọn **Repositories** → bấm **Create repository**.
2. Tạo lần lượt **6 repositories** (chế độ **Private**):
   - `banking/auth-service`
   - `banking/account-service`
   - `banking/transfer-service`
   - `banking/notification-service`
   - `banking/frontend`
   - `banking/api-producer`
3. Với mỗi repo:
   - **Tag immutability**: `Mutable`
   - **Scan on push**: bật **`Enabled`** (tự quét lỗ hổng bảo mật mỗi khi push image).
   - **Encryption**: `AES-256`.
4. Bấm **Create repository**.

---

## Phần 3: Tạo Amazon EKS Cluster & Node Groups (HA)

### 3.1. Tạo IAM Roles cho EKS (Bắt buộc trước khi tạo Cluster)
1. Tìm **`IAM`** → menu trái chọn **Roles** → bấm **Create role**.
2. **Role 1 (EKS Cluster Role)**:
   - Trusted entity: **AWS service** → Use case: **`EKS - Cluster`**.
   - Policy mặc định: `AmazonEKSClusterPolicy` → Next.
   - Đặt tên: **`banking-eks-cluster-role`** → **Create role**.
3. **Role 2 (EKS Worker Node Role)**:
   - Bấm **Create role** → **AWS service** → Use case: **`EC2`**.
   - Tích chọn **3 policies**:
     - `AmazonEKSWorkerNodePolicy`
     - `AmazonEKS_CNI_Policy`
     - `AmazonEC2ContainerRegistryReadOnly` *(giúp EKS tự pull image từ ECR không cần secret)*
   - Đặt tên: **`banking-eks-node-role`** → **Create role**.

### 3.2. Tạo EKS Cluster
1. Tìm **`EKS`** → chọn **Elastic Kubernetes Service** → bấm **Add cluster → Create**.
2. **Step 1 — Configure cluster**:
   - Name: **`banking-prod-eks`**
   - Kubernetes version: **`1.31`**
   - Cluster IAM role: chọn **`banking-eks-cluster-role`**.
   - Cluster access → Authentication mode: **`EKS API and ConfigMap`**.
3. **Step 2 — Specify networking**:
   - VPC: chọn **`banking-prod-vpc`**.
   - Subnets: chọn **3 Private Subnets** (`banking-prod-subnet-private1/2/3`).
   - Cluster endpoint access: chọn **`Public and private`** (để bạn gõ `kubectl` được từ máy cá nhân).
4. **Step 3 — Configure observability**: giữ mặc định (tắt Control Plane logs để tiết kiệm CloudWatch).
5. **Step 4 — Select add-ons**: tích chọn:
   - `Amazon VPC CNI`
   - `CoreDNS`
   - `kube-proxy`
   - `Amazon EBS CSI Driver`
6. Bấm **Create** → đợi **~10–12 phút** đến khi Status chuyển sang **`Active`**.

### 3.3. Tạo Managed Node Groups (Máy chủ Worker chạy Pod)
Vào Cluster **`banking-prod-eks`** → tab **Compute** → bấm **Add node group**:

- **Node Group 1 (System On-Demand)**:
  - Name: `system-ondemand`, IAM Role: `banking-eks-node-role`.
  - Capacity type: **`On-Demand`**, Instance types: **`t3.medium`**, Disk: `30 GiB`.
  - Scaling: Desired `1`, Min `1`, Max `2`.
  - Subnets: chọn **3 Private Subnets** → **Create**.

- **Node Group 2 (Workload Spot — Tiết kiệm \$200 Credit)**:
  - Name: `workload-spot`, IAM Role: `banking-eks-node-role`.
  - Capacity type: **`Spot`**, Instance types: chọn cả 3 loại **`t3.large`**, **`t3a.large`**, **`m5.large`**.
  - Disk: `50 GiB`, Scaling: Desired `2`, Min `2`, Max `5`.
  - Subnets: chọn **3 Private Subnets** → **Create**.

> **Lưu lại Security Group ID của EKS:** Vào tab **Networking** của cụm EKS, copy giá trị **Cluster security group** (ví dụ `sg-0abc123...`). Chúng ta sẽ dùng nó ở Phần 4 để mở cổng DB!

---

## Phần 4: Tạo Security Groups cho Tầng Data (Tường lửa)

Tìm **`EC2`** → menu trái kéo xuống **Network & Security → Security Groups** → bấm **Create security group** tạo 3 SG trong **`banking-prod-vpc`**:

1. **`banking-prod-rds-sg`**:
   - Inbound rule: Type `PostgreSQL` (Port `5432`) | Source: chọn **Cluster security group của EKS** (`sg-0abc123...`).
2. **`banking-prod-redis-sg`**:
   - Inbound rule: Type `Custom TCP` | Port `6379` | Source: **Cluster security group của EKS**.
3. **`banking-prod-mq-sg`** *(nếu chạy V3)*:
   - Inbound rule: Type `Custom TCP` | Port `5671` | Source: **Cluster security group của EKS**.

---

## Phần 5: Tạo Amazon RDS PostgreSQL Multi-AZ (HA)

1. Tìm **`RDS`** → menu trái chọn **Subnet groups** → bấm **Create DB subnet group**:
   - Name: `banking-prod-db-subnet-group`, VPC: `banking-prod-vpc`.
   - Availability Zones: chọn cả 3 AZ (`1a`, `1b`, `1c`), Subnets: chọn **3 Private Subnets** → **Create**.
2. Menu trái chọn **Databases** → bấm **Create database**:
   - Creation method: **`Standard create`**
   - Engine: **`PostgreSQL`** (Version **`15.x`**)
   - Templates: **`Production`** *(để bật Multi-AZ HA)*
   - Availability and durability: **`Multi-AZ DB instance`** *(tạo 1 Primary + 1 Standby ở 2 AZ khác nhau)*
   - DB instance identifier: **`banking-prod-postgres`**
   - Master username: **`banking`**, tự nhập Master password (chỉ dùng chữ + số, tránh `@`, `/`, `:` để khỏi lỗi URL).
   - Instance configuration: **`Burstable classes`** → **`db.t4g.micro`**.
   - Storage: **`gp3`**, Allocated storage: **`20 GiB`**, tích **Enable storage encryption**.
   - Connectivity:
     - VPC: `banking-prod-vpc`
     - DB subnet group: `banking-prod-db-subnet-group`
     - Public access: **`No`** *(bắt buộc!)*
     - VPC security group: chọn **`banking-prod-rds-sg`** (bỏ `default`).
   - Additional configuration:
     - Initial database name: **`banking`** *(QUAN TRỌNG: nếu quên ô này RDS sẽ không tạo sẵn DB `banking`!)*
     - Bỏ tích **Enable deletion protection** (để xóa được khi thực hành xong).
3. Bấm **Create database** → đợi ~10 phút. Copy lại **Endpoint** (dạng `banking-prod-postgres.xxxx.ap-southeast-1.rds.amazonaws.com`).

---

## Phần 6: Tạo Amazon ElastiCache Redis Multi-AZ (HA)

1. Tìm **`ElastiCache`** → menu trái chọn **Subnet groups** → bấm **Create subnet group**:
   - Name: `banking-prod-redis-subnets`, VPC: `banking-prod-vpc`, chọn **3 Private Subnets** → **Create**.
2. Menu trái chọn **Redis OSS caches** → bấm **Create Redis OSS cache**:
   - Deployment option: **`Design your own cache`**
   - Creation method: **`Cluster cache`**, Cluster mode: **`Disabled`** *(ứng dụng Banking dùng Redis chuẩn Primary/Replica, không dùng Cluster Mode Sharding)*.
   - Name: **`banking-prod-redis`**
   - Multi-AZ: **Bật `Enabled`** + **Auto-failover: `Enabled`**.
   - Node type: **`cache.t4g.micro`**, Number of replicas: **`1`** (tổng 2 node ở 2 AZ).
   - Subnet group: `banking-prod-redis-subnets`.
   - Security (Next step):
     - **Encryption at rest**: bật **`Enabled`**.
     - **Encryption in transit**: bật **`Enabled`** (kết nối sẽ dùng `rediss://`).
     - **Access control**: chọn **`Redis AUTH default user access`** → nhập token mật khẩu 24–32 ký tự chữ+số.
     - Security groups: chọn **`banking-prod-redis-sg`**.
3. Bấm **Create** → đợi ~8 phút. Copy lại **Primary endpoint**.

---

## Phần 7: Tạo Amazon MQ for RabbitMQ (Chỉ cần nếu chạy V3 / Phase 8)

1. Tìm **`Amazon MQ`** → bấm **Create brokers**.
2. Engine: **`RabbitMQ`** → **Next**.
3. Deployment mode:
   - Chọn **`Single-instance broker`** + **`mq.t3.micro`** (~$0.67/ngày, phù hợp \$200 credit).
   - *(Chỉ chọn `Cluster deployment` + `mq.m5.large` nếu bạn muốn test Multi-AZ RabbitMQ trong 1–2 ngày vì tốn ~$16/ngày).*
4. Broker name: **`banking-prod-rabbitmq`**.
5. RabbitMQ access: Username **`banking`**, Password (chữ + số >= 12 ký tự).
6. Network and security (mở rộng **Additional settings**):
   - Access type: **`Private access`**
   - VPC: `banking-prod-vpc`, Subnets: chọn Private Subnet(s), Security groups: **`banking-prod-mq-sg`**.
7. Bấm **Create broker** → đợi ~10 phút. Copy lại **AMQPS endpoint** (dạng `amqps://b-xxxx.mq.ap-southeast-1.amazonaws.com:5671`).

---

## Phần 8: Lưu Secrets lên AWS Secrets Manager

1. Tìm **`Secrets Manager`** → bấm **Store a new secret**.
2. Secret type: **`Other type of secret`**.
3. Key/value pairs (thêm 3 dòng):
   - `DATABASE_URL` = `postgresql://banking:<RDS_PASS>@<RDS_ENDPOINT>:5432/banking?sslmode=require`
   - `REDIS_URL` = `rediss://:<REDIS_TOKEN>@<REDIS_PRIMARY_ENDPOINT>:6379/0`
   - `RABBITMQ_URL` = `amqps://banking:<MQ_PASS>@<MQ_HOST>:5671/`
4. Secret name: **`banking/prod/app-secrets`** → bấm **Store**.

---

## Phần 9: Tạo GitHub Actions OIDC Role (CI/CD không cần Access Key)

1. Vào **`IAM → Identity providers`** → bấm **Add provider**:
   - Provider type: **`OpenID Connect`**
   - Provider URL: **`https://token.actions.githubusercontent.com`**
   - Audience: **`sts.amazonaws.com`** → bấm **Add provider**.
2. Vào **`IAM → Roles`** → bấm **Create role**:
   - Trusted entity: **`Web identity`**
   - Identity provider: chọn `token.actions.githubusercontent.com`
   - Audience: `sts.amazonaws.com`
   - GitHub organization: nhập username GitHub của bạn; GitHub repository: nhập tên repo (ví dụ `banking-demo`).
   - Permissions: tích **`AmazonEC2ContainerRegistryPowerUser`**.
   - Role name: **`banking-prod-github-actions-ecr`** → **Create role**.
3. Copy **Role ARN** dán vào GitHub Repo → **Settings → Secrets and variables → Actions → New repository secret** với tên **`AWS_ROLE_ARN`**.

---

## Phần 10: Checklist Dọn Dẹp Click-Ops (Chống trừ tiền thẻ!)

Khi thực hành xong, xóa **CHÍNH XÁC THEO THỨ TỰ** sau để không bị sót tài nguyên tốn tiền:

1. **Trong máy local (`kubectl`)**: xóa hết Ingress & PVC để giải phóng Load Balancer và ổ EBS:
   ```bash
   kubectl delete ingress --all -A
   helm uninstall ingress-nginx -n ingress-nginx
   kubectl delete pvc --all -A
   ```
2. **EKS**: Xóa 2 Node Groups trước → đợi xóa xong → xóa Cluster `banking-prod-eks`.
3. **RDS**: Chọn `banking-prod-postgres` → Actions → **Delete** (bỏ tích *Create final snapshot*, tích *Delete automated backups*).
4. **ElastiCache**: Chọn `banking-prod-redis` → **Delete** (bỏ tích *Create final backup*).
5. **Amazon MQ**: Chọn `banking-prod-rabbitmq` → **Delete**.
6. **VPC**: Xóa **NAT Gateway** trước (đợi Status `Deleted` ~2 phút) → Release **Elastic IP** → xóa **VPC** `banking-prod-vpc`.
7. **ECR & Secrets Manager**: Xóa 6 repos ECR và secret `banking/prod/app-secrets`.
8. **Kiểm tra chéo cuối cùng**: Vào **AWS Billing → Bills** sau 24h để chắc chắn chi phí phát sinh mỗi ngày đã về **\$0.00**.
