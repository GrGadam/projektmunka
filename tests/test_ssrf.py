import socket

import pytest

FORBIDDEN = [
    "127.0.0.1",
    "10.1.2.3",
    "172.16.5.4",
    "192.168.1.10",
    "169.254.169.254",
    "169.254.0.1",
    "0.0.0.0",
    "::1",
    "fd00::1",
]


@pytest.mark.parametrize("address", FORBIDDEN)
def test_forbidden_address_rejected(client, monkeypatch, address):
    def fake_getaddrinfo(host, port, *args, **kwargs):
        family = socket.AF_INET6 if ":" in address else socket.AF_INET
        sockaddr = (address, port, 0, 0) if family == socket.AF_INET6 else (address, port)
        return [(family, socket.SOCK_STREAM, 6, "", sockaddr)]

    monkeypatch.setattr(socket, "getaddrinfo", fake_getaddrinfo)

    response = client.post("/servers", json={"host": "evil.example.com", "port": 25565})

    assert response.status_code == 422
    assert "not allowed" in response.json()["detail"]


def test_public_address_accepted(client, public_dns):
    assert client.post("/servers", json={"host": "mc.example.com"}).status_code == 201


def test_unresolvable_host_rejected(client):
    response = client.post("/servers", json={"host": "nothing.invalid"})
    assert response.status_code == 422
    assert "cannot resolve" in response.json()["detail"]


@pytest.mark.parametrize("host", ["", "   ", "http://mc.example.com", "mc.example.com:25565",
                                  "mc.example.com/path", "user@mc.example.com"])
def test_invalid_host_422(client, host):
    assert client.post("/servers", json={"host": host}).status_code == 422


@pytest.mark.parametrize("port", [0, 70000, -1])
def test_invalid_port_422(client, port):
    assert client.post("/servers", json={"host": "mc.example.com", "port": port}).status_code == 422


def test_guard_blocks_every_resolved_address(client, monkeypatch):
    def fake_getaddrinfo(host, port, *args, **kwargs):
        return [
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("93.184.216.34", port)),
            (socket.AF_INET, socket.SOCK_STREAM, 6, "", ("127.0.0.1", port)),
        ]

    monkeypatch.setattr(socket, "getaddrinfo", fake_getaddrinfo)
    assert client.post("/servers", json={"host": "mixed.example.com"}).status_code == 422
