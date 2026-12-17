# 03. Hướng Dẫn Sửa Source Code Chuẩn Production Cho Full AWS Managed HA

> Khi chuyển từ môi trường Docker Compose / K8s on-prem lên **Full AWS Managed HA** (EKS Multi-AZ + RDS Multi-AZ + ElastiCache TLS + Amazon MQ AMQPS), có **7 điểm quan trọng trong source code, Dockerfile, Helm Chart và CI/CD** bạn cần chỉnh sửa để hệ thống chạy ổn định, không bị lỗi TLS, không rò rỉ thông tin và không downtime khi AWS failover.

---

## 1. Chặn Race Condition khi khởi tạo bảng DB (`create_all`)

**Vấn đề trong code hiện tại:**  
Trong `phase4-application-v2/services/*/main.py` (dòng 20) và `phase8-application-v3/services/*/main.py` (dòng 27):
```python
Base.metadata.create_all(bind=engine)
```
Lệnh này chạy ngay lúc import module. Khi EKS khởi động đồng thời **8–12 pods** (HA multi-replica) cùng trỏ vào Amazon RDS, các pod sẽ chạy `CREATE TABLE` đè lên nhau gây lỗi PostgreSQL `UniqueViolation` hoặc khiến pod CrashLoopBackOff nếu RDS đang failover.

**Cách sửa chuẩn Production:**  
Bọc `create_all` sau biến môi trường `AUTO_CREATE_TABLES` (mặc định `false` trên Production), và chạy migration 1 lần duy nhất qua Helm Job `db-migration-job.yaml` đã có sẵn trong chart:

```python
# Trong services/*/main.py (cả V2 và V3)
if os.getenv("AUTO_CREATE_TABLES", "false").lower() == "true":
    Base.metadata.create_all(bind=engine)
```

---

## 2. Tách `/health/live` & `/health/ready` + Trả HTTP `503` khi lỗi

**Vấn đề nghiêm trọng phát hiện trong code hiện tại:**  
Xem `phase8-application-v3/services/auth-service/main.py` (dòng 181–196):
```python
@app.get("/health")
async def health():
    try:
        ...
        return {"status": "healthy", "database": db_status, "redis": "ok"}
    except Exception as e:
        return {"status": "unhealthy", "error": str(e)}  # <-- VẪN TRẢ HTTP 200 OK!
```
Kubernetes `readinessProbe` **chỉ kiểm tra HTTP Status Code** (`200–399` = khỏe). Việc trả `200 OK` kèm JSON `"unhealthy"` khiến EKS **vẫn tiếp tục đẩy traffic vào pod đang mất kết nối RDS/Redis**!

**Cách sửa chuẩn Production:**
```python
from fastapi.responses import JSONResponse

@app.get("/health/live")
async def liveness():
    """Liveness: chỉ kiểm tra process Python còn sống — KHÔNG check DB/Redis
    (tránh K8s kill hàng loạt pod khi RDS Multi-AZ đang failover ~30s)."""
    return {"status": "alive"}

@app.get("/health")
@app.get("/health/ready")
async def readiness():
    """Readiness: kiểm tra DB + Redis. Nếu lỗi trả HTTP 503 để K8s tạm ngừng gửi traffic."""
    checks = {"database": "ok", "redis": "ok"}
    healthy = True

    try:
        if not redis:
            raise RuntimeError("Redis not initialized")
        await redis.ping()
    except Exception:
        checks["redis"] = "error"
        healthy = False

    db = SessionLocal()
    try:
        db.execute(select(1))
    except Exception:
        checks["database"] = "error"
        healthy = False
    finally:
        db.close()

    status_code = 200 if healthy else 503
    return JSONResponse(
        status_code=status_code,
        content={"status": "healthy" if healthy else "unhealthy", **checks},
    )
```

---

## 3. Không để lộ chi tiết lỗi nội bộ ra Client (Security)

**Vấn đề trong `phase8-application-v3/services/*/main.py` (dòng 146):**
```python
await store_response(redis, body["correlation_id"], {"status": 500, "body": {"detail": str(e)}}, logger=logger)
```
Trả thẳng `str(e)` ra response có thể làm lộ câu lệnh SQL, hostname RDS hoặc stack trace cho kẻ tấn công.

