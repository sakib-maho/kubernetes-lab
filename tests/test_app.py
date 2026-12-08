from fastapi.testclient import TestClient

from app.config import settings
from app.dependencies import database_connection, redis_client
from app.main import app


class FakeResult:
    def __init__(self, row: tuple):
        self.row = row

    def fetchone(self) -> tuple:
        return self.row


class FakeDatabase:
    def execute(self, query: str) -> FakeResult:
        if query == "SELECT current_database()":
            return FakeResult(("lab",))
        return FakeResult((1,))


class FakeCache:
    def __init__(self) -> None:
        self.count = 0

    def ping(self) -> bool:
        return True

    def incr(self, key: str) -> int:
        assert key == "visits"
        self.count += 1
        return self.count


fake_cache = FakeCache()


def override_database():
    yield FakeDatabase()


def override_cache():
    yield fake_cache


app.dependency_overrides[database_connection] = override_database
app.dependency_overrides[redis_client] = override_cache
client = TestClient(app)


def test_liveness_does_not_require_dependencies() -> None:
    response = client.get("/health/live")
    assert response.status_code == 200
    assert response.json() == {"status": "alive"}


def test_readiness_checks_database_and_cache() -> None:
    response = client.get("/health/ready")
    assert response.status_code == 200
    assert response.json() == {
        "status": "ready",
        "database": "connected",
        "cache": "connected",
    }


def test_visits_uses_redis_counter() -> None:
    first = client.get("/api/visits")
    second = client.get("/api/visits")
    assert second.json()["visits"] == first.json()["visits"] + 1


def test_database_endpoint_returns_database_name() -> None:
    response = client.get("/api/database")
    assert response.status_code == 200
    assert response.json() == {"database": "lab"}


def test_version_reports_configured_application_version() -> None:
    response = client.get("/api/version")

    assert response.status_code == 200
    assert response.json() == {"version": settings.app_version}
