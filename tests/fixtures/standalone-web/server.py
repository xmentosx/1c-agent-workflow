"""Single local plan. The client may edit dates, not the task catalogue."""
import argparse
from contextlib import closing
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import sqlite3

ROOT = Path(__file__).resolve().parent
STATIC = {"/": ("index.html", "text/html"), "/app.js": ("app.js", "text/javascript"),
          "/style.css": ("style.css", "text/css")}
INITIAL = [
    ["Согласование требований", 7, 2, 1],
    ["Интерактивный макет", 8, 3, 1],
    ["Подготовка API", 9, 4, 0],
    ["Загрузка исходных данных", 11, 3, 0],
    ["Сборка интерфейса", 11, 5, 0],
    ["Проверка обмена", 14, 4, 0],
    ["Испытания на стенде", 16, 4, 0],
    ["Приёмка результата", 19, 2, 0],
]


def validate(payload):
    if type(payload) is not dict or set(payload) != {"tasks", "revision"}:
        raise ValueError("Нужны данные плана и версия")
    revision, rows = payload["revision"], payload["tasks"]
    if type(revision) is not int or not 0 <= revision < 2**53:
        raise ValueError("Неверная версия")
    if type(rows) is not list or len(rows) != len(INITIAL):
        raise ValueError("Изменился состав плана")
    for base, row in zip(INITIAL, rows):
        if (type(row) is not list or len(row) != 4 or row[0] != base[0]
                or type(row[3]) is not int or row[3] != base[3]):
            raise ValueError("Изменился состав задачи")
        start, days = row[1:3]
        if type(start) is not int or type(days) is not int or start < 7 or days < 1 or start + days > 21:
            raise ValueError("Выберите период в пределах 7–20 декабря")


def load(db):
    revision, body = db.execute("SELECT revision, body FROM plan WHERE id=1").fetchone()
    plan = {"revision": revision, "tasks": json.loads(body)}
    validate(plan)
    return plan


class Handler(BaseHTTPRequestHandler):
    def setup(self):
        super().setup()
        self.connection.settimeout(8)

    def reply(self, status, data, kind="application/json"):
        if kind == "application/json":
            data = json.dumps(data, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", kind + "; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Content-Security-Policy",
                         "default-src 'self'; style-src 'self' 'unsafe-inline'; frame-ancestors 'none'")
        self.end_headers()
        self.wfile.write(data)

    def allowed(self):
        host = self.headers.get("Host")
        return (host == self.server.address and
                self.headers.get("Origin", self.server.url) == self.server.url)

    def do_GET(self):
        if not self.allowed():
            return self.reply(403, {"error": "Откройте адрес из консоли сервера"})
        if self.path in STATIC:
            name, kind = STATIC[self.path]
            return self.reply(200, (ROOT / "web" / name).read_bytes(), kind)
        if self.path != "/api/tasks":
            return self.reply(404, {"error": "Нет такого ресурса"})
        try:
            with closing(sqlite3.connect(self.server.store)) as db:
                plan = load(db)
        except (sqlite3.Error, ValueError):
            return self.reply(500, {"error": "Не удалось прочитать план"})
        self.reply(200, {**plan, "initial": INITIAL})

    def do_PUT(self):
        if not self.allowed():
            return self.reply(403, {"error": "Запрос с другого адреса"})
        if self.path != "/api/tasks":
            return self.reply(404, {"error": "Нет такого ресурса"})
        if self.headers.get_content_type() != "application/json":
            return self.reply(415, {"error": "Нужен JSON"})
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 1 <= size <= 16384 or "Transfer-Encoding" in self.headers:
                return self.reply(413, {"error": "Недопустимый размер запроса"})
            plan = json.loads(self.rfile.read(size).decode("utf-8"))
            validate(plan)
        except (ValueError, RecursionError):
            return self.reply(400, {"error": "Проверьте задачи и даты с 7 по 20 декабря"})
        try:
            with closing(sqlite3.connect(self.server.store, timeout=3)) as db, db:
                updated = db.execute(
                    "UPDATE plan SET body=?, revision=revision+1 WHERE id=1 AND revision=?",
                    (json.dumps(plan["tasks"], ensure_ascii=False), plan["revision"]))
                changed = updated.rowcount == 1
                current = load(db)
        except (sqlite3.Error, ValueError):
            return self.reply(503, {"error": "Не удалось записать план"})
        if not changed:
            return self.reply(409, {"error": "План обновлён в другом окне. Ваши правки не записаны."})
        self.reply(200, current)


def create_server(store, port=0):
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    server.address = f"127.0.0.1:{server.server_port}"
    server.url = "http://" + server.address
    server.store = store
    try:
        with closing(sqlite3.connect(store)) as db, db:
            db.execute("CREATE TABLE IF NOT EXISTS plan(id INTEGER PRIMARY KEY, revision INTEGER, body TEXT)")
            db.execute("INSERT OR IGNORE INTO plan VALUES (1, 0, ?)", (json.dumps(INITIAL),))
            load(db)
    except Exception:
        server.server_close()
        raise
    return server


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--db", type=Path, default=ROOT / "plan.sqlite3")
    args = parser.parse_args()
    with create_server(args.db, args.port) as app:
        print(app.url, flush=True)
        try:
            app.serve_forever()
        except KeyboardInterrupt:
            pass
