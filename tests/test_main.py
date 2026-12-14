from fastapi.testclient import TestClient

from app.main import app

client = TestClient(app)


def test_home():
    response = client.get("/")
    assert response.status_code == 200
    assert response.json() == {
        "message": "Hello from DevOps Task!",
        "status": "running",
        "version": "1.0.0"
    }


def test_health():
    response = client.get("/health")
    assert response.status_code == 200
    assert response.json()["status"] == "healthy"


def test_metrics():
    client.get("/")
    response = client.get("/metrics")

    assert response.status_code == 200
    assert "http_requests_total" in response.text
    assert "http_errors_total" in response.text
    assert "http_request_duration_seconds" in response.text


def test_debug_error_disabled_by_default(monkeypatch):
    monkeypatch.delenv("ENABLE_DEBUG_ENDPOINTS", raising=False)

    assert TestClient(app).get("/debug/error").status_code == 404


def test_debug_error_when_enabled(monkeypatch):
    monkeypatch.setenv("ENABLE_DEBUG_ENDPOINTS", "true")

    assert TestClient(app).get("/debug/error").status_code == 500
