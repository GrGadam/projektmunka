"""Background checker: server list ping every 30 s, plus the SSRF address guard."""

import asyncio
import ipaddress
import logging
import os
import socket
from datetime import UTC, datetime

from mcstatus import JavaServer
from prometheus_client import Counter, Gauge

from app import db

log = logging.getLogger("worker")
INTERVAL = int(os.getenv("CHECK_INTERVAL", "30"))
PING_TIMEOUT = float(os.getenv("PING_TIMEOUT", "3"))
MAX_TARGETS = 20

mc_server_up = Gauge("mc_server_up", "1 if the last ping succeeded", ["server"])
mc_players_online = Gauge("mc_players_online", "Players online at the last ping", ["server"])
mc_ping_latency_seconds = Gauge("mc_ping_latency_seconds", "Ping latency", ["server"])
mc_check_cycles_total = Counter("mc_check_cycles_total", "Worker cycles by result", ["result"])

DOWN = {"up": False, "players_online": None, "players_max": None,
        "latency_ms": None, "version": None}


class ForbiddenAddress(ValueError):
    """Host is invalid or resolves to an address we refuse to contact."""


def allowed_addresses(host: str, port: int) -> list:
    """Resolve the host once and reject every non-public answer (SSRF guard)."""
    try:
        infos = socket.getaddrinfo(host, port, type=socket.SOCK_STREAM)
    except socket.gaierror as exc:
        raise ForbiddenAddress(f"cannot resolve host: {exc}") from exc
    addresses = [ipaddress.ip_address(info[4][0]) for info in infos]
    for address in addresses:
        if any((address.is_loopback, address.is_private, address.is_link_local,
                address.is_multicast, address.is_reserved, address.is_unspecified)):
            raise ForbiddenAddress(f"address {address} is not allowed")
    return addresses


async def ping(host: str, port: int) -> dict:
    """Ping one target; a network failure becomes a 'down' result, not an error."""
    try:
        server = JavaServer(str(allowed_addresses(host, port)[0]), port, timeout=PING_TIMEOUT)
        status = await asyncio.wait_for(server.async_status(), timeout=PING_TIMEOUT)
    except Exception as exc:  # noqa: BLE001 - any failure just means "down"
        log.info("ping %s:%s failed: %s", host, port, exc)
        return dict(DOWN)
    return {"up": True, "players_online": status.players.online,
            "players_max": status.players.max,
            "latency_ms": round(float(status.latency), 1), "version": status.version.name}


def store(server_id: int, result: dict, path: str | None) -> None:
    db.execute(
        "INSERT INTO checks (server_id, checked_at, up, players_online, players_max,"
        " latency_ms, version) VALUES (?, ?, ?, ?, ?, ?, ?)",
        (server_id, datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"), int(result["up"]),
         result["players_online"], result["players_max"], result["latency_ms"],
         result["version"]),
        path=path,
    )


async def check_once(path: str | None = None) -> None:
    rows = db.query(
        "SELECT id, host, port FROM servers ORDER BY id LIMIT ?", (MAX_TARGETS,), path=path
    )
    log.debug("cycle: %d targets", len(rows))
    semaphore = asyncio.Semaphore(10)

    async def check(row: dict) -> None:
        label = f"{row['host']}:{row['port']}"
        async with semaphore:
            result = await ping(row["host"], row["port"])
        store(row["id"], result, path)
        mc_server_up.labels(label).set(1 if result["up"] else 0)
        if result["up"]:
            mc_players_online.labels(label).set(result["players_online"] or 0)
            mc_ping_latency_seconds.labels(label).set(result["latency_ms"] / 1000)

    await asyncio.gather(*(check(row) for row in rows))


async def run_forever(path: str | None = None) -> None:
    log.info("worker started: interval=%ss timeout=%ss", INTERVAL, PING_TIMEOUT)
    while True:
        try:
            await check_once(path)
            mc_check_cycles_total.labels(result="ok").inc()
        except db.DBUnavailable as exc:
            log.warning("check cycle skipped, database unavailable: %s", exc)
            mc_check_cycles_total.labels(result="error").inc()
        except Exception:  # noqa: BLE001 - the loop must survive any failure
            log.exception("check cycle failed")
            mc_check_cycles_total.labels(result="error").inc()
        await asyncio.sleep(INTERVAL)
