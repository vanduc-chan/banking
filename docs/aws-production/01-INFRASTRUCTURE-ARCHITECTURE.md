# 01. Kiến Trúc Hạ Tầng Full AWS Managed HA (Giải Thích Chi Tiết Cho Người Mới)

> Tài liệu này giải thích từ gốc đến ngọn cách thiết kế hạ tầng **Full AWS Managed High Availability (HA)** cho dự án Banking Microservices trên AWS (Region khuyến nghị: `ap-southeast-1` — Singapore), giúp người mới hiểu rõ **từng thành phần là gì, tại sao cần nó, chúng nối với nhau qua cổng nào và tốn bao nhiêu tiền trong gói \$200 Free Credits**.

---

## 1. Giải thích khái niệm cốt lõi cho người mới

Trước khi tạo tài nguyên trên AWS, bạn chỉ cần nắm chắc 6 khái niệm nền tảng sau:

| Khái niệm | Ví dụ đời thực | Vai trò trong dự án Banking |
| :--- | :--- | :--- |
| **Region & Availability Zone (AZ)** | Region = Thành phố (Singapore). AZ = 3 tòa nhà trung tâm dữ liệu tách biệt điện/mạng (`1a`, `1b`, `1c`). | Triển khai rải đều ít nhất **2–3 AZ**. Nếu 1 tòa nhà mất điện, hệ thống vẫn chạy bình thường (**High Availability**). |
| **VPC (Virtual Private Cloud)** | Khu đất riêng có hàng rào bảo vệ (`10.0.0.0/16` = 65.536 địa chỉ IP nội bộ). | Cô lập toàn bộ hệ thống Banking khỏi internet và các tài khoản AWS khác. |
| **Public vs Private vs DB Subnet** | Public = Sảnh lễ tân (có cửa ra đường). Private = Văn phòng nhân viên (không mở cửa ra đường). DB Subnet = Kho két sắt (chỉ nhân viên mới vào được). | **Public Subnet**: chứa Load Balancer & NAT Gateway.<br>**Private App Subnet**: chứa EKS Worker Nodes.<br>**Private DB Subnet**: chứa RDS, ElastiCache, Amazon MQ. |
| **IGW & NAT Gateway** | **IGW** = Cổng chính cho khách ra/vào.<br>**NAT Gateway** = Cổng 1 chiều để nhân viên bên trong ra ngoài lấy hàng (tải Docker image, cập nhật gói) nhưng người ngoài không chui vào được. | Pod trên EKS cần NAT Gateway để gọi ra ngoài (GitHub, DockerHub, AWS APIs) mà vẫn giữ Worker Node kín hoàn toàn. |
| **Security Group (SG)** | Tường lửa thông minh gắn vào từng dịch vụ (chỉ mở đúng cổng cho đúng đối tượng). | Chặn tuyệt đối internet truy cập DB. Chỉ cho phép SG của EKS gọi port `5432` vào SG của RDS. |
| **IAM OIDC & IRSA** | Thẻ nhân viên tạm thời tự hết hạn (không cần dùng mật khẩu/Access Key cứng). | **GitHub OIDC**: GitHub Actions push image lên ECR không cần lưu AWS Access Key.<br>**IRSA**: Pod trên EKS đọc AWS Secrets Manager an toàn. |

---

## 2. Sơ đồ Kiến trúc Hạ tầng Full AWS Managed HA

