import os
import socket

os.environ["WORKER_ENABLED"] = "0"

import pytest
from fastapi.testclient import TestClient

from app import db, main, worker

# The hostnames below (mc.example.com, ...) are placeholders: DNS is mocked with
# public_dns(), so the tests never touch the network and never need a real server.


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "monitor.db"))
    with TestClient(main.app) as test_client:
        yield test_client


@pytest.fixture
def public_dns(monkeypatch):
    def fake_getaddrinfo(host, port, *args, **kwargs):
        if host.endswith(".invalid"):
            raise socket.gaierror(-2, "Name or service not known")
        return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", port))]

    monkeypatch.setattr(socket, "getaddrinfo", fake_getaddrinfo)


@pytest.fixture
def up_ping(monkeypatch):
    async def fake_ping(host, port):
        return {
            "up": True,
            "players_online": 3,
            "players_max": 20,
            "latency_ms": 42.0,
            "version": "1.20.4",
        }

    monkeypatch.setattr(worker, "ping", fake_ping)


@pytest.fixture
def down_ping(monkeypatch):
    async def fake_ping(host, port):
        return {"up": False, "players_online": None, "players_max": None,
                "latency_ms": None, "version": None}

    monkeypatch.setattr(worker, "ping", fake_ping)
