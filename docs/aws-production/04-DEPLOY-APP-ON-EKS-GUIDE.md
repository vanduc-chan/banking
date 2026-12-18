# 04. Hướng Dẫn Cài Đặt Ứng Dụng Banking, Kong HA, CI/CD & ArgoCD Lên Cụm EKS (PowerShell)

> Tài liệu này được điền sẵn các thông số thực tế từ cụm AWS của bạn (`Account: 309965489233`, `EKS: banking-prod-eks`, `Region: ap-southeast-1`, `Repo: vanduc-chan/banking`) để bạn chỉ việc copy-paste từng bước trên Windows PowerShell và chạy thực hành.

---

## Kiểm tra nhanh trước khi bắt đầu

Mở PowerShell tại thư mục gốc dự án `e:\Antigravity\Banking Backend\banking` và kiểm tra cụm EKS:
```powershell
kubectl get nodes -L topology.kubernetes.io/zone,role
```
*(Đảm bảo cả 3 node đều ở trạng thái `Ready` trên 3 AZ `ap-southeast-1a / 1b / 1c`.)*

---

## Bước 1: Tạo StorageClass `gp3` & Cài NGINX Ingress Controller (Lấy URL Web công khai)

### 1.1. Tạo StorageClass `gp3` mặc định cho ổ cứng EBS
```powershell
@"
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
"@ | kubectl apply -f -
```

### 1.2. Cài NGINX Ingress Controller HA (2 replicas) + AWS Network Load Balancer
```powershell
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo add external-secrets https://charts.external-secrets.io
helm repo add kong https://charts.konghq.com
helm repo update

helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx `
  --namespace ingress-nginx --create-namespace `
  --set controller.replicaCount=2 `
  --set controller.podDisruptionBudget.enabled=true `
  --set controller.podDisruptionBudget.minAvailable=1 `
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-type"="nlb" `
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-scheme"="internet-facing" `
  --set controller.service.annotations."service\.beta\.kubernetes\.io/aws-load-balancer-cross-zone-load-balancing-enabled"="true"
```

### 1.3. Lấy địa chỉ URL công khai (AWS NLB DNS)
Đợi ~1–2 phút rồi chạy lệnh sau để lấy địa chỉ truy cập web của bạn:
```powershell
$NLB_DNS = kubectl get svc -n ingress-nginx ingress-nginx-controller -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
Write-Output "URL Web của bạn: http://$NLB_DNS"
```
*(Lưu lại giá trị `$NLB_DNS` này — dạng `xxxx.elb.ap-southeast-1.amazonaws.com` — để dùng ở Bước 5!)*

---

## Bước 2: Cài External Secrets Operator (Đồng bộ mật khẩu từ AWS Secrets Manager)

### 2.1. Cài External Secrets Operator
```powershell
helm upgrade --install external-secrets external-secrets/external-secrets `
  --namespace external-secrets --create-namespace `
  --set installCRDs=true
```
Đợi ~30 giây kiểm tra pod chạy xong:
```powershell
kubectl get pods -n external-secrets
```

### 2.2. Tạo namespace `banking` & đồng bộ Secret từ `banking/prod/app-secrets`
Mở file `phase2-helm-chart/banking-demo/aws-external-secrets.yaml`, thay `<ESO_IRSA_ROLE_ARN>` bằng:
```text
arn:aws:iam::309965489233:role/banking-prod-external-secrets
```
Sau đó chạy:
```powershell
kubectl create namespace banking
kubectl apply -f phase2-helm-chart/banking-demo/aws-external-secrets.yaml

# Kiểm tra trạng thái đồng bộ (phải thấy STATUS = SecretSynced)
kubectl get externalsecret,secret -n banking
```
Khi thấy 2 secret **`banking-db-secret`** và **`rabbitmq-connection-secret`** xuất hiện là thành công!

---

## Bước 3: Cài Kong API Gateway HA (`ns: kong`) kết nối RDS Multi-AZ

### 3.1. Tạo database `kong` bên trong Amazon RDS PostgreSQL
Chạy 1 pod tạm dùng đúng mật khẩu trong `banking-db-secret` (qua SSL):
```powershell
kubectl run pg-init --rm -i --restart=Never -n banking --image=postgres:15-alpine `
  --env="PGHOST=banking-prod-postgres.cnsu8cgae0gr.ap-southeast-1.rds.amazonaws.com" `
  --env="PGUSER=banking" `
  --env="PGSSLMODE=require" `
  --overrides='{"spec":{"containers":[{"name":"pg-init","image":"postgres:15-alpine","command":["sh","-c","psql -d postgres -tc \"SELECT 1 FROM pg_database WHERE datname = '\''kong'\''\" | grep -q 1 || psql -d postgres -c \"CREATE DATABASE kong;\""],"env":[{"name":"PGHOST","value":"banking-prod-postgres.cnsu8cgae0gr.ap-southeast-1.rds.amazonaws.com"},{"name":"PGUSER","value":"banking"},{"name":"PGSSLMODE","value":"require"},{"name":"PGPASSWORD","valueFrom":{"secretKeyRef":{"name":"banking-db-secret","key":"PG_PASSWORD"}}}]}]}}'
