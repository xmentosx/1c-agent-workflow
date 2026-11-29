"""Real Zvec qualification: run with the pinned runtime dependencies installed."""
import tempfile
import unittest
import uuid
import errno
from unittest.mock import patch
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from mantis_state import State, digest
from mantis_index import Index, Vectors
from mantis_vector_migration import build as build_hnsw, switch as switch_generation, is_hnsw
from test_index import FakeApi, ticket


class FixedEmbeddings:
    def __init__(self):
        self.calls = []

    def embed(self, texts):
        self.calls.append(list(texts))
        return [[1.0] + [0.0] * 4095 for _ in texts]


def pump(index, batch=32, flush=False):
    """Exercise the production dispatch/publication path without a timer thread."""
    index.embedding_batch = batch
    with ThreadPoolExecutor(max_workers=1) as pool:
        index._dispatch_embedding(pool)
        for future in list(index.embedding_inflight):
            index._publish_embedding(future)
    if flush:
        index._flush_due_embeddings(force=True)


class ZvecTests(unittest.TestCase):
    def test_enospc_compaction_preserves_current_and_failed_build_through_restart(self):
        with tempfile.TemporaryDirectory(prefix="mantis Failed поколение ") as directory:
            root = Path(directory)
            state = State(root / "state", root / "files")
            vectors = Vectors(state)
            current = vectors.generation
            vectors.upsert_batch([("paid", [1.0] + [0.0] * 4095)])
            state.run("INSERT INTO fragments(id,issue_id,kind,note_id,file_id,source,text,folded,version,vector_version,vector_id) "
                      "VALUES('fragment',1,'summary',0,0,'fragment','text','text','v1','v1','paid')")
            create = vectors._create
            failed_paths = []
            class FailedBuild:
                def upsert(self, docs):
                    raise OSError(errno.ENOSPC, "No space left on device")
                def close(self):
                    raise RuntimeError("secondary close failure")
            def fail_build(path, flat=False):
                new = create(path, flat=flat)
                new.close()
                failed_paths.append(path)
                return FailedBuild()
            try:
                with patch.object(vectors, "_create", side_effect=fail_build):
                    with self.assertRaises(OSError) as caught:
                        vectors.compact()
                self.assertEqual(caught.exception.errno, errno.ENOSPC)
                self.assertEqual(vectors.generation, current)
                self.assertEqual(vectors.existing(["paid"]), {"paid"})
                self.assertTrue(failed_paths[0].exists())
                report = vectors.storage()
                self.assertEqual({r["role"] for r in report["generations"]}, {"current", "retained_build"})
                self.assertGreater(report["total_bytes"], report["bytes"])
            finally:
                vectors.close()
                state.close()
            state = State(root / "state", root / "files")
            vectors = Vectors(state)
            try:
                self.assertEqual(vectors.generation, current)
                self.assertTrue(failed_paths[0].exists(), "Failed evidence must survive owner restart")
                vectors.compact()
                self.assertNotEqual(vectors.generation, current)
                self.assertEqual(vectors.existing(["paid"]), {"paid"})
                self.assertFalse(failed_paths[0].exists(), "Verified publication retires the unpublished build")
            finally:
                vectors.close()
                state.close()

    def test_flat_to_hnsw_switch_and_rollback_preserve_paid_vectors(self):
        import zvec
        with tempfile.TemporaryDirectory(prefix="mantis Векторы ") as directory:
            root = Path(directory)
            state_path, files = root / "state", root / "files"
            state = State(state_path, files)
            (state_path / "vectors").mkdir()
            old, candidate = uuid.uuid4().hex, uuid.uuid4().hex
            flat = zvec.create_and_open(str(state_path / "vectors" / old),
                zvec.CollectionSchema(name="mantis", vectors=zvec.VectorSchema(
                    "embedding", zvec.DataType.VECTOR_FP32, 4096)))
            vector = [1.0] + [0.0] * 4095
            self.assertTrue(flat.upsert([zvec.Doc(id="paid-vector", vectors={"embedding": vector})])[0].ok())
            flat.flush()
            flat.close()
            state.run("INSERT OR REPLACE INTO meta VALUES('vector_generation',?)", (old,))
            state.run("UPDATE meta SET value='1' WHERE key='index_paused'")
            state.run("INSERT INTO fragments(id,issue_id,kind,note_id,file_id,source,text,folded,version,vector_version,vector_id) "
                      "VALUES('fragment',1,'summary',0,0,'fragment','text','text','v1','v1','paid-vector')")
            state.close()

            built = build_hnsw(state_path, old, candidate)
            self.assertEqual(built["vectors"], 1)
            state = State(state_path, files)
            with self.assertRaisesRegex(RuntimeError, "owner"):
                switch_generation(state_path, files, old, candidate)
            state.close()
            switched = switch_generation(state_path, files, old, candidate)
            self.assertEqual(switched["verified_current_vectors"], 1)
            state = State(state_path, files)
            vectors = Vectors(state)
            self.assertTrue(is_hnsw(vectors.collection))
            self.assertEqual(vectors.query(vector, limit=1), ["paid-vector"])
            self.assertTrue((state_path / "vectors" / old).exists())
            vectors.close()
            state.close()
            switch_generation(state_path, files, candidate, old, rollback=True)
            state = State(state_path, files)
            vectors = Vectors(state)
            self.assertFalse(is_hnsw(vectors.collection))
            self.assertEqual(vectors.query(vector, limit=1), ["paid-vector"])
            self.assertFalse((state_path / "vectors" / candidate).exists())
            vectors.close()
            state.close()
            replacement = uuid.uuid4().hex
            build_hnsw(state_path, old, replacement)
            switch_generation(state_path, files, old, replacement)
            state = State(state_path, files)
            vectors = Vectors(state)
            vectors.upsert_batch([("new-vector", [0.0, 1.0] + [0.0] * 4094)])
            self.assertFalse((state_path / "vectors" / old).exists(),
                             "A stale Flat rollback must retire after the first HNSW write")
            self.assertEqual(vectors.existing(["paid-vector", "new-vector"]),
                             {"paid-vector", "new-vector"})
            vectors.close()
            state.close()

    def test_full_disk_batch_uses_one_segment_and_reopens(self):
        with tempfile.TemporaryDirectory(prefix="mantis Векторы ") as directory:
            root = Path(directory)
            state = State(root / "state", root / "files")
            vectors = Vectors(state)
            try:
                rows = [(f"batch-{i}", [float(i + 1)] + [0.0] * 4095) for i in range(512)]
                vectors.upsert_batch(rows)
                data = vectors.storage()
                self.assertLess(data["bytes"], 24 << 20,
                                "One durable batch must not create a separate large segment per vector")
                self.assertEqual(len(vectors.existing([key for key, _ in rows])), 512)
                vectors.close()
                state.close()
                state = State(root / "state", root / "files")
                vectors = Vectors(state)
                self.assertEqual(len(vectors.existing([key for key, _ in rows])), 512)
            finally:
                vectors.close()
                state.close()

    def test_paid_spool_survives_restart_and_compaction_reuses_vectors(self):
        with tempfile.TemporaryDirectory(prefix="mantis Векторы ") as directory:
            root = Path(directory)
            state = State(root / "state", root / "files")
            api = FakeApi()
            provider = FixedEmbeddings()
            vectors = Vectors(state)
            index = Index(state, api, vectors, provider)
            index.refresh(1)
            pump(index, batch=1)
            self.assertEqual(state.one("SELECT COUNT(*) AS n FROM embedding_spool")["n"], 1)
            self.assertEqual(state.health()["embedding_backlog"], 2)
            state.run("UPDATE meta SET value='1' WHERE key='index_paused'")
            vectors.close()
            state.close()

            state = State(root / "state", root / "files")
            vectors = Vectors(state)
            index = Index(state, api, vectors, provider)
            try:
                self.assertTrue(index.paused.is_set(), "A restart must preserve the user pause")
                state.run("UPDATE meta SET value='0' WHERE key='index_paused'")
                index.paused.clear()
                pump(index, batch=1)
                pump(index, batch=1, flush=True)
                self.assertEqual(len(provider.calls), 2, "Durably spooled paid results must not be bought again")
                self.assertEqual(state.health()["embedding_backlog"], 0)
                self.assertEqual(state.one("SELECT COUNT(*) AS n FROM embedding_spool")["n"], 0)
                original_size = vectors.storage()["bytes"]
                old_generation = vectors.generation
                result = vectors.compact()
                self.assertLess(result["bytes"], original_size)
                self.assertNotEqual(vectors.generation, old_generation)
                self.assertFalse((root / "state" / "vectors" / old_generation).exists())
                self.assertEqual(len(provider.calls), 2, "Compaction must not call the embedding provider")
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
            finally:
                vectors.close()
                state.close()

    def test_crash_after_zvec_flush_reconciles_spool_without_purchase(self):
        with tempfile.TemporaryDirectory(prefix="mantis Векторы ") as directory:
            root = Path(directory)
            state = State(root / "state", root / "files")
            api = FakeApi()
            provider = FixedEmbeddings()
            vectors = Vectors(state)
            index = Index(state, api, vectors, provider)
            index.refresh(1)
            pump(index, batch=1)
            paid = state.one("SELECT fragment_id,version,vector FROM embedding_spool")
            from array import array
            vector = array("f")
            vector.frombytes(paid["vector"])
            vectors.upsert_batch([(digest([paid["fragment_id"], paid["version"]]), vector)])
            vectors.close()
            state.close()

            state = State(root / "state", root / "files")
            vectors = Vectors(state)
            index = Index(state, api, vectors, provider)
            try:
                pump(index, batch=1)
                pump(index, batch=1, flush=True)
                self.assertEqual(len(provider.calls), 2)
                self.assertEqual(state.health()["embedding_backlog"], 0)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                index.refresh(1)
                state.purge_issue(1)
                self.assertEqual(state.one("SELECT COUNT(*) AS n FROM embedding_spool")["n"], 0)
            finally:
                vectors.close()
                state.close()

    def test_revoked_spool_is_reconciled_with_or_without_a_durable_vector(self):
        from array import array
        for flushed in (False, True):
            with self.subTest(flushed=flushed), tempfile.TemporaryDirectory(prefix="mantis Векторы ") as directory:
                root = Path(directory)
                state = State(root / "state", root / "files")
                vectors = Vectors(state)
                index = Index(state, FakeApi(), vectors, FixedEmbeddings())
                index.refresh(1)
                pump(index, batch=1)
                paid = state.one("SELECT fragment_id,version,vector FROM embedding_spool")
                key = digest([paid["fragment_id"], paid["version"]])
                original_generation = vectors.generation
                if flushed:
                    vector = array("f")
                    vector.frombytes(paid["vector"])
                    vectors.upsert_batch([(key, vector)])
                state.purge_issue(1)
                self.assertIsNotNone(state.one("SELECT id FROM vector_deletes WHERE id=?", (key,)))
                vectors.close()
                state.close()
                state = State(root / "state", root / "files")
                vectors = Vectors(state)
                index = Index(state, FakeApi(), vectors, FixedEmbeddings())
                try:
                    # Startup now schedules physical maintenance rather than
                    # hiding a full native rebuild inside Index construction.
                    # Exercise the same owner drain explicitly; retain every
                    # original durability/physical-retirement assertion below.
                    self.assertTrue(index.cleanup())
                    self.assertFalse(vectors.existing([key]))
                    self.assertEqual(state.health()["cleanup_pending"], 0)
                    self.assertEqual(state.health()["vector_deletes_pending"], 0)
                    self.assertEqual(vectors.generation == original_generation, not flushed,
                                     "Only a durable revoked vector needs generation compaction")
                finally:
                    vectors.close()
                    state.close()

    def test_projection_crash_replay_purge_regain_and_unicode_path(self):
        with tempfile.TemporaryDirectory(prefix="mantis Векторы ") as directory:
            root = Path(directory)
            state = State(root / "state", root / "files")
            api = FakeApi()
            api.items[2] = ticket(2, text="second")
            provider = FixedEmbeddings()
            vectors = Vectors(state)
            index = Index(state, api, vectors, provider)
            try:
                index.refresh(1)
                index.refresh(2)
                pump(index, flush=True)
                self.assertEqual(state.health()["embedding_backlog"], 0)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 4)
                calls = len(provider.calls)
                index.refresh(1)
                pump(index, flush=True)
                self.assertEqual(len(provider.calls), calls)
                # Simulate crash after Zvec upsert, before SQLite completion.
                state.run("UPDATE fragments SET vector_version='' WHERE issue_id=1")
                orphan = root / "state" / "vectors" / uuid.uuid4().hex
                uncommitted = vectors._create(orphan)
                uncommitted.close()
                vectors.close()
                state.close()
                state = State(root / "state", root / "files")
                vectors = Vectors(state)
                self.assertFalse(orphan.exists(), "Unpublished generations must be retired before serving")
                index = Index(state, api, vectors, provider)
                pump(index, flush=True)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 4)
                self.assertEqual(len(provider.calls), calls, "durable Zvec success must not be purchased again after a lost SQLite completion")
                old_generation = vectors.generation
                state.purge_issue(1)
                index.cleanup()
                self.assertNotEqual(vectors.generation, old_generation)
                self.assertFalse((root / "state" / "vectors" / old_generation).exists())
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 2)
                self.assertEqual(state.health()["cleanup_pending"], 0)
                index.refresh(1)
                pump(index, flush=True)
                self.assertEqual(len(vectors.query([1.0] + [0.0] * 4095)), 4)
                print("Unicode round trip: путь с пробелом / original имя.txt")
            finally:
                vectors.close()
                state.close()


if __name__ == "__main__":
    unittest.main()