**Cách sửa:** Log chi tiết lỗi nội bộ (đã có `log_error_event`), nhưng chỉ trả thông báo chung cho client:
```python
await store_response(
    redis,
    body["correlation_id"],
    {"status": 500, "body": {"detail": "Internal server error"}},
    logger=logger,
)
```

---

## 4. Tương thích TLS/SSL với Full AWS Managed Services

Khi chạy **Full AWS Managed HA**, cả 3 dịch vụ đều bật mã hóa đường truyền (TLS):
1. **Amazon RDS (`rds.force_ssl = 1`)**:
   - `DATABASE_URL` có đuôi `?sslmode=require`.
   - `common/db.py` dùng `psycopg[binary]==3.2.1` → **tự hỗ trợ `?sslmode=require`**, không cần sửa code Python!
   - Với **Kong** (`phase5-architecture-refactor/kong-ha/values-kong-ha.yaml`), **bắt buộc đổi**:
     ```yaml
     env:
       pg_host: "<RDS_ENDPOINT>"
       pg_ssl: "on"
       pg_ssl_verify: "off"
       # Không hardcode pg_password — đọc từ K8s Secret do ESO sync:
       pg_password:
         valueFrom:
           secretKeyRef:
             name: banking-db-secret
             key: PG_PASSWORD
     ```
2. **Amazon ElastiCache Redis (`transit_encryption_enabled = true`)**:
   - `REDIS_URL` dùng scheme **`rediss://:<AUTH_TOKEN>@<PRIMARY_ENDPOINT>:6379/0`**.
   - `common/redis_utils.py` dùng `Redis.from_url(url, decode_responses=True)` → **tự hỗ trợ `rediss://`** miễn là container có gói `ca-certificates`.
3. **Amazon MQ for RabbitMQ (`amqps://`, port `5671`) — CHỈ V3**:
   - Amazon MQ **KHÔNG hỗ trợ `amqp://` (port 5672)**, bắt buộc `amqps://`.
   - `aio_pika.connect_robust(RABBITMQ_URL)` tự bật TLS khi gặp `amqps://` nếu container có `ca-certificates`.
   - Ngoài ra, để hỗ trợ **Quorum Queues** khi chạy Amazon MQ `CLUSTER_MULTI_AZ`, cập nhật nhẹ hàm `declare_queue` trong `phase8-application-v3/common/rabbitmq_utils.py` và các consumer:
     ```python
     QUEUE_TYPE = os.getenv("RABBITMQ_QUEUE_TYPE", "classic") # đặt "quorum" khi dùng Amazon MQ Cluster
     queue_args = {"x-queue-type": "quorum"} if QUEUE_TYPE == "quorum" else {}
     queue = await channel.declare_queue(queue_name, durable=True, arguments=queue_args)
     ```

---

## 5. Hardening Dockerfile (Cài `ca-certificates` + Chạy Non-Root User)

**Vấn đề trong Dockerfile hiện tại** (ví dụ `phase8-application-v3/services/auth-service/Dockerfile`):
- Chưa cài `ca-certificates` (dễ lỗi TLS khi gọi RDS/ElastiCache/Amazon MQ).
- Container đang chạy bằng user **`root`** (vi phạm chuẩn Kubernetes PodSecurity Restricted).

**Mẫu Dockerfile chuẩn Production (áp dụng cho tất cả Python microservices & `api-producer`):**
```dockerfile
FROM python:3.11-slim

# 1. Cài ca-certificates cho TLS (RDS / ElastiCache / Amazon MQ) và curl cho healthcheck
RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/*

# 2. Tạo non-root user (UID 1000)
RUN groupadd -r -g 1000 appuser && useradd -r -u 1000 -g appuser appuser

WORKDIR /app

# 3. Cài dependencies trước để tận dụng Docker Layer Cache
COPY phase8-application-v3/common/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

# 4. Copy source code và phân quyền cho appuser
COPY --chown=appuser:appuser phase8-application-v3/common /app/common
COPY --chown=appuser:appuser phase8-application-v3/services/auth-service /app

USER 1000

EXPOSE 8001
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8001", "--proxy-headers"]
```