```

### 3.2. Copy Secret DB sang namespace `kong` & cài Kong HA (2 replicas)
```powershell
kubectl create namespace kong

# Copy mật khẩu RDS sang namespace kong để Kong dùng
$PG_PASS = kubectl get secret banking-db-secret -n banking -o jsonpath='{.data.PG_PASSWORD}'
$PG_PASS_PLAIN = [System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($PG_PASS))
kubectl create secret generic kong-pg-secret --from-literal=password="$PG_PASS_PLAIN" -n kong

# Cài Kong HA (2 replicas, bật SSL kết nối RDS)
helm upgrade --install kong kong/kong -n kong `
  --set ingressController.enabled=false `
  --set postgresql.enabled=false `
  --set replicaCount=2 `
  --set image.repository=kong `
  --set image.tag="3.4" `
  --set admin.enabled=true `
  --set admin.type=ClusterIP `
  --set proxy.enabled=true `
  --set proxy.type=ClusterIP `
  --set env.database=postgres `
  --set env.pg_host="banking-prod-postgres.cnsu8cgae0gr.ap-southeast-1.rds.amazonaws.com" `
  --set env.pg_port="5432" `
  --set env.pg_database="kong" `
  --set env.pg_user="banking" `
  --set env.pg_ssl="on" `
  --set env.pg_ssl_verify="off" `
  --set env.pg_password.valueFrom.secretKeyRef.name=kong-pg-secret `
  --set env.pg_password.valueFrom.secretKeyRef.key=password `
  --set migrations.preUpgrade=true
```
Kiểm tra Kong chạy 2 pod `Running`:
```powershell
kubectl get pods -n kong
```

### 3.3. Nạp cấu hình Routes cho Kong (V3: `/api/*` → `api-producer`, `/ws` → `notification-service`)
Chạy lệnh này để gọi trực tiếp Kong Admin API nội bộ tạo 2 service & 2 route:
```powershell
kubectl run kong-setup --rm -i --restart=Never -n kong --image=curlimages/curl:8.11.0 -- sh -c '
  curl -sf -X POST http://kong-kong-admin:8001/services \
    -d name=api-producer -d url=http://api-producer.banking.svc.cluster.local:8080 && \
  curl -sf -X POST http://kong-kong-admin:8001/services/api-producer/routes \
    -d name=api-route -d "paths[]=/api" -d strip_path=false && \
  curl -sf -X POST http://kong-kong-admin:8001/services \
    -d name=notification-service -d url=http://notification-service.banking.svc.cluster.local:8004 && \
  curl -sf -X POST http://kong-kong-admin:8001/services/notification-service/routes \
    -d name=notification-ws-route -d "paths[]=/ws" -d strip_path=false
'
```

---

## Bước 4: Cấu hình GitHub Actions CI/CD (OIDC) & Push 6 Images lên Amazon ECR

### 4.1. Thêm Secret `AWS_ROLE_ARN` trên GitHub
1. Vào GitHub repo của bạn: `https://github.com/vanduc-chan/banking` → **Settings** → **Secrets and variables** → **Actions**.
2. Bấm **New repository secret**:
   - **Name**: `AWS_ROLE_ARN`
   - **Secret**: `arn:aws:iam::309965489233:role/banking-prod-github-actions-ecr`
3. Bấm **Add secret**.

### 4.2. Push code lên GitHub & kích hoạt build toàn bộ 6 images V3 lên ECR
```powershell
git remote add origin https://github.com/vanduc-chan/banking.git
git push -u origin main
```
Sau khi push xong:
1. Vào tab **Actions** trên GitHub → chọn workflow **`CI`** → bấm **Run workflow**.
2. Chọn:
   - **Version to build**: **`v3`**
   - **Services**: **`all`**
   - **force_push**: tích **`true`**
3. Bấm **Run workflow** → đợi ~3–4 phút để GitHub Actions build và push toàn bộ 6 images (`api-producer`, `auth-service`, `account-service`, `transfer-service`, `notification-service`, `frontend`) lên Amazon ECR!

*(Kiểm tra trên AWS Console → **ECR** xem cả 6 repo đã có tag `latest` và `<git-sha>` chưa.)*

---

## Bước 5: Deploy Ứng Dụng Banking Lên EKS HA

