import asyncio

from app import worker


def test_healthz(client):
    assert client.get("/healthz").json() == {"status": "ok"}


def test_metrics_exposes_required_series(client):
    body = client.get("/metrics").text
    assert "http_requests_total" in body
    assert "http_request_duration_seconds" in body
    assert "mc_check_cycles_total" in body


def test_add_server_then_status_and_history(client, public_dns, up_ping):
    created = client.post("/servers", json={"host": "mc.example.com", "port": 25565})
    assert created.status_code == 201
    server_id = created.json()["id"]

    asyncio.run(worker.check_once())
    asyncio.run(worker.check_once())

    status = client.get(f"/servers/{server_id}/status").json()
    assert status["up"] is True
    assert status["players_online"] == 3
    assert status["players_max"] == 20
    assert status["latency_ms"] == 42.0
    assert status["version"] == "1.20.4"

    history = client.get(f"/servers/{server_id}/history?limit=10").json()
    assert len(history["checks"]) == 2
    assert history["checks"][0]["up"] == 1


def test_unreachable_target_is_down_not_error(client, public_dns, down_ping):
    server_id = client.post("/servers", json={"host": "mc.example.com"}).json()["id"]
    assert client.get(f"/servers/{server_id}/status").json()["up"] is None

    asyncio.run(worker.check_once())

    response = client.get(f"/servers/{server_id}/status")
    assert response.status_code == 200
    assert response.json()["up"] is False


def test_unknown_server_404(client):
    assert client.get("/servers/999/status").status_code == 404
    assert client.get("/servers/999/history").status_code == 404


def test_duplicate_server_409(client, public_dns):
    body = {"host": "mc.example.com", "port": 25565}
    assert client.post("/servers", json=body).status_code == 201
    assert client.post("/servers", json=body).status_code == 409


def test_maximum_of_20_targets(client, public_dns):
    for index in range(20):
        response = client.post("/servers", json={"host": f"mc{index}.example.com"})
        assert response.status_code == 201
    assert client.post("/servers", json={"host": "mc-over-limit.example.com"}).status_code == 422
