from app import db


def test_readyz_fails_when_database_unavailable(client, monkeypatch, tmp_path):
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "missing-dir" / "monitor.db"))

    assert client.get("/readyz").status_code == 503
    assert client.get("/healthz").status_code == 200
    assert client.get("/servers/1/status").status_code == 503


def test_post_returns_503_when_database_unavailable(client, monkeypatch, tmp_path):
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "missing-dir" / "monitor.db"))

    response = client.post("/servers", json={"host": "mc.example.com"})

    assert response.status_code == 503


def test_readyz_recovers_when_database_returns(client, monkeypatch, tmp_path):
    path = tmp_path / "later" / "monitor.db"
    monkeypatch.setattr(db, "DB_PATH", str(path))

    assert client.get("/readyz").status_code == 503

    path.parent.mkdir()

    assert client.get("/readyz").status_code == 200


def test_bad_version_fails_readiness(client, monkeypatch):
    monkeypatch.setenv("BAD_VERSION", "1")

    assert client.get("/readyz").status_code == 500
    assert client.get("/healthz").status_code == 200


def test_chaos_flag_produces_5xx_but_stays_ready(client, monkeypatch):
    monkeypatch.setenv("CHAOS_5XX", "1")

    assert client.post("/servers", json={"host": "mc.example.com"}).status_code == 500
    assert client.get("/readyz").status_code == 200