### 5.1. Điền thông số vào `phase2-helm-chart/banking-demo/values-aws-managed.yaml`
Mở file `phase2-helm-chart/banking-demo/values-aws-managed.yaml` và thay:
- Toàn bộ `<AWS_ACCOUNT_ID>` → **`309965489233`**
- Toàn bộ `<YOUR_DOMAIN_OR_NLB_DNS>` → giá trị **`$NLB_DNS`** bạn lấy ở Bước 1.3 (lưu ý: nếu chưa gắn domain HTTPS, đổi `https://<YOUR_DOMAIN_OR_NLB_DNS>` thành `http://<NLB_DNS>` trong `corsOrigins`).

### 5.2. Cài ứng dụng bằng Helm (Nhanh nhất — thấy web chạy ngay!)
```powershell
helm upgrade --install banking-demo phase2-helm-chart/banking-demo `
  -n banking `
  -f phase2-helm-chart/banking-demo/charts/common/values.yaml `
  -f phase2-helm-chart/banking-demo/charts/auth-service/values.yaml `
  -f phase2-helm-chart/banking-demo/charts/account-service/values.yaml `
  -f phase2-helm-chart/banking-demo/charts/transfer-service/values.yaml `
  -f phase2-helm-chart/banking-demo/charts/notification-service/values.yaml `
  -f phase2-helm-chart/banking-demo/charts/frontend/values.yaml `
  -f phase2-helm-chart/banking-demo/charts/api-producer/values.yaml `
  -f phase2-helm-chart/banking-demo/values-aws-managed.yaml `
  --set auth-service.image.tag=latest `
  --set account-service.image.tag=latest `
  --set transfer-service.image.tag=latest `
  --set notification-service.image.tag=latest `
  --set frontend.image.tag=latest `
  --set api-producer.image.tag=latest
```

### 5.3. Tạo bảng Database lần đầu (chỉ chạy 1 lần duy nhất)
Vì chúng ta đã tắt `AUTO_CREATE_TABLES=false` chuẩn Production, chạy lệnh này 1 lần để tạo 3 bảng `users`, `transfers`, `notifications` trên Amazon RDS:
```powershell
$AUTH_POD = kubectl get pod -n banking -l app=auth-service -o jsonpath='{.items[0].metadata.name}'
kubectl exec -n banking $AUTH_POD -- python -c "from common.db import Base, engine; import common.models; Base.metadata.create_all(bind=engine); print('TABLES_CREATED_OK')"
```

### 5.4. Kiểm tra toàn bộ Pods & Mở Web Banking!
```powershell
kubectl get pods,pdb,ingress -n banking -o wide
```
Khi thấy toàn bộ 12 pods (mỗi service 2 replicas rải đều qua các AZ) đều ở trạng thái **`Running (1/1)`**:
👉 **Mở trình duyệt vào `http://<NLB_DNS>`**, đăng ký 2 tài khoản, đăng nhập ở 2 tab khác nhau và thử **chuyển tiền** để xem thông báo WebSocket nhảy realtime!

---

## Bước 6: Cài ArgoCD HA (Hoàn thiện full luồng GitOps tự động deploy khi commit)

Sau khi web đã chạy ngon, cài thêm **ArgoCD HA** để mỗi lần bạn sửa code → merge PR vào `main` → GitHub Actions build ECR + sửa tag → ArgoCD tự rollout lên EKS:

```powershell
kubectl create namespace argocd
kubectl apply -n argocd -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/ha/install.yaml

# Đợi các pod ArgoCD Running
kubectl get pods -n argocd

# Lấy mật khẩu admin mặc định của ArgoCD
$ARGO_PASS = kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}"
[System.Text.Encoding]::UTF8.GetString([System.Convert]::FromBase64String($ARGO_PASS))

# Mở giao diện ArgoCD tại https://localhost:8080 (username: admin)
kubectl port-forward svc/argocd-server -n argocd 8080:443
```

Trong `phase2-helm-chart/argocd/project.yaml` và `phase2-helm-chart/argocd/applications/*.yaml`, đổi `repoURL` sang `https://github.com/vanduc-chan/banking.git` và thêm `- values-aws-managed.yaml` vào cuối danh sách `valueFiles`, rồi apply:
```powershell
kubectl apply -f phase2-helm-chart/argocd/project.yaml -n argocd
kubectl apply -f phase2-helm-chart/argocd/applications/ -n argocd
```

---

## Bước 7: Test HA Thực Tế & Dọn Dẹp Khi Học Xong

### Test HA (thử xóa pod lúc web đang mở — web vẫn chạy 0 downtime!):
```powershell
kubectl delete pod -n banking -l app=transfer-service --wait=false
kubectl get pods -n banking -w
```

### Nhắc lệnh dọn dẹp (QUAN TRỌNG trước khi hết \$200 Credit!)
```powershell
# 1. Xóa Ingress/NLB và PVC trong EKS TRƯỚC
kubectl delete ingress --all -A
helm uninstall ingress-nginx -n ingress-nginx
kubectl delete pvc --all -A

# Đợi ~2 phút rồi chạy Terraform destroy
cd "e:\Antigravity\Banking Backend\banking\infra\terraform"
terraform destroy
```