```mermaid
flowchart TB
    Internet["Internet / User Browser<br/>HTTPS (443) & WSS"] --> R53["Route 53 DNS + ACM/Let's Encrypt TLS"]
    R53 --> NLB["AWS Network Load Balancer<br/>(Public Subnets — Multi-AZ)"]

    subgraph VPC["AWS VPC: banking-prod-vpc (10.0.0.0/16) — Region: ap-southeast-1"]
        subgraph PublicSubnets["Public Subnets (10.0.1.0/24, 10.0.2.0/24, 10.0.3.0/24)"]
            IGW["Internet Gateway"]
            NAT["NAT Gateway(s)"]
            NLB
        end

        subgraph PrivateAppSubnets["Private App Subnets (10.0.11.0/24, 10.0.12.0/24, 10.0.13.0/24)"]
            subgraph EKS["Amazon EKS Cluster (Control Plane HA 3 AZs)"]
                ING["NGINX Ingress Controller<br/>(2 Replicas, Multi-AZ)"]
                KONG["Kong API Gateway HA<br/>(ns: kong, 2 Replicas)"]
                FE["Frontend React/Nginx<br/>(2 Replicas)"]
                SVC["Banking Microservices<br/>(api-producer, auth, account,<br/>transfer, notification — mỗi loại ≥2 Replicas)"]
                ARGO["ArgoCD HA + ESO<br/>(GitOps & Secrets Sync)"]
            end
        end

        subgraph PrivateDBSubnets["Private Data Subnets (10.0.21.0/24, 10.0.22.0/24, 10.0.23.0/24)"]
            RDS_P[("Amazon RDS PostgreSQL<br/>Primary (AZ-a)")]
            RDS_S[("Amazon RDS PostgreSQL<br/>Standby (AZ-b) — Sync Repl")]
            RDS_P <-->|"Sync Replication<br/>Auto-Failover < 60s"| RDS_S

            EC_P[("Amazon ElastiCache Redis<br/>Primary (AZ-a)")]
            EC_R[("Amazon ElastiCache Redis<br/>Replica (AZ-b) — Auto-Failover")]
            EC_P <-->|"Async Replication"| EC_R

            MQ["Amazon MQ (RabbitMQ)<br/>Cluster / Active-Standby (Multi-AZ)<br/>(Dùng cho V3 / Phase 8)"]
        end
    end

    subgraph AWSManaged["AWS Regional Services (Managed & Serverless)"]
        ECR["Amazon ECR<br/>(6 Private Image Repos)"]
        SM["AWS Secrets Manager<br/>(DB/Redis/MQ Credentials)"]
        CW["CloudWatch + Budgets Alert"]
    end

    NLB -->|"TCP 80/443"| ING
    ING -->|"/"| FE
    ING -->|"/api/* & /ws"| KONG
    KONG --> SVC
    SVC -->|"TLS 5432 (SSL)"| RDS_P
    KONG -->|"TLS 5432 (SSL)"| RDS_P
    SVC -->|"TLS 6379 (rediss://)"| EC_P
    SVC -->|"TLS 5671 (amqps://)"| MQ
    ARGO -.->|"IRSA"| SM
    EKS -.->|"Node IAM Role"| ECR
    PrivateAppSubnets -->|"Outbound"| NAT --> IGW
```

---

## 3. Thiết kế Mạng (IP CIDR Plan) & Bảo mật (Security Group Matrix)

### 3.1. Quy hoạch dải IP (CIDR `10.0.0.0/16`)

| Tier | Availability Zone | CIDR Block | Mục đích |
| :--- | :--- | :--- | :--- |
| **Public** | `ap-southeast-1a / 1b / 1c` | `10.0.1.0/24`, `10.0.2.0/24`, `10.0.3.0/24` | AWS NLB, NAT Gateway |
| **Private App** | `ap-southeast-1a / 1b / 1c` | `10.0.11.0/24`, `10.0.12.0/24`, `10.0.13.0/24` | EKS Worker Nodes (chứa Pods) |
| **Private Data** | `ap-southeast-1a / 1b / 1c` | `10.0.21.0/24`, `10.0.22.0/24`, `10.0.23.0/24` | RDS Multi-AZ, ElastiCache, Amazon MQ |

> **Tại sao tách riêng Private App và Private Data?**  
> Chuẩn PCI-DSS / ngân hàng (3-Tier Architecture): tầng Database không bao giờ nằm chung subnet với tầng ứng dụng, không có route đi thẳng ra internet, và được kiểm soát chặt bằng Security Group + NACL.

### 3.2. Ma trận Security Groups (Nguyên tắc Least Privilege)

| Security Group | Inbound (Cho phép đi vào) | Source | Lý do |
| :--- | :--- | :--- | :--- |
| **`sg-eks-nodes`** | Tự động quản lý bởi EKS + TCP `80/443` từ NLB | `sg-eks-cluster`, NLB | Nhận traffic từ Load Balancer và giao tiếp nội bộ giữa các Pod. |
| **`sg-rds-postgres`** | TCP **`5432`** | **Chỉ `sg-eks-nodes`** | Chỉ các microservice & Kong trên EKS được kết nối PostgreSQL. |
| **`sg-elasticache-redis`** | TCP **`6379`** | **Chỉ `sg-eks-nodes`** | Chỉ các microservice trên EKS được kết nối Redis. |
| **`sg-amazon-mq`** | TCP **`5671`** (AMQPS) & **`443`** (Web Console nếu cần từ VPN/Bastion) | **Chỉ `sg-eks-nodes`** | Amazon MQ bắt buộc dùng AMQPS (TLS) trên cổng `5671`. |

---

## 4. Tại sao chọn Full AWS Managed HA cho tầng Data?

| Dịch vụ | Tự cài trên EKS (StatefulSet) | Full AWS Managed HA (Khuyến nghị thực hành) |
| :--- | :--- | :--- |
| **PostgreSQL** | Tự quản lý replication, backup, failover, disk full | **RDS Multi-AZ**: AWS tự đồng bộ sang AZ khác, tự failover < 60s, tự backup hàng ngày, tự vá bảo mật. |
| **Redis** | Tự cấu hình Redis Sentinel 3 pods + PVC | **ElastiCache Replication Group**: Multi-AZ + Automatic Failover + Encryption in-transit (`rediss://`) + AUTH token. |
| **RabbitMQ (V3)** | Tự quản lý Erlang cookie, split-brain cluster | **Amazon MQ for RabbitMQ**: Managed broker, tự động TLS `amqps://`, sẵn Web Management UI, CloudWatch metrics. |
| **Secrets** | Lưu trong K8s Secret / Git | **AWS Secrets Manager**: Mã hóa KMS, tự đồng bộ vào EKS qua External Secrets Operator (ESO), có audit log CloudTrail. |

