from fastapi.testclient import TestClient
import main

client = TestClient(main.app)


def test_openapi_available():
    """Проверяем, что FastAPI приложение запускается и отдает схему API."""
    response = client.get("/openapi.json")
    assert response.status_code == 200
    assert response.json()["info"]["title"] == "Steam Profile DevOps API"


def test_create_comment_validation_error():
    """Проверяем, что пустой запрос на /api/comments отклоняется с кодом 422."""
    response = client.post("/api/comments", json={})
    assert response.status_code == 422


def test_health_with_mocked_db(monkeypatch):
    """Проверяем эндпоинт /api/health (с имитацией живой БД)."""
    class DummyCursor:
        def execute(self, query):
            pass

        def __enter__(self):
            return self

        def __exit__(self, *args):
            pass

    class DummyConn:
        def cursor(self):
            return DummyCursor()

    monkeypatch.setattr(main, "get_db", lambda: DummyConn())
    monkeypatch.setattr(main, "release_db", lambda conn: None)

    response = client.get("/api/health")
    assert response.status_code == 200
    assert response.json()["status"] == "ok"