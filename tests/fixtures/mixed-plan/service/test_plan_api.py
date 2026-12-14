from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, closing
from http.client import HTTPConnection, RemoteDisconnected
import json
from pathlib import Path
import sqlite3
import tempfile
import threading
import unittest

from plan_api import Handler, make_server

SAMPLE = dict(requestId="plan-123", start=9, days=4, today=14, done=False)


class Quiet(Handler):
    def log_message(self, *args):
        pass


@contextmanager
def serve(path, name="first", handler=Quiet):
    with make_server(path, name, handler) as server:
        thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02})
        thread.start()
        try:
            yield server.server_port
        finally:
            server.shutdown()
            thread.join(2)
            if thread.is_alive():
                raise RuntimeError("leaked test server")


def send(port, message=SAMPLE, timeout=2):
    with closing(HTTPConnection("127.0.0.1", port, timeout=timeout)) as conn:
        conn.request("POST", "/v1/late", json.dumps(message), {"Content-Type": "application/json"})
        response = conn.getresponse()
        return response.status, json.loads(response.read())


class ServiceTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="Тест обмена ")
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name) / "results.sqlite"

    def test_isolation_and_concurrency(self):
        with serve(self.path) as a:
            with serve(self.path.with_name("other.sqlite"), "second") as b:
                self.assertNotEqual(a, b)
                with ThreadPoolExecutor(max_workers=4) as pool:
                    results = list(pool.map(send, [a]*8))
                self.assertEqual(sum(not data["replayed"] for _, data in results), 1)
                self.assertTrue(all(status == 200 and data["lateDays"] == 2 for status, data in results))
                status, result = send(b, dict(SAMPLE, start=11, days=5))
                self.assertEqual((status, result["lateDays"], result["instance"]), (200, 0, "second"))
            self.assertTrue(send(a)[1]["replayed"])
            self.assertEqual(send(a, dict(SAMPLE, start=11))[0], 409)

    def test_disconnect_after_commit(self):
        class LoseResponse(Quiet):
            def send_json(self, status, body):
                self.close_connection = True

        with serve(self.path, handler=LoseResponse) as a:
            with self.assertRaises(RemoteDisconnected):
                send(a)
        with serve(self.path, "restart") as b:
            status, result = send(b)
            self.assertEqual((status, result["lateDays"], result["replayed"]), (200, 2, True))
        with closing(sqlite3.connect(self.path)) as db:
            self.assertEqual(db.execute("SELECT count(*) FROM results").fetchone()[0], 1)

    def test_db_failure_does_not_acknowledge_unwritten_data(self):
        with serve(self.path) as a:
            with closing(sqlite3.connect(self.path)) as db, db:
                db.execute("CREATE TRIGGER fail_write BEFORE INSERT ON results BEGIN SELECT RAISE(FAIL,'blocked'); END")
            self.assertEqual(send(a)[0], 503)
            with closing(sqlite3.connect(self.path)) as db, db:
                self.assertEqual(db.execute("SELECT count(*) FROM results").fetchone()[0], 0)
                db.execute("DROP TRIGGER fail_write")
            self.assertFalse(send(a)[1]["replayed"])

    def test_timeout_and_release(self):
        release = threading.Event()
        entered = threading.Event()

        class Slow(Quiet):
            def send_json(self, status, body):
                entered.set()
                release.wait(2)
                self.close_connection = True

        with serve(self.path, handler=Slow) as a:
            try:
                with self.assertRaises(TimeoutError):
                    send(a, timeout=0.25)
                self.assertTrue(entered.is_set())
            finally:
                release.set()
        with self.assertRaises(OSError):
            send(a, timeout=0.3)

    def test_rejects_bad_data(self):
        with serve(self.path) as a:
            for kv in (dict(start=1.5), dict(start=True), dict(days=0), dict(days=32),
                       dict(today=-1), dict(done=0), dict(requestId=""), dict(extra=True)):
                self.assertEqual(send(a, dict(SAMPLE, **kv))[0], 400, kv)
            self.assertEqual(send(a, dict(SAMPLE, done=True))[1]["lateDays"], 0)


if __name__ == "__main__":
    unittest.main()