---

## 5. Ước tính Chi phí Full AWS Managed HA với \$200 Free Credits

> **Quan trọng cho người mới:** Full AWS Managed HA chạy rất nhiều dịch vụ Enterprise cùng lúc, vì vậy hãy tính kỹ **số ngày chạy thực tế** để tận dụng tối đa \$200 mà **không bị trừ tiền thẻ thật**.

| Thành phần AWS | Cấu hình Full Managed HA (`ap-southeast-1`) | Chi phí / Giờ | Chi phí / Ngày | Chi phí / 14 Ngày |
| :--- | :--- | :---: | :---: | :---: |
| **Amazon EKS Control Plane** | 1 Cluster (HA 3 AZs) | \$0.100 | \$2.40 | \$33.60 |
| **EKS Worker Nodes** | 1× `t3.medium` On-Demand + 2× `t3.large` **Spot** | ~\$0.110 | ~\$2.64 | ~\$36.96 |
| **RDS PostgreSQL Multi-AZ** | `db.t4g.micro` **Multi-AZ** (2 instances) + 20GB `gp3` | ~\$0.044 | ~\$1.06 | ~\$14.80 |
| **ElastiCache Redis Multi-AZ** | 2× `cache.t4g.micro` (1 Primary + 1 Replica, Auto-Failover) | ~\$0.042 | ~\$1.01 | ~\$14.11 |
| **Amazon MQ (RabbitMQ)** *(chỉ V3)* | `mq.t3.micro` (Single để học: \$0.028/h) hoặc `mq.m5.large` Cluster 3-node (~\$0.68/h — **rất đắt!**) | \$0.028 *(Single)* | \$0.67 | \$9.40 |
| **NAT Gateway** | 1 NAT GW (`single_nat_gateway = true`) — *(nếu 3 NAT GW: \$0.135/h)* | \$0.045 | \$1.08 | \$15.12 |
| **AWS Network Load Balancer** | 1 NLB cho NGINX Ingress | ~\$0.025 | \$0.60 | \$8.40 |
| **ECR + Secrets Manager + EBS** | Storage & 3 Secrets | ~\$0.012 | \$0.29 | \$4.00 |
| **TỔNG CỘNG (V2 — không MQ)** | **Full Managed HA (EKS + RDS Multi-AZ + ElastiCache Multi-AZ)** | **~\$0.38/giờ** | **~\$9.08/ngày** | **~\$127.00** |
| **TỔNG CỘNG (V3 — có MQ `mq.t3.micro`)** | **Full Stack V3** | **~\$0.41/giờ** | **~\$9.75/ngày** | **~\$136.40** |

> **Cảnh báo tiết kiệm \$200 Credit cho người mới:**
> 1. **Cẩn thận với Amazon MQ Cluster**: AWS chỉ cho phép `CLUSTER_MULTI_AZ` từ dòng `mq.m5.large` trở lên (3 node ≈ **\$16/ngày**!). Khi thực hành V3 với \$200 credit, nên dùng `mq.t3.micro` (`SINGLE_INSTANCE`) để làm quen kết nối `amqps://`, hoặc chỉ bật `CLUSTER_MULTI_AZ` trong 1–2 ngày để test failover rồi tắt! (Code Terraform bên dưới có biến `mq_deployment_mode` để bạn chuyển đổi chỉ trong 1 dòng).
> 2. **NAT Gateway**: Dùng `single_nat_gateway = true` lúc thực hành tiết kiệm \$65/tháng; khi cần demo Strict Multi-AZ NAT chỉ cần đổi thành `false`.
> 3. **Luôn chạy `terraform destroy` khi học xong** — bạn có thể dựng lại toàn bộ hạ tầng trong 20 phút bất cứ lúc nào!

---

## 6. Lộ trình thực hành tiếp theo

- **Cách 1 (Khuyến nghị — Chuẩn DevOps thực tế):** Dùng Terraform dựng toàn bộ hạ tầng tự động trong 20 phút → xem [infra/terraform/README.md](../../infra/terraform/README.md).
- **Cách 2 (Để hiểu sâu giao diện AWS):** Tự tay bấm từng dịch vụ trên AWS Console → xem [02-CLICKOPS-GUIDE.md](./02-CLICKOPS-GUIDE.md).
- **Sau khi có hạ tầng:** Sửa source code để kết nối TLS tới RDS/ElastiCache/Amazon MQ và đạt chuẩn Production → xem [03-PRODUCTION-CODE-CHANGES.md](./03-PRODUCTION-CODE-CHANGES.md).
