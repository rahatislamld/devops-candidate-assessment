
import json
import logging
import os
import time
from contextlib import asynccontextmanager
from datetime import UTC, datetime

from fastapi import FastAPI, Request, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest

# Environment-based configuration
PORT = int(os.getenv("PORT", "8000"))
LOG_LEVEL = os.getenv("LOG_LEVEL", "INFO").upper()
ENVIRONMENT = os.getenv("ENVIRONMENT", "development")
APP_VERSION = os.getenv("APP_VERSION", "1.0.0")


# Structured JSON logging
class JSONFormatter(logging.Formatter):
    def format(self, record):
        log_data = {
            "timestamp": datetime.now(UTC).isoformat(),
            "level": record.levelname,
            "logger": record.name,
            "message": record.getMessage(),
            "environment": ENVIRONMENT,
        }

        for field in ("method", "path", "status_code", "duration_seconds"):
            if hasattr(record, field):
                log_data[field] = getattr(record, field)

        return json.dumps(log_data)


handler = logging.StreamHandler()
handler.setFormatter(JSONFormatter())

logging.basicConfig(
    level=LOG_LEVEL,
    handlers=[handler],
    force=True,
)

logger = logging.getLogger("app")

# Send Uvicorn's own messages through the same JSON handler
for name in ("uvicorn", "uvicorn.error"):
    uvicorn_logger = logging.getLogger(name)
    uvicorn_logger.handlers = []
    uvicorn_logger.propagate = True


# Prometheus metrics
REQUEST_COUNT = Counter(
    "http_requests_total",
    "Total HTTP requests",
    ["method", "status"],
)

ERROR_COUNT = Counter(
    "http_errors_total",
    "Total HTTP errors",
    ["method", "status"],
)

REQUEST_LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds",
    ["method"],
)


# Application lifecycle
@asynccontextmanager
async def lifespan(app: FastAPI):
    logger.info("Application starting")
    yield
    logger.info("Application shutting down gracefully")


app = FastAPI(
    title="DevOps Candidate Assessment",
    version=APP_VERSION,
    lifespan=lifespan,
)


# Request monitoring middleware
@app.middleware("http")
async def monitor_requests(request: Request, call_next):
    start_time = time.perf_counter()
    method = request.method
    status_code = 500

    try:
        response = await call_next(request)
        status_code = response.status_code
        return response

    finally:
        duration = time.perf_counter() - start_time

        # Avoid counting Prometheus scrape requests themselves
        if request.url.path != "/metrics":
            status = str(status_code)

            REQUEST_COUNT.labels(
                method=method,
                status=status,
            ).inc()

            if status_code >= 400:
                ERROR_COUNT.labels(
                    method=method,
                    status=status,
                ).inc()

            REQUEST_LATENCY.labels(method=method).observe(duration)

            if status_code >= 500:
                level = logging.ERROR
            elif status_code >= 400:
                level = logging.WARNING
            else:
                level = logging.INFO

            logger.log(
                level,
                "request_completed",
                extra={
                    "method": method,
                    "path": request.url.path,
                    "status_code": status_code,
                    "duration_seconds": round(duration, 4),
                },
            )


# Root endpoint
@app.get("/")
async def root():
    return {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": APP_VERSION,
    }


# Health endpoint
@app.get("/health")
async def health():
    return {"status": "healthy"}


# Produces a 500 on demand to test alerts; disabled unless explicitly enabled
@app.get("/debug/error", include_in_schema=False)
async def debug_error():
    if os.getenv("ENABLE_DEBUG_ENDPOINTS", "false").lower() != "true":
        return Response(status_code=404)

    logger.error("simulated failure requested")
    return Response(status_code=500)


# Prometheus metrics endpoint
@app.get("/metrics", include_in_schema=False)
async def metrics():
    return Response(
        content=generate_latest(),
        media_type=CONTENT_TYPE_LATEST,
    )
