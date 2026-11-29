"""Native maintenance concurrency contract; no production API or paid provider."""
import asyncio
import os
import sqlite3
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

from mantis_index import Embeddings, Index, Vectors
from mantis_state import SearchReader, State, digest
from test_index import FakeApi, FakeEmbeddingConnection, FakeEmbeddingResponse, ticket
from test_zvec import FixedEmbeddings, pump


class CollectionBarrier:
    """Pause AFTER an actual native write, never replace the native workload."""
    def __init__(self, native, entered, release):
        self.native, self.entered, self.release = native, entered, release
        self.once = False

    def __getattr__(self, name):
        return getattr(self.native, name)

    def upsert(self, docs):
        result = self.native.upsert(docs)
        if not self.once:
            self.once = True
            self.entered.set()
            if not self.release.wait(15):
                raise TimeoutError("Native fixture barrier watchdog expired")
        return result


def query_provider(state, delay=0):
    def handle(connection):
        import json
        time.sleep(delay)
        payload = json.loads(connection.body)
        return FakeEmbeddingResponse(data={"data": [
            {"index": n, "embedding": [1.0] + [0.0] * 4095}
            for n, _ in enumerate(payload["input"])],
            "usage": {"prompt_tokens": 1, "total_tokens": 1, "cost": 0.000001}})
    return Embeddings(state, "fixture-only", connection_factory=lambda *a, **kw:
                      FakeEmbeddingConnection(handle))