---

## 6. Nâng cấp Helm Chart cho EKS Multi-AZ HA

Trong `phase2-helm-chart/banking-demo/`:

1. **Bổ sung `topologySpreadConstraints` và `livenessProbe`** vào các Deployment (`templates/*-deployment.yaml`):
   ```yaml
   spec:
     template:
       spec:
         terminationGracePeriodSeconds: 30
         topologySpreadConstraints:
           - maxSkew: 1
             topologyKey: topology.kubernetes.io/zone
             whenUnsatisfiable: ScheduleAnyway
             labelSelector:
               matchLabels:
                 app: {{ include "banking-demo.auth-service.fullname" . }}
         containers:
           - name: auth-service
             livenessProbe:
               httpGet:
                 path: /health/live
                 port: {{ $svc.service.port }}
               initialDelaySeconds: 15
               periodSeconds: 20
             readinessProbe:
               httpGet:
                 path: /health/ready
                 port: {{ $svc.service.port }}
               initialDelaySeconds: 10
               periodSeconds: 10
   ```

2. **Tạo `PodDisruptionBudget` (`templates/pdb.yaml`)** cho mỗi service để đảm bảo Spot Node thu hồi hoặc nâng cấp EKS không bao giờ làm sập toàn bộ pods:
   ```yaml
   apiVersion: policy/v1
   kind: PodDisruptionBudget
   metadata:
     name: auth-service-pdb
     namespace: {{ .Release.Namespace }}
   spec:
     minAvailable: 1
     selector:
       matchLabels:
         app: auth-service
   ```

3. **Tạo file `values-aws-managed.yaml`** dùng chung với ArgoCD:
   - Đặt `secret.enabled: false` (dùng External Secrets Operator đồng bộ từ AWS Secrets Manager `banking/prod/app-secrets`).
   - Đặt `frontend.replicas: 2` (hiện tại đang là `1`).
   - Cập nhật `ingress.className: nginx` và `ingress.host` theo domain thật (hoặc DNS của AWS NLB).
   - Cập nhật `image.repository` của 6 service sang `<AWS_ACCOUNT_ID>.dkr.ecr.ap-southeast-1.amazonaws.com/banking/<service>`.

---

## 7. Chuyển GitHub Actions (`.github/workflows/ci.yml`) sang Amazon ECR + OIDC

Sửa 3 chỗ trong `.github/workflows/ci.yml`:

1. **Thêm quyền OIDC ở đầu file**:
   ```yaml
   permissions:
     id-token: write
     contents: write
   ```

2. **Đổi `env`** (xóa GitLab Registry):
   ```yaml
   env:
     AWS_REGION: ap-southeast-1
     IMAGE_PREFIX: banking
   ```

3. **Trong job `push-images`**, thay bước `Log in to GitLab Container Registry` bằng:
   ```yaml
   - name: Configure AWS credentials via OIDC
     if: steps.should-push.outputs.push == 'true' && steps.check-artifact.outputs.exists == 'true'
     uses: aws-actions/configure-aws-credentials@v4
     with:
       role-to-assume: ${{ secrets.AWS_ROLE_ARN }}
       aws-region: ${{ env.AWS_REGION }}

   - name: Login to Amazon ECR
     if: steps.should-push.outputs.push == 'true' && steps.check-artifact.outputs.exists == 'true'
     id: login-ecr
     uses: aws-actions/amazon-ecr-login@v2
   ```
   Và đổi biến `images:` trong `docker/metadata-action@v5` sang:
   `${{ steps.login-ecr.outputs.registry }}/${{ env.IMAGE_PREFIX }}/${{ matrix.service }}`.

4. **Cuối cùng, đổi `repoURL`** trong `phase2-helm-chart/argocd/applications/*.yaml` từ `https://github.com/kevinram164/banking-demo.git` sang URL repo GitHub của bạn để hoàn tất vòng tròn **Commit → PR DevSecOps → Build & Push ECR → Auto-update Helm Tag → ArgoCD Auto-Sync lên EKS HA**!
