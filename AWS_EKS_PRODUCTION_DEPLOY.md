# Thiết Kế & Triển Khai Banking Microservices Lên AWS EKS Chuẩn Production (HA) Với Ngân Sách \$200 Free Credits

> Tài liệu này được xây dựng dựa trên kết quả phân tích trực tiếp toàn bộ source code của dự án (từ Phase 1 đến Phase 8), đánh giá mức độ tương thích với AWS, tối ưu chi phí trong gói **\$200 AWS Free Credits**, và thiết kế trọn bộ luồng **Code → Commit → DevSecOps → Build (ECR) → GitOps (ArgoCD) → Production EKS HA**.

---

## Mục Lục

1. [Đánh giá Source Code & Khả năng chạy trên AWS (Audit & Gap Analysis)](#1-đánh-giá-source-code--khả-năng-chạy-trên-aws)
2. [Chiến lược tối ưu \$200 AWS Free Credits & Ước tính chi phí](#2-chiến-lược-tối-ưu-200-aws-free-credits--ước-tính-chi-phí)
3. [Thiết kế Kiến trúc Production HA trên AWS EKS](#3-thiết-kế-kiến-trúc-production-ha-trên-aws-eks)
4. [Thiết kế Full Luồng CI/CD + DevSecOps + GitOps](#4-thiết-kế-full-luồng-cicd--devsecops--gitops)
5. [Hướng dẫn Triển khai Từng Bước (Step-by-Step)](#5-hướng-dẫn-triển-khai-từng-bước)
6. [Kiểm chứng HA (Failover Testing) & Checklist Dọn Dẹp](#6-kiểm-chứng-ha--checklist-dọn-dẹp-tài-nguyên)

---

## 1. Đánh giá Source Code & Khả năng chạy trên AWS

### 1.1. Kết luận nhanh: Có chạy được trên AWS không?

**CÓ — 100% tương thích để chạy trên AWS EKS.**

Toàn bộ tầng ứng dụng đã được thiết kế chuẩn **Cloud-Native & Stateless**:
- **Backend Microservices** (Python 3.11 + FastAPI + Uvicorn + SQLAlchemy/psycopg3): không lưu state trên local disk; session/presence/pubsub nằm ở Redis; dữ liệu giao dịch nằm ở PostgreSQL.
- **Database & Redis Drivers**:
  - `common/db.py` đọc `DATABASE_URL` từ biến môi trường, tự động chuyển `postgresql://` → `postgresql+psycopg://`, có `pool_pre_ping=True`, `pool_recycle=600` (rất quan trọng khi chạy sau RDS Proxy hoặc AWS NLB).
  - `common/redis_utils.py` hỗ trợ cả kết nối trực tiếp (`redis://`, `rediss://` TLS cho AWS ElastiCache) lẫn `sentinel://` (cho Redis Sentinel HA trên K8s).
  - `phase8-application-v3/common/rabbitmq_utils.py` dùng `aio_pika.connect_robust(RABBITMQ_URL)` — tự động reconnect khi broker failover.
- **Observability sẵn có**: OpenTelemetry OTLP gRPC, Prometheus metrics, JSON structured logs.
- **GitOps & CI/CD nền tảng đã có sẵn**: Helm umbrella chart (`phase2-helm-chart/banking-demo`), ArgoCD per-service Applications (`phase2-helm-chart/argocd/applications/`), GitHub Actions (`ci.yml`, `devsecops-pr.yml`).

### 1.2. Chọn phiên bản ứng dụng nào trong repo để triển khai?

Repo hiện có 3 phiên bản code:
| Phiên bản | Thư mục | Kiến trúc | Khuyến nghị trên AWS |
| :--- | :--- | :--- | :--- |
| **V1** | `services/` + `frontend/` | REST cơ bản | Không khuyến nghị (bản demo cũ) |
| **V2** | `phase4-application-v2/` | Kong → 4 REST Microservices + WebSocket + Pytest + OTel | **Khuyến nghị nếu muốn nhẹ, ổn định, ít RAM hơn** |
| **V3** | `phase8-application-v3/` + `phase4-application-v2/frontend` | Kong → `api-producer` → RabbitMQ → 4 Consumers → Redis Response Store + WebSocket trực tiếp | **Khuyến nghị nếu muốn showcase kiến trúc Event/Queue-driven đầy đủ (Phase 8)** |

> Trong hướng dẫn này, thiết kế hỗ trợ **cả V2 và V3** (chỉ bật/tắt RabbitMQ + `api-producer`).

### 1.3. Gap Analysis — Những điểm Hardcode On-Prem BẮT BUỘC phải sửa khi lên AWS

Qua rà soát code và Helm chart hiện tại, có **8 điểm** đang gắn cứng với môi trường on-prem cần chuyển đổi:

| # | Hạng mục | Hiện trạng trong Repo | Rủi ro trên AWS | Cách xử lý chuẩn AWS |
| :--- | :--- | :--- | :--- | :--- |
| 1 | **Container Registry** | Hardcode `registry.gitlab.com/kiettt164/banking-demo-payment/*` trong `ci.yml` và `charts/*/values.yaml` | Phụ thuộc GitLab token, tốn băng thông pull ngoài AWS | Chuyển sang **Amazon ECR** (cùng region với EKS), authenticate bằng **GitHub OIDC** (không dùng static AWS Access Key). EKS Node tự pull qua IAM Role. |
| 2 | **StorageClass (PVC)** | Hardcode `nfs-client`, `pg-client`, `pg-nfs` trong Postgres HA, Redis HA, RabbitMQ | Pod StatefulSet bị kẹt `Pending` trên EKS | Cài **AWS EBS CSI Driver** và đổi toàn bộ `storageClass` sang **`gp3`**. |
| 3 | **Ingress & `ExternalName` Trap** | `className: haproxy`, host `npd-banking.co`, dùng `kong-proxy-ext` (`type: ExternalName`) trỏ sang `kong.svc.cluster.local` | **AWS ALB Ingress KHÔNG hỗ trợ backend `ExternalName`** và không hiểu annotation `haproxy.org/*` | Dùng **NGINX Ingress Controller** sau **1 AWS NLB** (rẻ hơn, hỗ trợ `ExternalName` & WebSocket timeout), **hoặc** dùng AWS ALB trỏ thẳng vào Kong Service (đặt Kong cùng namespace / dùng Gateway API). |
| 4 | **Secrets trong Git** | `charts/common/values.yaml` chứa plaintext password (`bankingpass`, `Mbfs@2025`), `values-kong-ha.yaml` chứa `kongpass` | Lộ credential khi push lên repo | Tắt `secret.enabled: true` trong Helm. Dùng **AWS Secrets Manager + External Secrets Operator (ESO)** (hoặc **Sealed Secrets** để tiết kiệm \$0.40/secret/tháng). |
| 5 | **Frontend Nginx Proxy** | `phase4-application-v2/frontend/nginx.conf` proxy `/api/` và `/ws` sang `http://kong-proxy-ext:8000` | Chỉ hoạt động nếu Ingress route `/` về frontend và có service `kong-proxy-ext` trong namespace `banking` | Giữ `kong-proxy-ext` hoặc để Ingress route trực tiếp `/api` & `/ws` sang Kong, `/` sang Frontend (đỡ 1 hop proxy). |
| 6 | **CORS & Domain** | `corsOrigins: "http://localhost:3000"`, `host: npd-banking.co`, `admin_gui_api_url: "https://kong-manager.co/admin-api"` | Lỗi CORS trên trình duyệt khi chạy domain thật / URL của LoadBalancer | Cập nhật thành domain thật (Route53 + HTTPS) hoặc wildcard domain tạm (`nip.io` / `sslip.io`) khi test. |
| 7 | **Thiếu cấu hình HA cho Pod** | `frontend` chỉ có `replicas: 1`; các Deployment chưa có `PodDisruptionBudget`, `topologySpreadConstraints`, `livenessProbe`, `HPA` | Khi 1 AZ hoặc 1 Node AWS bảo trì/chết, dịch vụ có thể gián đoạn | Nâng `replicas >= 2` cho mọi service (kể cả frontend), thêm `PDB (minAvailable: 1)`, `topologySpreadConstraints` theo `topology.kubernetes.io/zone`, `livenessProbe`, và `HPA/KEDA`. |
| 8 | **ArgoCD Repo URL & Security** | `argocd/application.yaml` trỏ `kevinram164/banking-demo.git`; Dockerfile chạy user `root` | ArgoCD sync nhầm repo gốc; không đạt chuẩn PodSecurity Restricted | Đổi `repoURL` sang repo của bạn; bổ sung `USER 1000` vào Dockerfile các service Python. |

---

## 2. Chiến lược tối ưu \$200 AWS Free Credits & Ước tính chi phí

> **Lưu ý quan trọng:** Amazon EKS Control Plane tính phí cố định **\$0.10/giờ (~\$73/tháng)** và **KHÔNG nằm trong Free Tier**, nhưng **được trừ trực tiếp vào \$200 AWS Credits**. Vì bạn muốn tận dụng \$200 trong những ngày cuối, hãy chọn đúng phương án theo số ngày dự kiến chạy cụm.

### 2.1. So sánh 2 phương án kiến trúc HA trong tầm giá \$200

#### Phương án A (Khuyến nghị): **Hybrid HA trên EKS — Tối ưu chạy 20–30 ngày dưới \$200**
- **EKS Control Plane**: Managed HA 3 AZs bởi AWS.
- **Worker Nodes**: 3 node `t3.medium` (2 vCPU, 4GB RAM) trải đều 2–3 AZs — dùng **EC2 Spot** (hoặc 1 On-Demand + 2 Spot) → tiết kiệm ~60–70% chi phí compute!
- **Data Layer HA**:
  - **PostgreSQL HA**: Amazon RDS PostgreSQL `db.t4g.micro` Multi-AZ (hoặc chạy Bitnami/CloudNativePG trên EKS dùng EBS `gp3` nếu muốn tiết kiệm thêm).
  - **Redis Sentinel HA** & **RabbitMQ 3-node** (nếu dùng V3): chạy dạng StatefulSet HA ngay trên EKS với EBS `gp3` + PodAntiAffinity xuyên AZ.
- **Networking**: 1 NAT Gateway (hoặc **fck-nat** trên `t4g.nano` chỉ \$3/tháng thay vì \$33/tháng cho AWS NAT Gateway) + 1 AWS NLB cho NGINX Ingress Controller.

#### Phương án B: **Full AWS Managed HA — Tối ưu chạy 10–15 ngày chuẩn Enterprise**
- Giống Phương án A nhưng toàn bộ Data Layer dùng dịch vụ Managed của AWS: **RDS PostgreSQL Multi-AZ (`db.t4g.small`)** + **ElastiCache Redis Replication Group (Multi-AZ)** + **Amazon MQ (RabbitMQ Active/Standby)** + **2 NAT Gateways** (Multi-AZ NAT).
- Chi phí khoảng **\$11–\$14/ngày** → chạy thoải mái **14–16 ngày** trong \$200 credit để demo, load test, làm portfolio.

### 2.2. Bảng ước tính chi phí chi tiết (Region `ap-southeast-1` Singapore)

| Thành phần AWS | Cấu hình (Phương án A — Hybrid HA) | Giá / Giờ | Giá / 10 ngày | Giá / 30 ngày |
| :--- | :--- | :---: | :---: | :---: |
| **Amazon EKS Control Plane** | 1 Cluster (HA 3 AZs mặc định) | \$0.100 | \$24.00 | \$73.00 |
| **EC2 Worker Nodes (EKS)** | 3× `t3.large` **Spot** (2 vCPU, 8GB RAM × 3 = 6 vCPU, 24GB RAM) | ~\$0.085 | ~\$20.40 | ~\$61.20 |
| *(Hoặc On-Demand dự phòng)* | *(3× `t3.medium` On-Demand = 6 vCPU, 12GB RAM)* | *(\$0.150)* | *(\$36.00)* | *(\$108.00)* |
| **AWS Network Load Balancer** | 1 NLB cho NGINX Ingress (+ LCU cơ bản) | ~\$0.025 | ~\$6.00 | ~\$18.00 |
| **NAT Gateway** | 1 NAT Gateway (hoặc `fck-nat` `t4g.nano` chỉ \$3/tháng) | \$0.045 | \$10.80 | \$32.40 |
| **EBS `gp3` Storage** | ~100 GB tổng (Nodes + Postgres/Redis/RabbitMQ/Monitoring) | ~\$0.013 | ~\$3.20 | \$9.60 |
| **Amazon ECR + Secrets + Route53** | < 5 GB images, 3 secrets, 1 Hosted Zone | ~\$0.004 | ~\$1.00 | ~\$3.00 |
| **TỔNG PHƯƠNG ÁN A (Spot)** | **Chạy full stack + Monitoring + ArgoCD + HA 3 AZs** | **~\$0.27/giờ** | **~\$65.40** | **~\$197.20** |
| **TỔNG PHƯƠNG ÁN A + `fck-nat`** | **Thay NAT GW bằng `fck-nat` (~tiết kiệm \$29/tháng)** | **~\$0.23/giờ** | **~\$55.60** | **~\$167.80** |

> **Mẹo sống còn:**
> 1. **Cài AWS Budgets Alert ngay bước 0** ở mốc **\$100 (50%)**, **\$150 (75%)**, **\$180 (90%)** gửi về email.
> 2. Chọn **3× `t3.large` Spot** (tổng **24GB RAM**) thay vì `t3.medium` On-Demand (12GB RAM) — vừa rẻ hơn ~40%, vừa đủ RAM chạy mượt toàn bộ **ArgoCD + Kong HA + 6 Microservices + Postgres HA + Redis Sentinel + RabbitMQ + Prometheus/Grafana/Loki**. Dùng **mixed instance types** (`t3.large`, `t3a.large`, `m5.large`) trong Spot Node Group để tránh bị thu hồi đồng loạt.

---

## 3. Thiết kế Kiến trúc Production HA trên AWS EKS

### 3.1. Sơ đồ Kiến trúc Tổng thể (Multi-AZ HA)

```mermaid
flowchart TB
    User["User / Browser<br/>(HTTPS / WSS)"] --> DNS["Route53 DNS + ACM/cert-manager TLS"]
    DNS --> NLB["AWS Network Load Balancer<br/>(Multi-AZ Public Subnets)"]

    subgraph VPC["AWS VPC (10.0.0.0/16) — 3 Availability Zones (ap-southeast-1a/1b/1c)"]
        subgraph IngressLayer["Ingress & API Gateway Layer (HA ≥ 2 replicas across AZs)"]
            NLB --> NGX["NGINX Ingress Controller<br/>(2 replicas, PDB)"]
            NGX -->|"/"| FE["Frontend (React + Nginx)<br/>(2 replicas, Multi-AZ)"]
            NGX -->|"/api/* & /ws"| KONG["Kong API Gateway HA<br/>(ns: kong, 2 replicas)"]
        end

        subgraph AppLayer["Namespace: banking (EKS Private Subnets — Multi-AZ)"]
            KONG -->|"/api/*"| PROD["api-producer (V3)<br/>(2-4 replicas, HPA)"]
            KONG -->|"/ws (direct)"| NOTIF["notification-service<br/>(2 replicas, WebSocket)"]

            PROD --> RMQ["RabbitMQ Cluster HA<br/>(ns: rabbit, 3 nodes, Quorum Queues)"]
            RMQ --> AUTH["auth-service<br/>(2-4 replicas)"]
            RMQ --> ACC["account-service<br/>(2-4 replicas)"]
            RMQ --> TRF["transfer-service<br/>(2-4 replicas)"]
            RMQ --> NOTIF
        end

        subgraph DataLayer["Data Layer HA (Private Subnets + EBS gp3 / Managed AWS)"]
            AUTH & ACC & TRF & NOTIF & KONG --> PG[("PostgreSQL HA<br/>RDS Multi-AZ hoặc<br/>CloudNativePG Primary+Replica")]
            PROD & AUTH & ACC & TRF & NOTIF --> RD[("Redis Sentinel HA<br/>(ns: redis, 1 Master + 2 Replicas)")]
        end

        subgraph PlatformLayer["Platform, GitOps & Observability"]
            ARGO["ArgoCD HA<br/>(ns: argocd)"] -.->|"Auto-Sync Helm"| AppLayer
            ESO["External Secrets Operator"] -.->|"Sync Secrets"| SM["AWS Secrets Manager"]
            OBS["kube-prometheus-stack<br/>Grafana + Loki + Tempo + OTel"] -.->|"Scrape / OTLP"| AppLayer
        end
    end
```

*(Nếu chọn triển khai **V2**, bỏ `api-producer` và `RabbitMQ`; Kong route trực tiếp `/api/auth`, `/api/account`, `/api/transfer`, `/api/notifications` tới 4 microservices.)*

### 3.2. Thiết kế HA chuẩn Production cho từng tầng

1. **Tầng Network (VPC)**:
   - 3 Public Subnets (cho AWS NLB & NAT Gateway) + 3 Private Subnets (cho EKS Worker Nodes & RDS) trải đều trên `ap-southeast-1a`, `ap-southeast-1b`, `ap-southeast-1c`.
   - Worker Nodes nằm hoàn toàn trong **Private Subnets** (không có Public IP), tăng bảo mật tuyệt đối.
2. **Tầng Compute (EKS)**:
   - **Control Plane**: AWS EKS Managed HA (tự động trải 3 AZs, etcd HA).
   - **Worker Nodes**: 2 Managed Node Groups:
     - `system-ondemand`: 1 node `t3.medium` On-Demand (chạy CoreDNS, ArgoCD, External Secrets, EBS CSI — không bao giờ bị Spot reclaim).
     - `workload-spot`: 2–4 nodes Spot đa dạng instance (`t3.large`, `t3a.large`, `m5.large`) + **Cluster Autoscaler** (hoặc Karpenter) tự scale theo tải.
3. **Tầng Application (Microservices)**:
   - Mọi service (`frontend`, `api-producer`, `auth`, `account`, `transfer`, `notification`, `kong`): `replicas >= 2`.
   - **`topologySpreadConstraints`**: rải đều pod qua các AZ (`topology.kubernetes.io/zone`, `maxSkew: 1`, `whenUnsatisfiable: ScheduleAnyway`).
   - **`PodDisruptionBudget` (PDB)**: `minAvailable: 1` để khi drain node hoặc Spot interruption (AWS báo trước 2 phút), luôn có ít nhất 1 pod phục vụ.
   - **Probes & Graceful Shutdown**: đầy đủ `readinessProbe` + `livenessProbe` (`/health`) + `terminationGracePeriodSeconds: 30`.
   - **Autoscaling**: HPA theo CPU/Memory (70%) hoặc KEDA theo độ dài hàng đợi RabbitMQ (`phase3-monitoring-keda`).
4. **Tầng Data (HA)**:
   - **PostgreSQL**: RDS PostgreSQL Multi-AZ (tự động failover < 60s) hoặc Bitnami/CloudNativePG Primary + Standby trên 2 AZ khác nhau với `gp3` PVC.
   - **Redis**: Bitnami Redis Replication + Sentinel (3 pods trên 3 AZ, auto-failover master).
   - **RabbitMQ (V3)**: 3-node cluster với **Quorum Queues** (chịu lỗi mất 1 node mà không mất message).

---

## 4. Thiết kế Full Luồng CI/CD + DevSecOps + GitOps

Luồng triển khai khép kín từ lúc lập trình viên viết code đến khi chạy trên EKS HA (không cấp quyền `kubectl` từ GitHub Actions vào cluster — chuẩn bảo mật GitOps):

```mermaid
flowchart LR
    DEV["1. Developer<br/>Code trên feature/*"] -->|"git push & Open PR"| PR["2. DevSecOps PR Gate<br/>(devsecops-pr.yml)"]

    subgraph PRGate["Pull Request Quality & Security Gate"]
        PR --> LINT["Ruff Lint + Pytest"]
        PR --> SAST["Trivy FS + Bandit + CodeQL"]
        PR --> SEC["Gitleaks + pip-audit"]
    end

    PRGate -->|"All Checks Passed<br/>& Code Review"| MERGE["3. Merge vào main"]
    MERGE --> CI["4. CI Pipeline (ci.yml)<br/>Detect Changed Services"]

    subgraph AWS_CI["Build & Push (AWS OIDC — No Static Keys)"]
        CI --> BUILD["Docker Buildx<br/>(Selective Matrix + GHA Cache)"]
        BUILD --> SCAN["Trivy Image Scan<br/>(Block CRITICAL)"]
        SCAN --> ECR["Push lên Amazon ECR<br/>tag: <git-sha-7> + latest"]
    end

    ECR --> GITOPS["5. Update Helm values.yaml<br/>Commit: ci: update tag [skip ci]"]
    GITOPS -->|"Webhook / Poll 3m"| ARGO["6. ArgoCD (Per-Service Apps)<br/>Detect OutOfSync"]
    ARGO -->|"Rolling / Canary Sync"| EKS["7. AWS EKS HA Cluster<br/>(Zero-Downtime Rollout)"]
    EKS --> SMOKE["8. Post-Sync Smoke Test<br/>+ Grafana/Alert Notification"]
```

### Điểm nâng cấp quan trọng so với pipeline hiện tại:
1. **Không dùng Static Credentials**: Dùng **GitHub Actions OIDC (`aws-actions/configure-aws-credentials@v4`)** để assume IAM Role push thẳng lên Amazon ECR.
2. **Selective Build & Selective Sync**:
   - Đã có sẵn `dorny/paths-filter` trong `ci.yml` — sửa service nào chỉ build & push đúng service đó.
   - Dùng mô hình **ArgoCD Per-Service Applications** (`phase2-helm-chart/argocd/applications/`) — đổi tag `auth-service` chỉ rollout `auth-service`, không đụng các service khác.
3. **Branch Protection trên `main`**: Bật bắt buộc pass toàn bộ job của `devsecops-pr.yml` trước khi cho phép merge.

---

## 5. Hướng dẫn Triển khai Từng Bước

### Bước 0: Chuẩn bị môi trường & Khóa ngân sách \$200

1. **Tạo AWS Budget Alert** (trên AWS Console → Billing → Budgets):
   - Tạo Cost Budget **\$180/tháng** với cảnh báo email ở mức 50% (\$90), 80% (\$144), 100% (\$180).
2. **Cài đặt công cụ CLI trên máy local**:
   - `aws` CLI v2 (`aws configure`)
   - `eksctl` (hoặc `terraform` >= 1.7)
   - `kubectl` (>= 1.30)
   - `helm` (>= 3.14)
   - `argocd` CLI (tùy chọn)
3. **Đặt biến môi trường chuẩn cho toàn bộ quá trình**:
   ```bash
   export AWS_REGION="ap-southeast-1"
   export AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
   export CLUSTER_NAME="banking-prod-eks"
   export ECR_REGISTRY="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
   ```

---

### Bước 1: Fork Repo & Điều chỉnh Source Code cho AWS

1. Fork/push source code lên GitHub repository riêng của bạn (ví dụ `https://github.com/<your-user>/banking-demo.git`).
2. **Tạo 6 Amazon ECR Repositories**:
   ```bash
   for repo in auth-service account-service transfer-service notification-service frontend api-producer; do
     aws ecr create-repository \
       --repository-name "banking/${repo}" \
       --image-scanning-configuration scanOnPush=true \
       --encryption-configuration encryptionType=AES256 \
       --region "${AWS_REGION}"
   done
   ```
   *(Nên thêm ECR Lifecycle Policy chỉ giữ 10 image gần nhất để tránh tốn phí storage.)*

3. **Cập nhật Helm Chart cho AWS HA**:
   - **Đổi Image Repository** trong `phase2-helm-chart/banking-demo/charts/*/values.yaml`:
     ```yaml
     image:
       repository: <AWS_ACCOUNT_ID>.dkr.ecr.ap-southeast-1.amazonaws.com/banking/auth-service
       tag: latest
       pullPolicy: IfNotPresent
     imagePullSecrets: [] # EKS Node IAM Role tự pull ECR, không cần secret
     ```
   - **Bật HA cho Frontend & Microservices**:
     - `charts/frontend/values.yaml`: nâng `replicas: 2`.
     - Thêm `topologySpreadConstraints` + `livenessProbe` + `PodDisruptionBudget` vào các Deployment templates (`phase2-helm-chart/banking-demo/templates/*-deployment.yaml`):
       ```yaml
       topologySpreadConstraints:
         - maxSkew: 1
           topologyKey: topology.kubernetes.io/zone
           whenUnsatisfiable: ScheduleAnyway
           labelSelector:
             matchLabels:
               app: {{ include "banking-demo.auth-service.fullname" . }}
       ```
   - **Tạo file override `phase2-helm-chart/banking-demo/values-aws.yaml`**:
     ```yaml
     global:
       namespace: banking
       corsOrigins: "https://banking.yourdomain.com" # hoặc http://<NLB-DNS>

     secret:
       enabled: false # Quản lý bằng External Secrets Operator / Sealed Secrets

     ingress:
       enabled: true
       className: nginx
       host: banking.yourdomain.com
       name: banking-ingress
       paths:
         - path: /
           pathType: Prefix
           serviceName: frontend
           servicePort: 80
         - path: /api
           pathType: Prefix
           serviceName: kong-proxy-ext
           servicePort: 8000
         - path: /ws
           pathType: Prefix
           serviceName: kong-proxy-ext
           servicePort: 8000
     ```
   - **Cập nhật `phase2-helm-chart/banking-demo/templates/ingress.yaml`**:
     Bổ sung block annotations cho `className: nginx` (giữ WebSocket `/ws` không bị ngắt sau 60s):
     ```yaml
     {{- if eq .Values.ingress.className "nginx" }}
     annotations:
       nginx.ingress.kubernetes.io/proxy-read-timeout: "3600"
       nginx.ingress.kubernetes.io/proxy-send-timeout: "3600"
       nginx.ingress.kubernetes.io/proxy-connect-timeout: "60"
       cert-manager.io/cluster-issuer: "letsencrypt-prod"
     {{- end }}
     ```
   - **Đổi StorageClass**: Trong `phase5-architecture-refactor/postgres-ha/values-postgres-ha.yaml`, `redis-ha/values-redis-ha.yaml`, và `phase8-application-v3/rabbitmq/` đổi toàn bộ `nfs-client` / `pg-client` / `pg-nfs` thành **`gp3`**.
   - **Đổi Repo URL** trong `phase2-helm-chart/argocd/applications/*.yaml` sang repo GitHub của bạn.

---

### Bước 2: Khởi tạo Cụm AWS EKS Chuẩn HA (Multi-AZ)

Bạn có thể dùng `eksctl` để dựng nhanh toàn bộ VPC 3 AZs + EKS HA + OIDC + Node Groups chỉ với 1 file config `eks-cluster.yaml`:

```yaml
apiVersion: eksctl.io/v1alpha5
kind: ClusterConfig

metadata:
  name: banking-prod-eks
  region: ap-southeast-1
  version: "1.31"

availabilityZones:
  - ap-southeast-1a
  - ap-southeast-1b
  - ap-southeast-1c

vpc:
  cidr: 10.0.0.0/16
  nat:
    gateway: Single # Tiết kiệm ~$33/tháng so với HighlyAvailable (3 NAT GW) trong gói $200

iam:
  withOIDC: true

addons:
  - name: vpc-cni
  - name: coredns
  - name: kube-proxy
  - name: aws-ebs-csi-driver
    wellKnownPolicies:
      ebsCSIController: true

managedNodeGroups:
  # Node Group ổn định cho System & Platform (ArgoCD, Ingress, CoreDNS)
  - name: system-ondemand
    instanceType: t3.medium
    desiredCapacity: 1
    minSize: 1
    maxSize: 2
    privateNetworking: true
    volumeSize: 30
    volumeType: gp3
    labels:
      role: system
    iam:
      withAddonPolicies:
        imageBuilder: true
        autoScaler: true
        ebs: true

  # Node Group Spot đa dạng instance cho Microservices & Data HA (tối ưu chi phí $200)
  - name: workload-spot
    instanceTypes: ["t3.large", "t3a.large", "m5.large"]
    spot: true
    desiredCapacity: 3
    minSize: 2
    maxSize: 5
    privateNetworking: true
    volumeSize: 50
    volumeType: gp3
    labels:
      role: workload
    iam:
      withAddonPolicies:
        imageBuilder: true
        autoScaler: true
        ebs: true
```

Chạy lệnh khởi tạo (~15–20 phút):
```bash
eksctl create cluster -f eks-cluster.yaml
aws eks update-kubeconfig --region "${AWS_REGION}" --name "${CLUSTER_NAME}"
kubectl get nodes -o wide --show-labels
```

Tạo StorageClass `gp3` mặc định:
```yaml
# gp3-storageclass.yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: gp3
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: ebs.csi.aws.com
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
parameters:
  type: gp3
  encrypted: "true"
```
```bash
kubectl apply -f gp3-storageclass.yaml
```

*(Tùy chọn nâng cao: Cài **AWS Load Balancer Controller** để quản lý NLB/ALB bằng Helm từ `eks/aws-load-balancer-controller`.)*

---

### Bước 3: Cài đặt Ingress Controller (NGINX + AWS NLB) & TLS (cert-manager)

Dùng **1 AWS NLB** duy nhất trỏ vào **NGINX Ingress Controller (2 replicas, Multi-AZ)** để vừa đạt HA, vừa hỗ trợ `ExternalName` (`kong-proxy-ext`) và WebSocket `/ws`, vừa tiết kiệm chi phí Load Balancer:

```bash
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo add jetstack https://charts.jetstack.io
helm repo update

helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx --create-namespace \
  --set controller.replicaCount=2 \
  --set controller.podDisruptionBudget.enabled=true \
  --set controller.podDisruptionBudget.minAvailable=1 \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-type"="nlb" \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-scheme"="internet-facing" \
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-cross-zone-load-balancing-enabled"="true"
```

Lấy địa chỉ DNS của NLB để trỏ bản ghi CNAME/Alias trên Route53 (hoặc Cloudflare):
```bash
kubectl get svc -n ingress-nginx ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
```

Cài **cert-manager** để tự động cấp chứng chỉ HTTPS (Let's Encrypt) miễn phí:
```bash
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager --create-namespace \
  --set crds.enabled=true
```

---

### Bước 4: Triển khai Data Layer HA & Kong API Gateway HA

> **Nguyên tắc HA**: Tất cả StatefulSets (Postgres, Redis, RabbitMQ) đều chạy ở namespace riêng (`postgres`, `redis`, `rabbit`, `kong`), dùng StorageClass `gp3` và `podAntiAffinity` để trải đều qua các AZ.

#### 4.1. PostgreSQL HA (`ns: postgres` — hoặc Amazon RDS Multi-AZ)
- **Nếu chạy in-cluster HA (tiết kiệm nhất cho \$200)**:
  ```bash
  kubectl create namespace postgres
  helm repo add bitnami https://charts.bitnami.com/bitnami
  # Sửa storageClass: gp3 và password an toàn trong values-postgres-ha.yaml
  helm upgrade --install postgres bitnami/postgresql -n postgres \
    -f phase5-architecture-refactor/postgres-ha/values-postgres-ha.yaml \
    --set primary.persistence.storageClass=gp3 \
    --set readReplicas.persistence.storageClass=gp3 \
    --set primary.persistence.size=10Gi \
    --set readReplicas.persistence.size=10Gi
  ```
- **Nếu dùng Amazon RDS PostgreSQL Multi-AZ (chuẩn Production AWS)**:
  Tạo RDS PostgreSQL 15 Multi-AZ trong Private Subnets của VPC EKS, mở Security Group port `5432` từ EKS Node Security Group, tạo 2 database `banking` và `kong`.

#### 4.2. Redis Sentinel HA (`ns: redis`)
```bash
kubectl create namespace redis
helm upgrade --install redis bitnami/redis -n redis \
  -f phase5-architecture-refactor/redis-ha/values-redis-ha.yaml \
  --set master.persistence.storageClass=gp3 \
  --set master.persistence.size=5Gi \
  --set replica.replicaCount=2 \
  --set replica.persistence.storageClass=gp3 \
  --set replica.persistence.size=5Gi
```

#### 4.3. RabbitMQ Cluster HA (`ns: rabbit` — chỉ cần nếu chạy V3 / Phase 8)
```bash
kubectl create namespace rabbit
kubectl create secret generic rabbitmq-secret \
  --from-literal=rabbitmq-username=banking \
  --from-literal=rabbitmq-password='<STRONG_PASSWORD>' \
  -n rabbit

# Deploy 3-node RabbitMQ HA dùng storageClass gp3 (tham khảo phase8-application-v3/rabbitmq/)
```

#### 4.4. Kong API Gateway HA (`ns: kong`)
1. Chạy Job khởi tạo DB `kong`: `phase5-architecture-refactor/kong-ha/kong-db-init-job.yaml` (cập nhật đúng `PGHOST` của Postgres HA / RDS).
2. Cài Kong HA (2 replicas):
   ```bash
   helm repo add kong https://charts.konghq.com
   kubectl create namespace kong
   helm upgrade --install kong kong/kong -n kong \
     -f phase5-architecture-refactor/kong-ha/values-kong-ha.yaml
   ```
3. Import routes vào Kong:
   - Nếu chạy **V2**: apply `phase5-architecture-refactor/kong-ha/kong-import-job.yaml`.
   - Nếu chạy **V3**: apply `phase8-application-v3/kong-ha/kong-import-job.yaml` và restart Kong (`kubectl rollout restart deployment -n kong`).

---

### Bước 5: Quản lý Secrets chuẩn Production (AWS Secrets Manager + ESO)

Không lưu mật khẩu trong `values.yaml`. Dùng **External Secrets Operator (ESO)** đồng bộ tự động từ AWS Secrets Manager vào K8s Secret trong namespace `banking`:

1. **Tạo Secret trên AWS Secrets Manager**:
   ```bash
   aws secretsmanager create-secret \
     --name "banking/prod/app-secrets" \
     --secret-string '{
       "DATABASE_URL": "postgresql://banking:<PG_PASS>@<PG_HOST>:5432/banking",
       "REDIS_URL": "sentinel://:<REDIS_PASS>@redis.redis.svc.cluster.local:26379/0/mymaster",
       "RABBITMQ_URL": "amqp://banking:<RMQ_PASS>@rabbitmq.rabbit.svc.cluster.local:5672/"
     }' \
     --region "${AWS_REGION}"
   ```
2. **Cài External Secrets Operator** qua Helm (`external-secrets/external-secrets`) với IRSA IAM Role chỉ có quyền `secretsmanager:GetSecretValue` trên ARN `banking/prod/*`.
3. **Tạo `ExternalSecret`** trong namespace `banking` để sinh ra 2 K8s Secret mà Helm chart đang chờ sẵn:
   - `banking-db-secret` (keys: `DATABASE_URL`, `REDIS_URL`)
   - `rabbitmq-connection-secret` (key: `RABBITMQ_URL`)

*(Nếu muốn miễn phí hoàn toàn \$0/tháng cho Secret: có thể thay bằng **Bitnami Sealed Secrets** mã hóa secret ngay trong Git.)*

---

### Bước 6: Cài đặt ArgoCD HA & Cấu hình GitOps

```bash
kubectl create namespace argocd
# Bản HA của ArgoCD (multi-replica controller/repo-server/redis-ha)
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/ha/install.yaml
```

Cấu hình Project và **Per-Service Applications** (đã có sẵn trong `phase2-helm-chart/argocd/`):
```bash
kubectl apply -f phase2-helm-chart/argocd/project.yaml -n argocd
# Áp dụng từng Application sau khi đã đổi repoURL sang repo của bạn & thêm values-aws.yaml
kubectl apply -f phase2-helm-chart/argocd/applications/ -n argocd
```

Chạy DB Migration (nếu lần đầu khởi tạo bảng `users`, `transfers`, `notifications`) và seed user test bằng `scripts/seed_users.py`.

---

### Bước 7: Cấu hình CI/CD GitHub Actions ↔ AWS ECR (OIDC)

1. **Tạo IAM OIDC Provider cho GitHub trên AWS** (URL: `https://token.actions.githubusercontent.com`, Audience: `sts.amazonaws.com`).
2. **Tạo IAM Role `github-actions-banking-ecr`** với Trust Policy chỉ cho phép repo của bạn (`repo:<your-user>/banking-demo:ref:refs/heads/main`) và quyền `AmazonEC2ContainerRegistryPowerUser` (giới hạn trên ARN `repository/banking/*`).
3. **Thêm GitHub Repository Secrets / Variables**:
   - `AWS_ROLE_ARN`: `arn:aws:iam::<AWS_ACCOUNT_ID>:role/github-actions-banking-ecr`
   - `AWS_REGION`: `ap-southeast-1`
4. **Cập nhật `.github/workflows/ci.yml`**:
   - Đổi `REGISTRY` sang `${{ env.ECR_REGISTRY }}` và `IMAGE_PREFIX` sang `banking`.
   - Thêm `permissions: { id-token: write, contents: write }`.
   - Thay bước `docker/login-action` (GitLab) bằng:
     ```yaml
     - name: Configure AWS credentials (OIDC)
       uses: aws-actions/configure-aws-credentials@v4
       with:
         role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
         aws-region: ap-southeast-1

     - name: Login to Amazon ECR
       id: login-ecr
       uses: aws-actions/amazon-ecr-login@v2
     ```
   - Chặn build/push nếu Trivy scan phát hiện lỗ hổng `CRITICAL` (`exit-code: '1'` ở stage security scan trước khi cập nhật Helm tag).
5. **Bật Branch Protection trên GitHub (`main`)**:
   - Require Pull Request before merging.
   - Require status checks từ `.github/workflows/devsecops-pr.yml` (`Lint`, `Test`, `SAST (Trivy)`, `SAST (Bandit)`, `Dependency Scan`, `Secrets Scan`, `CodeQL`).

**Test luồng End-to-End**:
1. Tạo branch `feat/test-aws-cicd` → sửa nhỏ 1 service (ví dụ thêm log ở `auth-service`) → tạo PR vào `main`.
2. Kiểm tra `DevSecOps Pipeline` tự chạy & pass hết các cổng bảo mật.
3. Merge PR vào `main` → `CI` chỉ build duy nhất `auth-service` → push lên ECR với tag `<git-sha-7>` → auto-commit cập nhật `phase2-helm-chart/banking-demo/charts/auth-service/values.yaml`.
4. **ArgoCD** phát hiện `auth-service` bị `OutOfSync` → tự động Rolling Update trên EKS HA với **0 downtime**.

---

### Bước 8: Observability, Autoscaling & Bảo mật Production

1. **Monitoring & Logging Stack (`ns: monitoring`)**:
   - Cài `kube-prometheus-stack` (Prometheus + Grafana + Alertmanager) với `storageClass: gp3` (retention 7 ngày để tiết kiệm ổ đĩa).
   - Cài **Loki + Promtail** thu thập JSON structured logs (tận dụng các event `http_request`, `rmq_publish`, `transfer_success` đã viết sẵn trong Phase 8).
   - Cài **Tempo + OpenTelemetry Collector** tại `opentelemetry-collector.monitoring.svc.cluster.local:4317` (đúng với `OTEL_EXPORTER_OTLP_ENDPOINT` đã khai báo trong `charts/*/values.yaml`).
2. **Autoscaling**:
   - Cài `metrics-server` + cấu hình HPA cho các microservices (`minReplicas: 2`, `maxReplicas: 6`, target CPU 70%).
   - Nếu chạy V3: cài **KEDA** (`phase3-monitoring-keda`) scale `auth/account/transfer-service` theo số lượng message trong hàng đợi RabbitMQ.
3. **NetworkPolicy & PodSecurity**:
   - Áp dụng Kubernetes `NetworkPolicy` default-deny trong namespace `banking`, chỉ cho phép:
     - `ingress-nginx` → `frontend:80`
     - `kong` → `api-producer:8080` và `notification-service:8004`
     - `banking` pods → `postgres:5432`, `redis:6379/26379`, `rabbitmq:5672`, `otel-collector:4317`, DNS `53`.

---

## 6. Kiểm chứng HA & Checklist Dọn Dẹp Tài Nguyên

### 6.1. Kịch bản Test HA thực tế trên EKS

Để chứng minh cụm thực sự đạt chuẩn Production HA, thực hiện 4 bài test sau trong lúc chạy script tạo tải `scripts/random_transfers.py`:

| Bài test | Lệnh thực hiện | Kết quả kỳ vọng |
| :--- | :--- | :--- |
| **1. Pod Failure** | `kubectl delete pod -n banking -l app=transfer-service --wait=false` | 0% lỗi HTTP 5xx (nhờ 2+ replicas + readinessProbe + PDB). |
| **2. Node/AZ Drain** | `kubectl drain <node-name> --ignore-daemonsets --delete-emptydir-data` | Pod tự di chuyển sang AZ khác, không gián đoạn dịch vụ. |
| **3. Redis Failover** | Xóa pod `redis-node-0` (master) trong `ns: redis` | Sentinel bầu master mới trong ~10–15s, app tự reconnect không cần restart. |
| **4. Zero-Downtime Deploy** | Merge 1 PR sửa `auth-service` | GitHub Actions → ECR → ArgoCD rolling update mượt mà, `random_transfers.py` không rớt request. |

### 6.2. Checklist Dọn Dẹp (QUAN TRỌNG trước khi hết \$200 Credit)

Để tránh AWS tiếp tục trừ tiền vào thẻ tín dụng sau khi hết \$200 credit, **bắt buộc xóa theo đúng thứ tự** (xóa LoadBalancer và PVC trong K8s TRƯỚC khi xóa EKS cluster để tránh bị "mồ côi" NLB/EBS vẫn tính tiền):

```bash
# 1. Xóa toàn bộ ứng dụng & Ingress (giải phóng AWS NLB)
kubectl delete -f phase2-helm-chart/argocd/applications/ -n argocd
helm uninstall ingress-nginx -n ingress-nginx
helm uninstall kong -n kong
helm uninstall postgres -n postgres
helm uninstall redis -n redis
helm uninstall kube-prometheus-stack -n monitoring

# 2. Xóa toàn bộ PVC (giải phóng AWS EBS volumes)
kubectl delete pvc --all -A

# 3. Kiểm tra AWS Console xem NLB/ALB và EBS Volumes đã bị xóa sạch chưa (đợi 2-3 phút)

# 4. Xóa RDS / ElastiCache / Amazon MQ (nếu có dùng Phương án B)

# 5. Xóa EKS Cluster + Node Groups + VPC + NAT Gateway
eksctl delete cluster --name "${CLUSTER_NAME}" --region "${AWS_REGION}"

# 6. Xóa ECR Repositories & Secrets Manager
for repo in auth-service account-service transfer-service notification-service frontend api-producer; do
  aws ecr delete-repository --repository-name "banking/${repo}" --force --region "${AWS_REGION}"
done
```

---

## Tóm tắt Lộ trình Thực hiện Đề xuất

1. **Ngày 1**: Fork repo → Sửa Helm chart (`gp3`, `values-aws.yaml`, `replicas >= 2`, `PDB`, `TopologySpread`) + Tạo ECR + Chạy `eksctl create cluster` + Cài NGINX Ingress & Data Layer HA.
2. **Ngày 2**: Cài External Secrets + ArgoCD HA + Cấu hình GitHub Actions OIDC → Test full luồng Commit → PR DevSecOps → Build ECR → ArgoCD Auto-Sync.
3. **Ngày 3**: Cài Prometheus/Grafana/Loki/Tempo + Chạy tải (`scripts/random_transfers.py`) + Thực hiện 4 bài test HA Failover.
4. **Trước ngày hết Credit**: Chụp lại kiến trúc, dashboard Grafana, logs ArgoCD/CI để làm tài liệu/portfolio → Chạy Checklist Dọn Dẹp ở Mục 6.2.
