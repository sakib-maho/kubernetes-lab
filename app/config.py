from dataclasses import dataclass
import os


@dataclass(frozen=True)
class Settings:
    app_name: str = os.getenv("APP_NAME", "Kubernetes Lab")
    app_version: str = os.getenv("APP_VERSION", "dev")
    app_environment: str = os.getenv("APP_ENVIRONMENT", "local")
    database_url: str = os.getenv(
        "DATABASE_URL",
        "postgresql://lab:lab@postgres:5432/lab",
    )
    redis_url: str = os.getenv("REDIS_URL", "redis://redis:6379/0")


settings = Settings()