class MaintenanceTests(unittest.TestCase):
    def fixture(self, root, clock=None):
        state = State(root / "index", root / "files", **({"clock": clock} if clock else {}))
        vectors = Vectors(state)
        api = FakeApi()
        index = Index(state, api, vectors, FixedEmbeddings())
        index.refresh(1)
        pump(index, flush=True)
        return state, vectors, api, index

    def test_native_build_does_not_hold_audit_budget_or_serving_projection(self):
        with tempfile.TemporaryDirectory(prefix="mantis maintenance путь ") as directory:
            state = State(Path(directory) / "index", Path(directory) / "files")
            vectors = Vectors(state)
            index = Index(state, FakeApi(), vectors, FixedEmbeddings())
            index.refresh(1)
            pump(index, flush=True)
            keys = [r["vector_id"] for r in state.all("SELECT vector_id FROM fragments WHERE vector_id<>''")]
            entered, release = threading.Event(), threading.Event()
            create = vectors._create
            def create_candidate(path, flat=False):
                return CollectionBarrier(create(path, flat), entered, release)
            pool = ThreadPoolExecutor(max_workers=5)
            try:
                with patch.object(vectors, "_create", side_effect=create_candidate):
                    build = pool.submit(vectors.compact)
                    self.assertTrue(entered.wait(5))
                    def accounted():
                        provider = query_provider(state)
                        try:
                            value = provider.embed(["холодный запрос"], timeout=40, retries=1, total_timeout=40)
                            state.audit("fixture", "cold_query", "", "succeeded")
                            return value
                        finally:
                            provider.close()
                    reads = [pool.submit(state.audit, "fixture", "status", "", "succeeded"),
                             pool.submit(accounted),
                             pool.submit(vectors.query, [1.0] + [0.0] * 4095),
                             pool.submit(vectors.existing, keys)]
                    # The barrier stays held until after ALL latency assertions.
                    # Baseline blocks here; its original native copy still runs.
                    for read in reads:
                        self.assertTrue(read.result(timeout=2) is not None)
                    self.assertFalse(build.done())
                    self.assertEqual(state.one("SELECT COUNT(*) AS n FROM charges WHERE status='settled'")["n"], 1)
                    release.set()
                    result = build.result(timeout=30)
                    self.assertEqual(result["vectors"], 2)
            finally:
                release.set()
                pool.shutdown(wait=True)
                vectors.close()
                state.close()

    def test_refresh_accumulates_debt_without_entering_native_compaction(self):
        with tempfile.TemporaryDirectory(prefix="mantis batching путь ") as directory:
            state = State(Path(directory) / "index", Path(directory) / "files")
            vectors = Vectors(state)
            api = FakeApi()
            api.items[2] = ticket(2)
            index = Index(state, api, vectors, FixedEmbeddings())
            try:
                index.refresh(1)
                pump(index, flush=True)
                state.purge_issue(1)
                with patch.object(vectors, "compact", side_effect=AssertionError("Per-issue full GC")):
                    index.refresh(2)
                self.assertTrue(state.one("SELECT 1 FROM vector_deletes"))
                self.assertTrue(state.one("SELECT id FROM issues WHERE id=2"))
            finally:
                vectors.close()
                state.close()

    def test_paid_catchup_and_midcopy_revoke_need_two_physical_generations(self):
        with tempfile.TemporaryDirectory(prefix="mantis catchup путь ") as directory:
            now = [1000.0]
            state, vectors, api, index = self.fixture(Path(directory), lambda: now[0])
            api.items[2] = ticket(2, text="second ready")
            index.refresh(2); pump(index, flush=True)
            original = vectors.generation
            original_ids = {r["vector_id"] for r in state.all("SELECT vector_id FROM fragments WHERE issue_id=1")}
            # First event predates capture; second event is provably after the
            # old ready IDs were copied. It must NOT be cleared by publication.
            state.purge_issue(2)
            oldest = state.maintenance_status()["oldest_at"]
            entered, release = threading.Event(), threading.Event()
            create = vectors._create
            pool = ThreadPoolExecutor(max_workers=1)
            try:
                with patch.object(vectors, "_create", side_effect=lambda path, flat=False:
                                  CollectionBarrier(create(path, flat), entered, release)):
                    build = pool.submit(vectors.purge)
                    self.assertTrue(entered.wait(5))
                    now[0] += 100
                    state.purge_issue(1)
                    api.items[3] = ticket(3, text="new paid during copy")
                    index.refresh(3); calls = len(index.embeddings.calls)
                    pump(index, flush=True)
                    paid_ids = {r["vector_id"] for r in state.all("SELECT vector_id FROM fragments WHERE issue_id=3")}
                    self.assertEqual(len(index.embeddings.calls), calls + 1)
                    release.set(); build.result(30)
                first = vectors.generation
                self.assertFalse((vectors.root / original).exists())
                self.assertEqual(vectors.existing(list(paid_ids)), paid_ids)
                self.assertEqual(vectors.existing(list(original_ids)), original_ids,
                                 "Copied bytes still exist: publication alone is NOT physical cleanup")
                self.assertTrue(state.all("SELECT id FROM vector_deletes"))
                self.assertEqual(state.maintenance_status()["oldest_at"], oldest)
                self.assertFalse(index.search("Описание", semantic=False)["issues"])
                vectors.purge()
                self.assertNotEqual(vectors.generation, first)
                self.assertFalse((vectors.root / first).exists())
                self.assertFalse(vectors.existing(list(original_ids)))
                self.assertEqual(vectors.existing(list(paid_ids)), paid_ids)
                self.assertFalse(state.all("SELECT id FROM vector_deletes"))
                self.assertIsNone(state.maintenance_status()["oldest_at"])
            finally:
                release.set(); pool.shutdown(wait=True); vectors.close(); state.close()

    def test_old_generation_lease_defers_close_and_actual_file_retirement(self):
        with tempfile.TemporaryDirectory(prefix="mantis readers путь ") as directory:
            state, vectors, _, _ = self.fixture(Path(directory))
            old = vectors.generation
            try:
                with vectors._lease() as reader:
                    with vectors._operation(reader) as collection:
                        self.assertTrue(collection.fetch([r["vector_id"] for r in state.all("SELECT vector_id FROM fragments")]))
                    vectors.compact()
                    self.assertNotEqual(vectors.generation, old)
                    self.assertTrue((vectors.root / old).exists())
                    self.assertTrue(reader.collection.schema)
                    self.assertEqual(state.maintenance_status()["phase"], "retiring")
                    with self.assertRaisesRegex(RuntimeError, "readers"):
                        vectors.close()
                vectors.purge()
                self.assertFalse((vectors.root / old).exists())
                self.assertEqual(state.maintenance_status()["phase"], "idle")
            finally:
                vectors.close(); state.close()

    def test_full_peak_shortage_admits_no_directory_and_preserves_oldest_on_retry(self):
        from types import SimpleNamespace
        with tempfile.TemporaryDirectory(prefix="mantis shortage путь ") as directory:
            now = [1000.0]
            state, vectors, _, index = self.fixture(Path(directory), lambda: now[0])
            state.purge_issue(1)
            roots = set(vectors.root.iterdir())
            oldest = state.maintenance_status()["oldest_at"]
            try:
                now[0] += 31
                with patch("mantis_vectors.shutil.disk_usage", return_value=SimpleNamespace(free=1)):
                    self.assertFalse(index.maintenance_once())
                self.assertEqual(set(vectors.root.iterdir()), roots)
                status = state.maintenance_status()
                self.assertEqual(status["phase"], "deferred")
                self.assertEqual(status["oldest_at"], oldest)
                self.assertGreater(status["required_bytes"], status["free_bytes"])
                self.assertTrue(index.search("", semantic=False)["ok"])
                now[0] += 31
                self.assertTrue(index.maintenance_once())
                self.assertIsNone(state.maintenance_status()["oldest_at"])
            finally:
                vectors.close(); state.close()

    def test_original_deadline_survives_retry_new_event_and_owner_restart(self):
        with tempfile.TemporaryDirectory(prefix="mantis deadline путь ") as directory:
            root = Path(directory); now = [1000.0]
            state, vectors, _, _ = self.fixture(root, lambda: now[0])
            state.purge_issue(1)
            now[0] += 300
            state.purge_issue(2)
            state.maintenance_update(phase="failed", reason="fixture retained failure")
            vectors.close(); state.close()
            state = State(root / "index", root / "files", clock=lambda: now[0])
            vectors = Vectors(state)
            try:
                self.assertEqual(state.maintenance_status()["oldest_at"], 1000)
                self.assertEqual(state.maintenance_status()["deadline_at"], 4600)
                now[0] = 4601
                self.assertTrue(state.maintenance_status()["deadline_missed"])
                self.assertTrue(state.one("SELECT id FROM vector_deletes"))
            finally:
                vectors.close(); state.close()

    def test_failure_after_pointer_commit_rebinds_memory_without_closing_authority(self):
        from contextlib import contextmanager
        with tempfile.TemporaryDirectory(prefix="mantis commit путь ") as directory:
            state, vectors, _, _ = self.fixture(Path(directory))
            original = vectors.generation
            transact = state.transaction
            @contextmanager
            def commit_then_fail():
                with transact():
                    yield
                if state.one("SELECT value FROM meta WHERE key='vector_generation'")["value"] != original:
                    raise OSError("injected after real pointer COMMIT")
            try:
                with patch.object(state, "transaction", side_effect=commit_then_fail):
                    with self.assertRaisesRegex(OSError, "after real pointer"):
                        vectors.compact()
                self.assertNotEqual(vectors.generation, original)
                self.assertEqual(vectors.generation, state.one("SELECT value FROM meta WHERE key='vector_generation'")["value"])
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                vectors.close(); state.close()
                state = State(Path(directory) / "index", Path(directory) / "files")
                vectors = Vectors(state)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
            finally:
                vectors.close(); state.close()

    def test_cancelled_copy_preserves_failed_marker_serving_and_debt(self):
        with tempfile.TemporaryDirectory(prefix="mantis cancellation путь ") as directory:
            state, vectors, _, index = self.fixture(Path(directory))
            original = vectors.generation
            try:
                state.purge_issue(99)
                oldest = state.maintenance_status()["oldest_at"]
                index.stop.set()
                with self.assertRaisesRegex(RuntimeError, "stopping"):
                    vectors.compact()
                self.assertEqual(vectors.generation, original)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                self.assertTrue(state.all("SELECT key FROM meta WHERE key GLOB 'vector_build_*'"))
                self.assertEqual(state.maintenance_status()["oldest_at"], oldest)
            finally:
                vectors.close(); state.close()

    def test_unreadable_postcommit_authority_keeps_both_handles_until_actual_owner_restart(self):
        # A normal child exit, followed by another State owner, exercises the
        # recovery continuation. Do not fake recovery by clearing failed flags
        # or force-closing a collection whose committed role is unreadable.
        child = '''
import sqlite3, sys
from pathlib import Path
from contextlib import contextmanager
from unittest.mock import patch
from test_maintenance import MaintenanceTests
state, vectors, _, _ = MaintenanceTests().fixture(Path(sys.argv[1]))
old = vectors.generation
transaction, one = state.transaction, state.one
unreadable = [False]
@contextmanager
def commit_then_lose_storage():
    with transaction():
        yield
    if one("SELECT value FROM meta WHERE key='vector_generation'")["value"] != old:
        unreadable[0] = True
        raise OSError('original postcommit storage failure')
def read(sql, args=()):
    if unreadable[0]:
        raise sqlite3.OperationalError('secondary diagnostics unavailable')
    return one(sql, args)
with patch.object(state, 'transaction', side_effect=commit_then_lose_storage), patch.object(state, 'one', side_effect=read):
    try:
        vectors.compact()
    except OSError as exc:
        assert str(exc) == 'original postcommit storage failure'
    else:
        raise AssertionError('Expected the original failed publication boundary')
assert vectors.failed and len(vectors.uncertain) == 1
pointer = one("SELECT value FROM meta WHERE key='vector_generation'")["value"]
assert pointer != old and vectors.generation == old
assert (vectors.root / old).is_dir() and (vectors.root / pointer).is_dir()
for call in (lambda: vectors.query([1.0] + [0.0] * 4095), vectors._remove_old, vectors.close):
    try:
        call()
    except RuntimeError as exc:
        assert 'authority is unreadable' in str(exc)
    else:
        raise AssertionError('Uncertain authority must preserve both handles')
assert (vectors.root / old).is_dir() and (vectors.root / pointer).is_dir()
state.close()
print('uncertain authority retained until process exit', flush=True)
'''
        with tempfile.TemporaryDirectory(prefix="mantis uncertain restart путь ") as directory:
            completed = subprocess.run([sys.executable, '-X', 'utf8', '-B', '-c', child, directory],
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, encoding='utf-8',
                                       errors='strict', timeout=30)
            self.assertEqual(completed.returncode, 0, completed.stdout + completed.stderr)
            self.assertIn('retained until process exit', completed.stdout)
            state = State(Path(directory) / 'index', Path(directory) / 'files')
            vectors = Vectors(state)
            try:
                self.assertEqual(vectors.generation, state.one(
                    "SELECT value FROM meta WHERE key='vector_generation'")['value'])
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                self.assertFalse(vectors.failed)
            finally:
                vectors.close(); state.close()

    def test_actual_generation_swap_rebinds_inflight_query_without_rebuying_embedding(self):
        with tempfile.TemporaryDirectory(prefix="mantis query epoch путь ") as directory:
            state, vectors, _, index = self.fixture(Path(directory))
            index.catalogs()
            index.embeddings = query_provider(state)
            old = vectors.generation
            begin = SearchReader.begin_snapshot
            moved = []
            def publish_before_sql(reader):
                if not moved:
                    moved.append(True)
                    vectors.compact()
                return begin(reader)
            try:
                with patch.object(SearchReader, 'begin_snapshot', new=publish_before_sql), \
                        patch.object(vectors, 'query', wraps=vectors.query) as query:
                    result = index.search('Решение', semantic=True)
                self.assertNotEqual(vectors.generation, old)
                self.assertTrue(result['ok'])
                self.assertEqual(result['semantic_query'], 'available')
                self.assertEqual([row['id'] for row in result['issues']], [1])
                self.assertEqual(query.call_count, 2, 'The SQL epoch mismatch must rebind the actual native query')
                self.assertEqual(state.one('SELECT COUNT(*) AS n FROM charges')['n'], 1,
                                 'Rebinding may not purchase or reserve the query embedding twice')
                self.assertEqual(state.one('SELECT status FROM charges')['status'], 'settled')
            finally:
                index.embeddings.close(); vectors.close(); state.close()

    def test_real_sqlite_full_and_secondary_diagnostic_failure_do_not_poison_readable_authority(self):
        with tempfile.TemporaryDirectory(prefix="mantis SQL FULL publication путь ") as directory:
            root = Path(directory)
            state, vectors, _, _ = self.fixture(root)
            old = vectors.generation
            run, update = state.run, state.maintenance_update
            def full(sql, args=()):
                if sql == "INSERT OR REPLACE INTO meta VALUES('vector_generation',?)" and args[0] != old:
                    pages = state.db.execute('PRAGMA page_count').fetchone()[0]
                    state.db.execute(f'PRAGMA max_page_count={pages}')
                    state.db.execute("INSERT INTO meta VALUES('full-fault',zeroblob(1048576))")
                return run(sql, args)
            def diagnostics(**values):
                if values.get('phase') == 'failed':
                    raise sqlite3.OperationalError('secondary diagnostic write failed')
                return update(**values)
            try:
                with patch.object(state, 'run', side_effect=full), \
                        patch.object(state, 'maintenance_update', side_effect=diagnostics):
                    with self.assertRaises(sqlite3.OperationalError) as caught:
                        vectors.compact()
                self.assertEqual(caught.exception.sqlite_errorcode, sqlite3.SQLITE_FULL)
                self.assertFalse(state.db.in_transaction)
                state.db.execute('PRAGMA max_page_count=1000000')
                self.assertEqual(state.one("SELECT value FROM meta WHERE key='vector_generation'")['value'], old)
                self.assertEqual(vectors.generation, old)
                self.assertFalse(vectors.failed)
                self.assertFalse(vectors.uncertain)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                failed = {r['key'].removeprefix('vector_build_') for r in state.all(
                    "SELECT key FROM meta WHERE key GLOB 'vector_build_*'")}
                self.assertTrue(failed)
                vectors._remove_old()
                self.assertTrue(all((vectors.root / name).is_dir() for name in failed))
                vectors.close(); state.close()
                state = State(root / 'index', root / 'files'); vectors = Vectors(state)
                self.assertEqual(vectors.generation, old)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                self.assertTrue(all((vectors.root / name).is_dir() for name in failed))
            finally:
                vectors.close(); state.close()

    def test_lifecycle_shutdown_keeps_owner_and_native_leases_until_worker_finishes(self):
        clock = [1000.0]
        with tempfile.TemporaryDirectory(prefix="mantis worker shutdown путь ") as directory:
            root = Path(directory)
            state, vectors, api, index = self.fixture(root, clock=lambda: clock[0])
            api.items[2] = ticket(2)
            index.refresh(2); pump(index, flush=True)
            api.items.pop(1)
            state.purge_issue(1)
            clock[0] += 31
            entered, release = threading.Event(), threading.Event()
            create = vectors._create
            def candidate(path, flat=False):
                return CollectionBarrier(create(path, flat), entered, release)
            closed = False
            try:
                with patch.object(vectors, '_create', side_effect=candidate):
                    index.start()
                    self.assertTrue(entered.wait(8), 'The lifecycle maintenance worker must reach a real native write')
                    begin = time.monotonic()
                    with self.assertRaisesRegex(RuntimeError, 'maintenance is still stopping'):
                        index.close()
                    self.assertLess(time.monotonic() - begin, 8)
                    self.assertTrue(index.maintenance_worker.is_alive())
                    self.assertTrue(state.one('SELECT 1 FROM issues WHERE id=2'))
                    with self.assertRaisesRegex(RuntimeError, 'already has an owner'):
                        State(root / 'index', root / 'files')
                    self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 4,
                                     'Shutdown may not close the collection beneath the active native copy')
                    release.set()
                    index.maintenance_worker.join(8)
                    self.assertFalse(index.maintenance_worker.is_alive())
                    self.assertTrue(state.all("SELECT key FROM meta WHERE key GLOB 'vector_build_*'"))
                    self.assertIsNone(state.one('SELECT 1 FROM issues WHERE id=1'))
                    index.close(); closed = True
                state = State(root / 'index', root / 'files')
                vectors = Vectors(state)
                self.assertTrue(state.all("SELECT key FROM meta WHERE key GLOB 'vector_build_*'"))
                self.assertTrue(state.one('SELECT 1 FROM issues WHERE id=2'))
                self.assertIsNone(state.one('SELECT 1 FROM issues WHERE id=1'))
                vectors.close(); state.close()
            finally:
                release.set()
                if not closed:
                    if index.maintenance_worker:
                        index.maintenance_worker.join(10)
                    index.close()

    def test_each_precommit_failure_retains_authority_and_failed_build(self):
        for boundary in ("_copy", "_verified", "_hnsw"):
            with self.subTest(boundary=boundary), tempfile.TemporaryDirectory(prefix="mantis failure путь ") as directory:
                state, vectors, _, _ = self.fixture(Path(directory))
                old = vectors.generation
                try:
                    with patch.object(vectors, boundary, side_effect=OSError("injected " + boundary)):
                        with self.assertRaisesRegex(OSError, "injected"):
                            vectors.compact()
                    self.assertEqual(vectors.generation, old)
                    self.assertEqual(state.one("SELECT value FROM meta WHERE key='vector_generation'")["value"], old)
                    self.assertTrue(state.all("SELECT key FROM meta WHERE key GLOB 'vector_build_*'"))
                    self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                finally:
                    vectors.close(); state.close()

    def test_busy_sources_bound_catchup_without_lying_about_ready_vectors(self):
        with tempfile.TemporaryDirectory(prefix="mantis CAS путь ") as directory:
            state, vectors, _, _ = self.fixture(Path(directory))
            old = vectors.generation
            verified = vectors._verified
            calls = []
            def movement(*args):
                verified(*args)
                calls.append(1)
                with state.transaction():
                    state.changed()
            try:
                with patch.object(vectors, "_verified", side_effect=movement):
                    with self.assertRaisesRegex(RuntimeError, "bounded catch-up"):
                        vectors.compact()
                self.assertEqual(len(calls), 4, "Initial verification + exactly three bounded CAS attempts")
                self.assertEqual(vectors.generation, old)
                self.assertEqual(state.maintenance_status()["phase"], "deferred")
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
            finally:
                vectors.close(); state.close()

    def test_explicit_rebuild_waits_for_leases_without_blocking_status_and_has_resume_continuation(self):
        from fastmcp import Client, FastMCP
        from mantis_runtime import Runtime
        from mantis_write import Writer
        async def scenario():
            with tempfile.TemporaryDirectory(prefix="mantis rebuild lease путь ") as directory:
                state, vectors, _, index = self.fixture(Path(directory))
                index.paused.set()
                state.run("UPDATE meta SET value='1' WHERE key='index_paused'")
                runtime = Runtime.__new__(Runtime)
                runtime.index, runtime.error, runtime.writer = index, "", Writer(index, False)
                mcp = FastMCP('native rebuild lifecycle'); runtime.register(mcp)
                entered = threading.Event()
                close = vectors.close
                def waiting_close():
                    entered.set()
                    close()
                lease = vectors._lease(); lease.__enter__(); released = False
                tasks = []
                try:
                    with patch.object(vectors, "close", side_effect=waiting_close):
                        async with Client(mcp) as client:
                            try:
                                rebuilding = asyncio.create_task(client.call_tool('index_control', {'action': 'rebuild_vectors'}))
                                tasks.append(rebuilding)
                                self.assertTrue(await asyncio.to_thread(entered.wait, 2))
                                status_task = asyncio.create_task(client.call_tool('index_control', {}))
                                tasks.append(status_task)
                                done, _ = await asyncio.wait([status_task], timeout=2)
                                self.assertIn(status_task, done, "status must finish within 2 seconds while native close drains a lease")
                                status = await status_task
                                self.assertTrue(status.structured_content['work_in_progress'])
                                lexical = await client.call_tool('search_tickets', {'query': 'решения', 'semantic': False})
                                self.assertTrue(lexical.structured_content['issues'])
                                early = await client.call_tool('index_control', {'action': 'resume'}, raise_on_error=False)
                                self.assertTrue(early.is_error)
                                self.assertTrue(index.paused.is_set())
                                lease.__exit__(None, None, None); released = True
                                done = await rebuilding
                                self.assertFalse(done.is_error)
                                resumed = await client.call_tool('index_control', {'action': 'resume'})
                                self.assertFalse(resumed.structured_content['paused'])
                            finally:
                                # Release the REAL lease before closing the
                                # MCP transport; cancellation must not strand
                                # the test's own server-side in-flight request.
                                if not released:
                                    lease.__exit__(None, None, None); released = True
                                await asyncio.gather(*tasks, return_exceptions=True)
                finally:
                    if not released:
                        lease.__exit__(None, None, None)
                    if index.vectors:
                        index.vectors.close()
                    state.close()
        asyncio.run(scenario())

    def test_failed_explicit_rebuild_keeps_old_pointer_and_marks_new_failed_root(self):
        with tempfile.TemporaryDirectory(prefix="mantis rebuild failure путь ") as directory:
            state, vectors, _, _ = self.fixture(Path(directory))
            old, run = vectors.generation, state.run
            def failed_reset(sql, args=()):
                if sql.startswith("UPDATE fragments SET vector_version='',vector_id=''"):
                    raise OSError("injected rebuild SQLite FULL")
                return run(sql, args)
            try:
                with patch.object(state, "run", side_effect=failed_reset):
                    with self.assertRaisesRegex(OSError, "rebuild SQLite FULL"):
                        Vectors(state, rebuild=True)
                self.assertEqual(state.one("SELECT value FROM meta WHERE key='vector_generation'")["value"], old)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                failed = {r["key"].removeprefix('vector_build_') for r in state.all(
                    "SELECT key FROM meta WHERE key GLOB 'vector_build_*'")}
                self.assertTrue(failed)
                self.assertEqual({p.name for p in vectors.root.iterdir()}, {old} | failed)
                vectors._remove_old()
                self.assertTrue(all((vectors.root / name).exists() for name in failed))
            finally:
                vectors.close(); state.close()


    def test_three_retained_failures_stop_allocating_and_existing_operator_tool_finishes_debt(self):
        from fastmcp import Client, FastMCP
        from mantis_runtime import Runtime
        from mantis_write import Writer
        import hashlib

        async def scenario():
            with tempfile.TemporaryDirectory(prefix="mantis bounded recovery путь ") as directory:
                now = [1000.0]
                state, vectors, api, index = self.fixture(Path(directory), lambda: now[0])
                api.items[2] = ticket(2)
                index.refresh(2); pump(index, flush=True)
                keys = [r['vector_id'] for r in state.all('SELECT vector_id FROM fragments WHERE issue_id=2')]
                self.assertTrue(keys)
                state.purge_issue(1)
                oldest = state.maintenance_status()['oldest_at']
                serving = vectors.generation
                copy = vectors._copy
                def failed_copy(*args):
                    copy(*args)
                    raise OSError('retained private copy fixture failure')
                try:
                    with patch.object(vectors, '_copy', side_effect=failed_copy):
                        for delay in (31, 31, 61):
                            now[0] += delay
                            self.assertFalse(index.maintenance_once())
                    failed = {r['key'].removeprefix('vector_build_') for r in state.all(
                        "SELECT key FROM meta WHERE key GLOB 'vector_build_*'")}
                    self.assertEqual(len(failed), 3)
                    self.assertEqual(state.maintenance_status()['failures'], 3)
                    self.assertEqual(state.maintenance_status()['oldest_at'], oldest)
                    roots = {p.name for p in vectors.root.iterdir()}
                    self.assertEqual(roots, failed | {serving})
                    now[0] += 121
                    self.assertFalse(index.maintenance_once())
                    self.assertEqual({p.name for p in vectors.root.iterdir()}, roots)
                    self.assertEqual(vectors.existing(keys), set(keys))
                    def retained_bytes():
                        return {str(p.relative_to(vectors.root)): hashlib.sha256(p.read_bytes()).hexdigest()
                                for name in failed for p in (vectors.root / name).rglob('*') if p.is_file()}
                    self.assertTrue(retained_bytes(), "The bounded retry must retain failed-build evidence")
                    calls = list(index.embeddings.calls)
                    runtime = Runtime.__new__(Runtime)
                    runtime.index, runtime.error, runtime.writer = index, '', Writer(index, False)
                    mcp = FastMCP('existing-maintenance-continuation'); runtime.register(mcp)
                    async with Client(mcp) as client:
                        paused = await client.call_tool('index_control', {'action': 'pause', 'actor': 'recovery fixture'})
                        self.assertFalse(paused.is_error)
                        compact = await client.call_tool('index_control', {'action': 'compact_vectors', 'actor': 'recovery fixture'})
                        self.assertFalse(compact.is_error)
                        resumed = await client.call_tool('index_control', {'action': 'resume', 'actor': 'recovery fixture'})
                        self.assertFalse(resumed.is_error)
                        self.assertFalse(resumed.structured_content['paused'])
                    self.assertNotEqual(vectors.generation, serving)
                    self.assertFalse((vectors.root / serving).exists())
                    self.assertEqual(vectors.existing(keys), set(keys))
                    self.assertEqual(retained_bytes(), {})
                    self.assertTrue(all(not (vectors.root / name).exists() for name in failed))
                    self.assertEqual(index.embeddings.calls, calls)
                    self.assertIsNone(state.maintenance_status()['oldest_at'])
                    self.assertEqual(state.maintenance_status()['failures'], 0)
                    self.assertFalse(state.all('SELECT id FROM vector_deletes'))
                    self.assertFalse(index.search('#1', semantic=False)['issues'])
                finally:
                    vectors.close(); state.close()
        asyncio.run(scenario())


if __name__ == "__main__":
    unittest.main()
