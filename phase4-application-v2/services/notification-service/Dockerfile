FROM python:3.11-slim

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd -r -g 1000 appuser \
    && useradd -r -u 1000 -g appuser appuser

WORKDIR /app

COPY phase4-application-v2/common/requirements.txt /app/requirements.txt
RUN pip install --no-cache-dir -r /app/requirements.txt

COPY --chown=appuser:appuser phase4-application-v2/common /app/common
COPY --chown=appuser:appuser phase4-application-v2/services/notification-service /app

USER 1000

EXPOSE 8004
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8004", "--proxy-headers"]
