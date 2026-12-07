# Kubernetes learning log

This log records concepts, commands, observed output, failures, and solutions. Results are never added before they are observed.

## Phase 1 — Project foundation

### Concepts

- A small, deterministic workload makes orchestration behavior easier to observe.
- Liveness answers “should this process be restarted?” while readiness answers “should this instance receive traffic?”
- Dependency failures should make readiness fail without making the liveness endpoint depend on external systems.

### Exercises

- Run the test suite and identify which external dependencies are replaced with fakes.
- Start the Compose stack and compare `/health/live` with `/health/ready` while stopping Redis.

### Verification

Verified on 2026-12-07 (Asia/Tokyo):

```text
$ .venv/bin/pytest -q
4 passed, 1 warning in 0.60s

$ docker compose up --build --wait
FastAPI: healthy
PostgreSQL: healthy
Redis: healthy

$ docker compose exec -T app python <HTTP smoke-check>
/health/live {"status":"alive"}
/health/ready {"status":"ready","database":"connected","cache":"connected"}
/api/database {"database":"lab"}
/api/visits {"visits":1}
```

The warning is an upstream deprecation notice from FastAPI's current `TestClient` path on Python 3.15; it does not fail the suite. The container uses Python 3.13.
