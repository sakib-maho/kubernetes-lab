from collections.abc import Iterator

import psycopg
from redis import Redis

from app.config import settings


def database_connection() -> Iterator[psycopg.Connection]:
    with psycopg.connect(settings.database_url, connect_timeout=2) as connection:
        yield connection


def redis_client() -> Iterator[Redis]:
    client = Redis.from_url(settings.redis_url, decode_responses=True)
    try:
        yield client
    finally:
        client.close()
