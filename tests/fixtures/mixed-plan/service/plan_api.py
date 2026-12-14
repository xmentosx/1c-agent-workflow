"""Local smoke service. One SQLite store per instance, no external traffic."""
from argparse import ArgumentParser
from contextlib import closing
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import sqlite3

VERSION = "1.0"
MAX_BODY = 4096


def parse(payload):
    if not isinstance(payload, dict) or set(payload) != {"requestId", "start", "days", "today", "done"}:
        raise ValueError("fields")
    start, days, today = (payload[k] for k in ("start", "days", "today"))
    if not all(type(n) is int and 1 <= n <= 31 for n in (start, days, today)):
        raise ValueError("integer days")
    if start + days > 32 or type(payload["done"]) is not bool:
        raise ValueError("interval or completion")
    if not isinstance(payload["requestId"], str) or not re.fullmatch(r"[a-zA-Z0-9._-]{1,80}", payload["requestId"]):
        raise ValueError("requestId")
    return 0 if payload["done"] else max(0, today - (start + days - 1))


def calculate(store, payload):
    late = parse(payload)
    request_id = payload["requestId"]
    data = json.dumps(payload, sort_keys=True, separators=(",", ":"))
    with closing(sqlite3.connect(store, timeout=3)) as db, db:
        db.execute("BEGIN IMMEDIATE")
        row = db.execute("SELECT payload, late FROM results WHERE id=?", (request_id,)).fetchone()
        if row and row[0] != data:
            return HTTPStatus.CONFLICT, {"error": "requestId reused with other data"}
        if not row:
            db.execute("INSERT INTO results VALUES (?, ?, ?)", (request_id, data, late))
        return HTTPStatus.OK, {"requestId": request_id, "lateDays": row[1] if row else late,
                               "replayed": bool(row), "version": VERSION}


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(4)

    def send_json(self, status, body):
        raw = json.dumps(body, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if self.path != "/health":
            return self.send_json(404, {"error": "path"})
        self.send_json(200, {"version": VERSION, "instance": self.server.instance})

    def do_POST(self):
        if self.path != "/v1/late":
            return self.send_json(404, {"error": "path"})
        if self.headers.get_content_type() != "application/json":
            return self.send_json(415, {"error": "content type"})
        try:
            length = int(self.headers.get("Content-Length", "0"))
            if not 0 < length <= MAX_BODY:
                return self.send_json(413, {"error": "size"})
            raw = self.rfile.read(length)
            if len(raw) != length:
                raise ValueError("truncated")
            status, body = calculate(self.server.store, json.loads(raw.decode("utf8")))
            body["instance"] = self.server.instance
        except ValueError:
            return self.send_json(400, {"error": "invalid request"})
        except sqlite3.Error:
            return self.send_json(503, {"error": "store unavailable"})
        self.send_json(status, body)


def make_server(store, instance, handler=Handler):
    with closing(sqlite3.connect(store)) as db, db:
        db.execute("CREATE TABLE IF NOT EXISTS results (id TEXT PRIMARY KEY, payload TEXT NOT NULL, late INTEGER NOT NULL)")
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.store = store
    server.instance = instance
    return server


if __name__ == "__main__":
    cli = ArgumentParser()
    cli.add_argument("--directory", type=Path, required=True)
    cli.add_argument("--instance", required=True)
    args = cli.parse_args()
    args.directory.mkdir(exist_ok=False)
    with make_server(args.directory / "results.sqlite", args.instance) as api:
        ready = args.directory / "ready.json"
        temporary = ready.with_suffix(".tmp")
        temporary.write_text(json.dumps({"instance": args.instance, "port": api.server_port, "version": VERSION}), encoding="utf-8")
        temporary.replace(ready)
        api.serve_forever()
