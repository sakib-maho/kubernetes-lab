import logging
from pathlib import Path

from fastapi import Depends, FastAPI, HTTPException, Response, status
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
import psycopg
from redis import Redis
from redis.exceptions import ConnectionError as RedisConnectionError
from redis.exceptions import TimeoutError as RedisTimeoutError

from app.config import settings
from app.dependencies import database_connection, redis_client

logger = logging.getLogger(__name__)
STATIC_DIR = Path(__file__).parent / "static"

app = FastAPI(title=settings.app_name, version=settings.app_version)
app.mount("/static", StaticFiles(directory=STATIC_DIR), name="static")


@app.get("/", include_in_schema=False)
def index() -> FileResponse:
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/api/version")
def version() -> dict[str, str]:
    return {"version": settings.app_version}


@app.get("/health/live")
def liveness() -> dict[str, str]:
    return {"status": "alive"}


@app.get("/health/ready")
def readiness(
    database: psycopg.Connection = Depends(database_connection),
    cache: Redis = Depends(redis_client),
) -> dict[str, str]:
    try:
        database.execute("SELECT 1").fetchone()
        cache.ping()
    except (psycopg.Error, RedisConnectionError, RedisTimeoutError) as error:
        logger.warning("Readiness dependency check failed: %s", type(error).__name__)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="A required dependency is unavailable",
        ) from error
    return {"status": "ready", "database": "connected", "cache": "connected"}


@app.get("/api/visits")
def visits(cache: Redis = Depends(redis_client)) -> dict[str, int]:
    try:
        count = cache.incr("visits")
    except (RedisConnectionError, RedisTimeoutError) as error:
        logger.error("Cache operation failed: %s", type(error).__name__)
        raise HTTPException(
            status_code=status.HTTP_503_SERVICE_UNAVAILABLE,
            detail="Cache is unavailable",
        ) from error
    return {"visits": count}


@app.get("/api/database")
def database_status(
    database: psycopg.Connection = Depends(database_connection),
) -> dict[str, str]:
    version = database.execute("SELECT current_database()").fetchone()
    return {"database": version[0] if version else "unknown"}


@app.get("/favicon.ico", include_in_schema=False)
def favicon() -> Response:
    return Response(status_code=status.HTTP_204_NO_CONTENT)
