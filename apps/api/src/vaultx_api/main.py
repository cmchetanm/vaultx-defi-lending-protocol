"""VaultX read API.

M1 scope: service skeleton with liveness, readiness, metrics, request IDs, structured logs and a
consistent error envelope. Domain endpoints (/api/v1/markets, positions, ...) arrive in M7.
"""

import logging
import time
import uuid
from collections.abc import Awaitable, Callable
from typing import Any

import structlog
from fastapi import FastAPI, Request, Response
from fastapi.exceptions import RequestValidationError
from fastapi.responses import JSONResponse
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from sqlalchemy import Engine, text
from starlette.exceptions import HTTPException as StarletteHTTPException
from vaultx_db import make_engine

REQUEST_ID_HEADER = "X-Request-ID"

REQUESTS = Counter("vaultx_api_requests_total", "HTTP requests", ["method", "route", "status"])
LATENCY = Histogram("vaultx_api_request_seconds", "HTTP request latency", ["method", "route"])


def configure_logging() -> None:
    logging.basicConfig(format="%(message)s", level=logging.INFO)
    structlog.configure(
        processors=[
            structlog.contextvars.merge_contextvars,
            structlog.processors.add_log_level,
            structlog.processors.TimeStamper(fmt="iso", utc=True),
            structlog.processors.JSONRenderer(),
        ]
    )


def error_body(code: str, message: str, request: Request, details: Any = None) -> dict[str, Any]:
    body: dict[str, Any] = {
        "error": {"code": code, "message": message, "requestId": request.state.request_id}
    }
    if details is not None:
        body["error"]["details"] = details
    return body


def create_app(engine: Engine | None = None) -> FastAPI:
    configure_logging()
    log = structlog.get_logger("vaultx.api")
    app = FastAPI(title="VaultX API", version="0.1.0")
    app.state.engine = engine or make_engine()

    @app.middleware("http")
    async def request_context(
        request: Request, call_next: Callable[[Request], Awaitable[Response]]
    ) -> Response:
        incoming = request.headers.get(REQUEST_ID_HEADER, "")
        # accept a client id only if it is short and printable; otherwise mint our own
        rid = incoming if 0 < len(incoming) <= 64 and incoming.isprintable() else str(uuid.uuid4())
        request.state.request_id = rid
        structlog.contextvars.bind_contextvars(request_id=rid)
        start = time.perf_counter()
        response = await call_next(request)
        route = request.scope.get("route")
        route_path = getattr(route, "path", "unmatched")
        elapsed = time.perf_counter() - start
        REQUESTS.labels(request.method, route_path, response.status_code).inc()
        LATENCY.labels(request.method, route_path).observe(elapsed)
        response.headers[REQUEST_ID_HEADER] = rid
        log.info(
            "request",
            method=request.method,
            path=route_path,
            status=response.status_code,
            ms=round(elapsed * 1000, 2),
        )
        structlog.contextvars.clear_contextvars()
        return response

    @app.exception_handler(StarletteHTTPException)
    async def http_error(request: Request, exc: StarletteHTTPException) -> JSONResponse:
        code = {404: "NOT_FOUND", 405: "METHOD_NOT_ALLOWED"}.get(exc.status_code, "HTTP_ERROR")
        return JSONResponse(error_body(code, str(exc.detail), request), status_code=exc.status_code)

    @app.exception_handler(RequestValidationError)
    async def validation_error(request: Request, exc: RequestValidationError) -> JSONResponse:
        return JSONResponse(
            error_body("VALIDATION_ERROR", "invalid request", request, exc.errors()),
            status_code=422,
        )

    @app.get("/healthz")
    def healthz() -> dict[str, str]:
        """Liveness: the process is up. Never touches dependencies."""
        return {"status": "ok"}

    @app.get("/readyz")
    def readyz(request: Request) -> JSONResponse:
        """Readiness: the database is reachable and migrated."""
        try:
            with app.state.engine.connect() as conn:
                version = conn.execute(text("SELECT version_num FROM alembic_version")).scalar()
        except Exception as exc:  # noqa: BLE001 - any failure means "not ready"
            log.warning("readiness_failed", error=type(exc).__name__)
            return JSONResponse(
                error_body("NOT_READY", "database unavailable or not migrated", request),
                status_code=503,
            )
        return JSONResponse({"status": "ready", "schemaVersion": version})

    @app.get("/metrics")
    def metrics() -> Response:
        return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)

    return app
