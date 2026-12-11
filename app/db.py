"""SQLite storage. One short-lived connection per operation keeps the code small."""

import os
import sqlite3
from contextlib import closing

DB_PATH = os.getenv("DB_PATH", "/data/monitor.db")

SCHEMA = """
CREATE TABLE IF NOT EXISTS servers (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    host TEXT NOT NULL,
    port INTEGER NOT NULL,
    created_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ', 'now')),
    UNIQUE (host, port)
);
CREATE TABLE IF NOT EXISTS checks (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id INTEGER NOT NULL REFERENCES servers(id) ON DELETE CASCADE,
    checked_at TEXT NOT NULL,
    up INTEGER NOT NULL,
    players_online INTEGER,
    players_max INTEGER,
    latency_ms REAL,
    version TEXT
);
CREATE INDEX IF NOT EXISTS checks_server_time ON checks (server_id, id DESC);
"""


class DBUnavailable(Exception):
    """Raised when SQLite cannot be opened or queried."""


def connect(path: str | None = None) -> sqlite3.Connection:
    try:
        conn = sqlite3.connect(path or DB_PATH, timeout=2.0)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        return conn
    except sqlite3.Error as exc:
        raise DBUnavailable(str(exc)) from exc


def init(path: str | None = None) -> None:
    with closing(connect(path)) as conn:
        conn.executescript(SCHEMA)
        conn.commit()


def query(sql: str, params: tuple = (), path: str | None = None) -> list[dict]:
    try:
        with closing(connect(path)) as conn:
            rows = conn.execute(sql, params).fetchall()
    except sqlite3.Error as exc:
        raise DBUnavailable(str(exc)) from exc
    return [dict(row) for row in rows]


def execute(sql: str, params: tuple = (), path: str | None = None) -> int:
    try:
        with closing(connect(path)) as conn:
            cursor = conn.execute(sql, params)
            conn.commit()
            return cursor.lastrowid or 0
    except sqlite3.Error as exc:
        raise DBUnavailable(str(exc)) from exc
