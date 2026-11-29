"""Owned vector projection: private COW work never holds the serving/SQL locks."""
from __future__ import annotations

import math
import re
import shutil
import threading
import time
import uuid
from contextlib import contextmanager

from mantis_state import SearchReader, State, is_link

HNSW_CANDIDATES = 500
HNSW_EF = 1000
VECTOR_OPERATION_SECONDS = 50
MAINTENANCE_RESERVE = 2 << 30


class MaintenanceDeferred(RuntimeError):
    """Admission/CAS/reader drain can retry without allocating another candidate."""


class Generation:
    def __init__(self, name, collection):
        self.name, self.collection = name, collection
        self.operation = threading.RLock()
        self.readers = 0


class Vectors:
    def __init__(self, state: State, dimension=4096, rebuild=False):
        import zvec
        self.z, self.state, self.dimension = zvec, state, dimension
        # Order: publication -> State -> binding. Native I/O only under the
        # leased collection's operation lock, NEVER under State/binding.
        self.publication = threading.RLock()
        self.lock = threading.RLock()
        self.condition = threading.Condition(self.lock)
        self.maintenance_lock = threading.Lock()
        self.retirement = threading.RLock()
        self.failed = self.closing = False
        self.cancel = threading.Event()
        self.uncertain = []
        self.root = state.root / "vectors"
        self.root.mkdir(exist_ok=True)
        row = state.one("SELECT value FROM meta WHERE key='vector_generation'")
        name = row["value"] if row and not rebuild else uuid.uuid4().hex
        self._path(name)
        path = self.root / name
        if row and not rebuild and not path.exists():
            raise RuntimeError("Vector generation is missing; index_control(rebuild_vectors) explicitly rebuilds it within the embedding budget, keeping journal and revocations")
        creating = not path.exists()
        build_key = "vector_build_" + name
        if creating:
            # Rebuild/startup allocation has the SAME retention invariant as
            # COW. An IO/FULL failure must not leave an unmarked disposable root.
            state.run("INSERT INTO meta VALUES(?,?)", (build_key, "unpublished"))
        collection = None
        try:
            collection = self._create(path) if creating else zvec.open(str(path))
            self.current = Generation(name, collection)
            self.handles = {name: self.current}
            with state.transaction():
                state.run("INSERT OR REPLACE INTO meta VALUES('vector_generation',?)", (name,))
                if rebuild:
                    state.run("UPDATE fragments SET vector_version='',vector_id=''")
                    state.changed(source=False)
                if creating:
                    state.run("DELETE FROM meta WHERE key=?", (build_key,))
        except BaseException:
            if collection is not None:
                try:
                    collection.close()
                except Exception:
                    pass
            raise
        self._remove_old()

    @property
    def generation(self):
        with self.lock:
            return self.current.name

    @property
    def collection(self):
        # Compatibility for the offline migration diagnostics. Runtime access
        # MUST use a lease, including close, existing and paid publication.
        return self.current.collection

    def _path(self, name):
        if not re.fullmatch(r"[a-f0-9]{32}", name) or is_link(self.root) or is_link(self.root / name):
            raise RuntimeError("Unexpected Mantis vector generation; inspect the owned volume")
        return self.root / name

    @contextmanager
    def _lease(self):
        with self.condition:
            if self.uncertain:
                raise RuntimeError("Mantis publication authority is unreadable; preserve both generations and restart this owner after storage recovery")
            if self.closing:
                raise RuntimeError("Mantis vector owner is stopping; retry after restart")
            handle = self.current
            handle.readers += 1
        try:
            yield handle
        finally:
            with self.condition:
                handle.readers -= 1
                self.condition.notify_all()

    @contextmanager
    def _operation(self, handle, deadline=None):
        seconds = VECTOR_OPERATION_SECONDS if deadline is None else deadline - time.monotonic()
        if seconds <= 0 or not handle.operation.acquire(timeout=seconds):
            raise TimeoutError("Mantis vector operation deadline exceeded; the active native lease is retained")
        try:
            yield handle.collection
        finally:
            handle.operation.release()

    def _create(self, path, flat=False):
        index = (self.z.FlatIndexParam(metric_type=self.z.MetricType.IP) if flat else
                 self.z.HnswIndexParam(metric_type=self.z.MetricType.IP, m=16,
                                      ef_construction=100, quantize_type=self.z.QuantizeType.INT8))
        return self.z.create_and_open(str(path), self.z.CollectionSchema(name="mantis",
            vectors=self.z.VectorSchema("embedding", self.z.DataType.VECTOR_FP32, self.dimension, index_param=index)))

    def _hnsw(self, collection=None):
        return isinstance((collection or self.collection).schema.vectors[0].index_param, self.z.HnswIndexParam)

    def _protected(self):
        row = self.state.one("SELECT value FROM meta WHERE key='vector_rollback_generation'")
        retained = {row["value"]} if row else set()
        retained.update(row["key"].removeprefix("vector_build_") for row in
                        self.state.all("SELECT key FROM meta WHERE key GLOB 'vector_build_*'"))
        for name in retained:
            self._path(name)
        return retained

    def _remove_old(self):
        """Never close a leased object. Large deletes run outside request locks."""
        if self.uncertain:
            raise RuntimeError("Mantis publication authority is unreadable; preserve both generations until storage recovery and owner restart")
        with self.retirement:
            return self._retire_old()

    def _retire_old(self):
        protected = self._protected()
        for path in list(self.root.iterdir()):
            self._path(path.name)
            with self.lock:
                if path.name == self.current.name or path.name in protected:
                    continue
                handle = self.handles.get(path.name)
                if handle and handle.readers:
                    continue
            if handle:
                # No caller can newly bind this retired handle; every existing
                # caller has released its actual native work, not just a timer.
                handle.collection.close()
                with self.lock:
                    del self.handles[path.name]
            shutil.rmtree(path)
        protected = self._protected()
        return not any(p.name != self.generation and p.name not in protected for p in self.root.iterdir())

    def upsert_batch(self, rows, *, retire=True):
        for _, vector in rows:
            if len(vector) != self.dimension or not all(math.isfinite(v) for v in vector):
                raise ValueError("Embedding dimension or finite-value check failed")
        if not rows:
            return
        with self.publication:
            with self._lease() as handle, self._operation(handle) as collection:
                if self.failed:
                    raise RuntimeError("Zvec write failed; restart the Mantis owner before retrying")
                try:
                    result = collection.upsert([self.z.Doc(id=key, vectors={"embedding": list(vector)})
                                                for key, vector in rows])
                    if not all(item.ok() for item in result):
                        raise RuntimeError("Zvec rejected an embedding")
                    collection.flush()
                except BaseException:
                    self.failed = True
                    raise
            rollback = self.state.one("SELECT value FROM meta WHERE key='vector_rollback_generation'")
            if rollback:
                self.state.run("DELETE FROM meta WHERE key='vector_rollback_generation'")
        if rollback and retire:
            self._remove_old()

    def storage(self):
        """Explicit on-demand inventory; health/search use bounded meta instead."""
        current, protected = self.generation, self._protected()
        rollback = self.state.one("SELECT value FROM meta WHERE key='vector_rollback_generation'")
        generations = []
        for folder in sorted(self.root.iterdir()):
            self._path(folder.name)
            if not folder.is_dir():
                raise RuntimeError("Unexpected Mantis vector generation")
            sizes = []
            for path in folder.rglob("*"):
                try:
                    if path.is_file():
                        sizes.append(path.stat().st_size)
                except FileNotFoundError:
                    pass  # A concurrent successful retirement is not corruption.
            role = ("current" if folder.name == current else "rollback" if rollback and folder.name == rollback["value"]
                    else "retained_build" if folder.name in protected else "unpublished")
            generations.append({"generation": folder.name, "role": role, "bytes": sum(sizes), "files": len(sizes)})
        active = next(g for g in generations if g["generation"] == current)
        return {"generation": current, "files": active["files"], "bytes": active["bytes"],
                "free_bytes": shutil.disk_usage(self.root).free,
                "total_bytes": sum(g["bytes"] for g in generations), "generations": generations,
                "write_failed": self.failed, "restart_required": self.failed,
                "maintenance": self.state.maintenance_status()}

    def _snapshot(self):
        # Full ready inventory is read on an independent connection, outside
        # State.lock. The partial covering index avoids a full text-table scan:
        # DELETE-journal readers still block audit commit at the SQLite layer.
        # It ends BEFORE any native operation or pointer writer.
        with SearchReader(self.state) as reader:
            reader.begin_snapshot()
            revision = reader.revision()
            pointer = reader.one("SELECT value FROM meta WHERE key='vector_generation'")["value"]
            ids = [row["vector_id"] for row in reader.all(
                "SELECT vector_id FROM fragments INDEXED BY fragments_ready_vector "
                "WHERE vector_id<>'' AND vector_version=version")]
            deletes = {row["id"] for row in reader.all("SELECT id FROM vector_deletes")}
            tombstones = reader.all("SELECT issue_id,created FROM tombstones WHERE cleanup=1")
        if len(ids) != len(set(ids)):
            raise RuntimeError("Duplicate current vector IDs; inspect Mantis state before compaction")
        return revision, pointer, ids, deletes, tombstones

    def _admit(self, count, generation=None):
        # FP32 payload plus complete Flat/HNSW/optimization/journal copies.
        # Full-corpus qualification MUST bind this bound to measured peak;
        # already allocated generations/failed builds count via actual free.
        candidate_peak = max(1 << 30, count * self.dimension * 4 * 4 + (1 << 30))
        if generation:
            candidate_peak = max(candidate_peak, self.state.maintenance_status().get("candidate_peak_bytes", 0))
        allocated = 0
        if generation:
            allocated = sum(p.stat().st_size for p in self._path(generation).rglob("*") if p.is_file())
        required = max(0, candidate_peak - allocated) + MAINTENANCE_RESERVE
        free = shutil.disk_usage(self.root).free
        self.state.maintenance_update(free_bytes=free, required_bytes=required, candidate_peak_bytes=candidate_peak)
        if free < required:
            raise MaintenanceDeferred("Not enough free space for a full Mantis Flat/HNSW generation and reserve; free="
                                      + str(free) + " required=" + str(required))

    def _copy(self, collection, keys, batch, generation):
        with self._lease() as source:
            for start in range(0, len(keys), batch):
                if self.cancel.is_set():
                    raise MaintenanceDeferred("Mantis maintenance is stopping; preserve the candidate and its original debt")
                if start % (batch * 16) == 0:
                    self._admit(len(keys), generation)
                selected = keys[start:start + batch]
                with self._operation(source) as serving:
                    docs = serving.fetch(selected)
                if len(docs) != len(selected):
                    # A revoke can remove SQL rows but serving never erases
                    # payload in place. Missing ready payload is a real failure.
                    raise RuntimeError("A current Mantis vector is missing; keep the old generation")
                result = collection.upsert(list(docs.values()))
                if not all(item.ok() for item in result):
                    raise RuntimeError("Zvec rejected a copied Mantis vector")
                collection.flush()

    def _verified(self, collection, keys, batch):
        for start in range(0, len(keys), batch):
            selected = keys[start:start + batch]
            if len(collection.fetch(selected, include_vector=False)) != len(selected):
                raise RuntimeError("Copied Mantis vector generation failed reopen verification")

    def _complete_debt(self, deletes, tombstones):
        with self.state.transaction():
            deletes = list(deletes)
            for start in range(0, len(deletes), 400):
                selected = deletes[start:start + 400]
                self.state.run("DELETE FROM vector_deletes WHERE id IN (" + ",".join("?" for _ in selected) + ")", selected)
            if not self.state.one("SELECT 1 FROM vector_deletes LIMIT 1"):
                for row in tombstones:
                    self.state.run("UPDATE tombstones SET cleanup=0 WHERE issue_id=? AND created=?", (row["issue_id"], row["created"]))
            self.state.maintenance_completed()

    def compact(self, clear_deletions=False, batch=512):
        """One private, fully verified generation; short CAS, then safe retirement."""
        if not self.maintenance_lock.acquire(blocking=False):
            raise MaintenanceDeferred("Mantis maintenance is already in progress; observe the same generation")
        new = None
        published = False
        commit_attempted = False
        generation = None
        try:
            revision, pointer, ids, deletes, tombstones = self._snapshot()
            if deletes or tombstones:
                self.state.maintenance_pending()
            self._admit(len(ids))
            generation = uuid.uuid4().hex
            build_key = "vector_build_" + generation
            with self.retirement:
                self.state.run("INSERT INTO meta VALUES(?,?)", (build_key, "unpublished"))
                self.state.maintenance_update(phase="building", candidate=generation, source_generation=pointer,
                                              captured_revision=revision, copied=0)
                new = self._create(self._path(generation), flat=True)
            self._copy(new, ids, batch, generation)
            self.state.maintenance_update(phase="indexing", copied=len(ids))
            self._admit(len(ids), generation)
            new.optimize()
            new.create_index("embedding", self.z.HnswIndexParam(metric_type=self.z.MetricType.IP,
                m=16, ef_construction=100, quantize_type=self.z.QuantizeType.INT8))
            new.close()
            new = self.z.open(str(self._path(generation)))
            self.state.maintenance_update(phase="verifying")
            if not self._hnsw(new):
                raise RuntimeError("Compacted Mantis generation is not HNSW")
            self._verified(new, ids, batch)
            copied = set(ids)
            # New SQL-ready rows are paid, durable payload in serving. Reuse
            # them, never call a provider, never hold SQL through catch-up I/O.
            for attempt in range(3):
                self.state.maintenance_update(phase="catching_up", catchup_attempt=attempt + 1)
                revision, observed, current, _, _ = self._snapshot()
                if observed != pointer:
                    raise MaintenanceDeferred("Mantis generation moved; preserve candidate and retry current authority")
                missing = list(set(current) - copied)
                self._admit(len(current), generation)
                self._copy(new, missing, batch, generation)
                self._verified(new, missing, batch)
                copied.update(missing)
                self.state.maintenance_update(phase="publishing")
                # No scans, native calls, lease drain or file deletion inside
                # this boundary. Paid flush/reconciliation uses the SAME gate
                # through its SQL-ready commit, including orphan replay.
                with self.retirement, self.publication:
                    if self.cancel.is_set():
                        raise MaintenanceDeferred("Mantis maintenance cancelled before publication; serving remains active")
                    with self.state.transaction(), self.lock:
                        if self.state.revision() != revision:
                            continue
                        if self.current.name != pointer or self.state.one(
                                "SELECT value FROM meta WHERE key='vector_generation'")["value"] != pointer:
                            raise MaintenanceDeferred("Mantis pointer changed before publication")
                        commit_attempted = True
                        self.state.run("INSERT OR REPLACE INTO meta VALUES('vector_generation',?)", (generation,))
                        self.state.run("DELETE FROM meta WHERE key='vector_rollback_generation'")
                        self.state.run("DELETE FROM meta WHERE key=?", (build_key,))
                        # The fully verified ready inventory passed revision/pointer
                        # CAS in this same publication transaction. Older private
                        # copies contain no authoritative payload absent from it.
                        # Drop only unpublished build pins; reader leases and old
                        # object deletion remain with the existing retirement owner.
                        self.state.run("DELETE FROM meta WHERE key GLOB 'vector_build_*' "
                                       "AND value='unpublished'")
                    # Handle assignment has no fallible native operations.
                    with self.lock:
                        self.current = Generation(generation, new)
                        self.handles[generation] = self.current
                        published = True
                break
            else:
                raise MaintenanceDeferred("Mantis sources kept moving during bounded catch-up; serving remains active")
            self.state.maintenance_update(phase="retiring", published=generation)
            retired = self._remove_old()
            if retired and clear_deletions:
                # Only captured IDs NOT copied into this candidate are paid
                # off. A mid-copy revoke stays debt until another full batch.
                self._complete_debt(deletes - copied, tombstones)
            if retired:
                self.state.maintenance_completed()
            self.state.maintenance_update(phase=("retiring" if not retired else
                "pending" if self.state.maintenance_status()["oldest_at"] is not None else "idle"))
            return {"vectors": len(current), **self.storage()}
        except BaseException as exc:
            # If commit succeeded but a later boundary failed, the durable
            # pointer wins. Never close its collection as a failed candidate.
            authority_known = False
            try:
                if generation:
                    durable = self.state.one("SELECT value FROM meta WHERE key='vector_generation'")["value"]
                    with self.lock:
                        if durable == generation:
                            if self.current.name != generation:
                                self.current = Generation(generation, new)
                                self.handles[generation] = self.current
                            published = True
                        elif durable != self.current.name:
                            raise RuntimeError("Mantis publication authority moved unexpectedly; preserve both handles")
                    authority_known = True
                self.state.maintenance_update(phase="deferred" if isinstance(exc, MaintenanceDeferred) else "failed",
                                              reason=str(exc)[:240], candidate=generation)
            except Exception:
                # SQLite IO/FULL diagnostics cannot replace the original error.
                # If publication is uncertain, preserve BOTH native handles.
                # A failed diagnostic WRITE is not an unreadable pointer. An
                # actual SQLITE_FULL can roll back publication while the old
                # authority remains perfectly readable and safe to serve.
                if commit_attempted and not authority_known and new is not None:
                    self.uncertain.append(new)
                    new = None
                if commit_attempted and not authority_known:
                    self.failed = True
            if not published and new is not None:
                try:
                    new.close()
                except Exception:
                    pass  # Original exception and durable failed marker win.
            raise
        finally:
            self.maintenance_lock.release()

    def query(self, vector, limit=200, allowed_ids=None, *, deadline=None, with_epoch=False):
        with self._lease() as handle, self._operation(handle, deadline) as collection:
            if allowed_ids is not None:
                scores, keys = [], list(allowed_ids)
                for begin in range(0, len(keys), 400):
                    docs = collection.fetch(keys[begin:begin + 400])
                    scores.extend((sum(a*b for a,b in zip(vector, doc.vector('embedding'))), doc.id)
                                  for doc in docs.values())
                result = [key for _, key in sorted(scores, reverse=True)[:limit]]
            elif not self._hnsw(collection):
                result = [doc.id for doc in collection.query(self.z.Query(field_name="embedding", vector=vector), topk=limit)]
            else:
                hits = collection.query(self.z.Query(field_name="embedding", vector=vector,
                    param=self.z.HnswQueryParam(ef=HNSW_EF)), topk=max(limit, HNSW_CANDIDATES))
                docs = collection.fetch([doc.id for doc in hits])
                if len(docs) != len(hits):
                    raise RuntimeError("HNSW candidate vanished during exact reranking")
                result = [key for _, key in sorted(((sum(a*b for a,b in zip(vector,
                    docs[doc.id].vector("embedding"))), doc.id) for doc in hits), reverse=True)[:limit]]
            return (handle.name, result) if with_epoch else result

    def existing(self, keys):
        with self._lease() as handle, self._operation(handle) as collection:
            if self.failed:
                raise RuntimeError("Zvec write failed; restart the Mantis owner before inspecting durability")
            return set(collection.fetch(keys, include_vector=False)) if keys else set()

    def purge(self):
        revision, pointer, _, deletes, tombstones = self._snapshot()
        if not deletes and not tombstones:
            if self._remove_old():
                self.state.maintenance_completed()
            else:
                self.state.maintenance_update(phase="retiring")
            return
        self.state.maintenance_pending()
        # A revoked paid spool may never have reached native storage. Prove
        # absence AND retire eligible old roots before paying off that debt.
        present = set()
        selected = list(deletes)
        for start in range(0, len(selected), 512):
            present.update(self.existing(selected[start:start + 512]))
        if not present:
            self.state.run("DELETE FROM meta WHERE key='vector_rollback_generation'")
            retired = self._remove_old()
            with self.publication, self.state.lock:
                if retired and self.state.revision() == revision and self.generation == pointer:
                    self._complete_debt(deletes, tombstones)
                    return
        self.compact(clear_deletions=True)

    def close(self):
        with self.publication, self.condition:
            if self.maintenance_lock.locked():
                raise RuntimeError("Mantis maintenance is still stopping; keep its state owner open")
            if self.uncertain:
                raise RuntimeError("Mantis publication authority is unreadable; preserve both native handles and restart the same owner after storage recovery")
            self.closing = True
            if not self.condition.wait_for(lambda: not any(h.readers for h in self.handles.values()), timeout=5):
                self.closing = False
                raise RuntimeError("Mantis native readers are still stopping; keep their collections and state owner open")
            handles = list(self.handles.values())
            self.handles.clear()
        for handle in handles:
            handle.collection.close()
