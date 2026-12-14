
# Stage 1: Build dependencies
FROM python:3.11.18-slim-bookworm AS builder

WORKDIR /build

RUN python -m venv /opt/venv

ENV PATH="/opt/venv/bin:$PATH"

COPY requirements.txt .

RUN pip install --no-cache-dir -r requirements.txt


# Stage 2: Production image
FROM python:3.11.18-slim-bookworm AS production

WORKDIR /app

ARG VERSION=1.0.0
ARG VCS_REF=unknown

# OCI image metadata
LABEL org.opencontainers.image.title="DevOps Candidate Assessment" \
      org.opencontainers.image.description="FastAPI production deployment assessment" \
      org.opencontainers.image.version="${VERSION}" \
      org.opencontainers.image.revision="${VCS_REF}" \
      org.opencontainers.image.source="https://github.com/rahatislamld/devops-candidate-assessment"

# Create non-root user
RUN useradd --system --create-home --uid 10001 appuser

# Copy dependencies and application
COPY --from=builder /opt/venv /opt/venv
COPY --chown=appuser:appuser app/ ./app/

ENV PATH="/opt/venv/bin:$PATH"
ENV PYTHONDONTWRITEBYTECODE=1
ENV PYTHONUNBUFFERED=1
ENV PORT=8000
ENV LOG_LEVEL=INFO
ENV ENVIRONMENT=production
ENV APP_VERSION=${VERSION}

USER 10001:10001

EXPOSE 8000

# Container health check
HEALTHCHECK --interval=30s \
            --timeout=5s \
            --start-period=10s \
            --retries=3 \
            CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8000/health', timeout=3)"]

CMD ["sh", "-c", "exec uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000} --no-access-log"]
