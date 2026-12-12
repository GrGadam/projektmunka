"""HTTP API for the Minecraft server monitor."""

import asyncio
import contextlib
import logging
import os
import time
from contextlib import asynccontextmanager

from fastapi import FastAPI, HTTPException, Query, Request
from fastapi.responses import JSONResponse, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from pydantic import BaseModel, Field, field_validator

from app import db, worker

log = logging.getLogger("api")
logging.basicConfig(
    level=os.getenv("LOG_LEVEL", "INFO").upper(),
    format="%(asctime)s %(levelname)s %(name)s %(message)s",
)
http_requests_total = Counter("http_requests_total", "HTTP requests by status", ["status"])
http_request_duration_seconds = Histogram(
    "http_request_duration_seconds",
    "HTTP request duration",
    ["path"],
    buckets=(0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0),
)
CHECK_COLUMNS = "checked_at, up, players_online, players_max, latency_ms, version"


@asynccontextmanager
async def lifespan(_: FastAPI):
    try:
        db.init()
        log.info("database ready: %s", db.DB_PATH)
    except db.DBUnavailable as exc:
        log.warning("database unavailable at startup: %s", exc)
    task = None
    if os.getenv("WORKER_ENABLED", "1") == "1":
        task = asyncio.create_task(worker.run_forever())
    yield
    if task:
        task.cancel()
        with contextlib.suppress(asyncio.CancelledError):
            await task


app = FastAPI(title="Minecraft server monitor", lifespan=lifespan)


class ServerIn(BaseModel):
    host: str = Field(min_length=1, max_length=253)
    port: int = Field(default=25565, ge=1, le=65535)

    @field_validator("host")
    @classmethod
    def plain_host(cls, value: str) -> str:
        host = value.strip()
        if not host or any(char in host for char in "/:@ \t") or "://" in host:
            raise ValueError("host must be a plain hostname or IPv4 address")
        return host


@app.middleware("http")
async def observe(request: Request, call_next):
    start = time.perf_counter()
    if os.getenv("CHAOS_5XX") == "1" and request.url.path.startswith("/servers"):
        response = JSONResponse({"detail": "injected failure"}, status_code=500)
    else:
        response = await call_next(request)
    path = getattr(request.scope.get("route"), "path", request.url.path)
    if path != "/metrics":
        http_requests_total.labels(status=str(response.status_code)).inc()
        http_request_duration_seconds.labels(path=path).observe(time.perf_counter() - start)
    return response


def unavailable(exc: Exception) -> HTTPException:
    return HTTPException(status_code=503, detail=f"database unavailable: {exc}")


@app.get("/healthz")
async def healthz():
    return {"status": "ok"}


def schema_ready() -> bool:
    try:
        # The schema query also fails when the DB file was replaced by an empty one.
        db.query("SELECT COUNT(*) AS n FROM servers")
        return True
    except db.DBUnavailable:
        return False


@app.get("/readyz")
async def readyz():
    if os.getenv("BAD_VERSION", "0") == "1":
        return JSONResponse({"status": "bad version"}, status_code=500)
    if not schema_ready():
        try:
            db.init()  # idempotent: heals a database that came back after an outage
        except db.DBUnavailable:
            return JSONResponse({"status": "database unavailable"}, status_code=503)
        if not schema_ready():
            return JSONResponse({"status": "database unavailable"}, status_code=503)
    return {"status": "ready"}


@app.get("/metrics")
async def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.post("/servers", status_code=201)
async def add_server(body: ServerIn):
    try:
        if db.query("SELECT COUNT(*) AS n FROM servers")[0]["n"] >= worker.MAX_TARGETS:
            raise HTTPException(status_code=422, detail="at most 20 targets are allowed")
        exists = db.query(
            "SELECT id FROM servers WHERE host = ? AND port = ?", (body.host, body.port)
        )
        if exists:
            raise HTTPException(status_code=409, detail="server already monitored")
        worker.allowed_addresses(body.host, body.port)
        server_id = db.execute(
            "INSERT INTO servers (host, port) VALUES (?, ?)", (body.host, body.port)
        )
    except worker.ForbiddenAddress as exc:
        raise HTTPException(status_code=422, detail=str(exc)) from exc
    except db.DBUnavailable as exc:
        raise unavailable(exc) from exc
    return {"id": server_id, "host": body.host, "port": body.port}


@app.get("/servers/{server_id}/status")
async def server_status(server_id: int):
    try:
        servers = db.query("SELECT id, host, port FROM servers WHERE id = ?", (server_id,))
        if not servers:
            raise HTTPException(status_code=404, detail="server not found")
        last = db.query(
            f"SELECT {CHECK_COLUMNS} FROM checks WHERE server_id = ? ORDER BY id DESC LIMIT 1",
            (server_id,),
        )
    except db.DBUnavailable as exc:
        raise unavailable(exc) from exc
    check = last[0] if last else {}
    return {
        "server_id": server_id,
        "host": servers[0]["host"],
        "port": servers[0]["port"],
        "up": bool(check["up"]) if check else None,
        **{key: value for key, value in check.items() if key != "up"},
    }


@app.get("/servers/{server_id}/history")
async def server_history(server_id: int, limit: int = Query(default=50, ge=1, le=500)):
    try:
        if not db.query("SELECT id FROM servers WHERE id = ?", (server_id,)):
            raise HTTPException(status_code=404, detail="server not found")
        rows = db.query(
            f"SELECT {CHECK_COLUMNS} FROM checks WHERE server_id = ?"
            " ORDER BY id DESC LIMIT ?",
            (server_id, limit),
        )
    except db.DBUnavailable as exc:
        raise unavailable(exc) from exc
    return {"server_id": server_id, "checks": rows}
