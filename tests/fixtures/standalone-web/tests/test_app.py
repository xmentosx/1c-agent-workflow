from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from copy import deepcopy
import http.client
import json
from pathlib import Path
import sqlite3
import tempfile
from threading import Thread
import unittest

from server import INITIAL, create_server


class PlanTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="План проекта ")
        self.addCleanup(tmp.cleanup)
        self.db = Path(tmp.name) / "данные плана.sqlite3"
        self.start()
        self.addCleanup(self.stop)

    def start(self):
        self.app = create_server(self.db)
        self.thread = Thread(target=self.app.serve_forever, args=(0.02,))
        self.thread.start()

    def stop(self):
        self.app.shutdown()
        self.app.server_close()
        self.thread.join()

    def call(self, path="/api/tasks", data=None, **headers):
        with closing(http.client.HTTPConnection(self.app.address, timeout=5)) as client:
            body = None if data is None else json.dumps(data).encode()
            client.request("GET" if data is None else "PUT", path, body,
                           {"Content-Type": "application/json", **headers})
            response = client.getresponse()
            raw = response.read()
            if response.headers.get_content_type() == "application/json":
                return response.status, json.loads(raw)
            return response.status, raw.decode()

    def edit(self, start=10):
        rows = deepcopy(INITIAL)
        rows[2][1:3] = [start, 5]
        return {"tasks": rows, "revision": 0}

    def test_page_assets_and_initial_plan(self):
        for path, marker in [("/", "Внедрение портала"), ("/app.js", "/api/tasks"), ("/style.css", ".bar")]:
            status, text = self.call(path)
            self.assertEqual(status, 200)
            self.assertIn(marker, text)
        self.assertEqual(self.call(), (200, {"initial": INITIAL, "tasks": INITIAL, "revision": 0}))
        self.assertEqual(self.call("/plan.sqlite3")[0], 404)
        self.assertEqual(self.call("/server.py")[0], 404)

    def test_save_restart_and_read_database(self):
        edit = self.edit()
        self.assertEqual(self.call(data=edit), (200, {**edit, "revision": 1}))
        self.stop()
        self.start()
        self.assertEqual(self.call()[1]["tasks"], edit["tasks"])
        with closing(sqlite3.connect(self.db)) as db:
            body, revision = db.execute("SELECT body, revision FROM plan").fetchone()
        self.assertEqual((json.loads(body), revision), (edit["tasks"], 1))

    def test_invalid_edits_do_not_overwrite(self):
        before = self.call()
        for row in [None, [], {}, [1], ["Подготовка API", 6, 1, 0],
                    ["Подготовка API", 20, 2, 0], ["Подготовка API", 8, False, 0],
                    ["Подготовка API", 9, 2, 1], ["Другой этап", 9, 2, 0]]:
            with self.subTest(row=row):
                edit = self.edit()
                edit["tasks"][2] = row
                self.assertEqual(self.call(data=edit)[0], 400)
        for body in [[], {}, {**self.edit(), "revision": True}, {"tasks": [], "revision": 0}]:
            self.assertEqual(self.call(data=body)[0], 400)
        self.assertEqual(self.call(), before)

    def test_tabs_cannot_overwrite_each_other(self):
        plans = [self.edit(11), self.edit(12)]
        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(lambda edit: self.call(data=edit)[0], plans))
        self.assertCountEqual(results, [200, 409])
        self.assertEqual(self.call()[1]["tasks"], plans[results.index(200)]["tasks"])

    def test_local_origin_and_request_limits(self):
        self.assertEqual(self.call(data=self.edit(), Origin="http://other.invalid")[0], 403)
        self.assertEqual(self.call(data=self.edit(), Host="other.invalid")[0], 403)
        self.assertEqual(self.call(data=self.edit(), **{"Content-Type": "text/plain"})[0], 415)
        self.assertEqual(self.call(data="x" * 17000)[0], 413)
        self.assertEqual(self.call()[1]["revision"], 0)
