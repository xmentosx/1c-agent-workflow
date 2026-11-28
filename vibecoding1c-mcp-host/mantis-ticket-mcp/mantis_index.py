"""Incremental sync, hybrid search and recoverable vector projection."""
from __future__ import annotations

import base64
import hashlib
import http.client
import json
import logging
import math
import os
import random
import re
import sqlite3
import shutil
import subprocess
import sys
import threading
import time
import uuid
from array import array
from collections import OrderedDict, deque
from concurrent.futures import FIRST_COMPLETED, Future, ThreadPoolExecutor, TimeoutError as FutureTimeoutError, wait
from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from pathlib import Path
from queue import Empty, Full, LifoQueue
from urllib.parse import urlsplit
from urllib.request import getproxies, proxy_bypass

from mantis_api import Api, ApiError
from mantis_state import PROFILE, SearchReader, State, digest, encode, object_id, timestamp, is_link, file_descriptors
from mantis_extract import MAX_INPUT


QUERY_EMBEDDING_CACHE_SIZE = 256
QUERY_EMBEDDING_TIMEOUT_SECONDS = 40
EMBEDDING_CONNECTION_IDLE_SECONDS = 60
QUERY_SEMANTIC_BUDGET_SECONDS = 50
QUERY_EMBEDDING_WAIT_SECONDS = 65
SEARCH_CANDIDATE_LIMIT = 10000
SEARCH_CURSOR_TTL_SECONDS = 900
SEARCH_CURSOR_CAPACITY = 128
TEXT_CACHE_ENTRIES = 32
TEXT_CACHE_BYTES = 16 << 20
CARD_CACHE_ENTRIES = 2048
CARD_CACHE_BYTES = 4 << 20
EMBEDDING_DISK_BATCH = 512
EMBEDDING_FLUSH_MAX_AGE = 60
EMBEDDING_WORKERS = 4
EMBEDDING_REQUEST_BATCH = 32
MAX_EMBEDDING_RESPONSE_BYTES = 16 << 20
HNSW_CANDIDATES = 500
HNSW_EF = 1000


class EmbeddingError(RuntimeError):
    """A safe provider failure category; the reservation remains conservative."""

    def __init__(self, category, status=0, retry_after=0):
        self.category, self.status, self.retry_after = category, status, retry_after
        super().__init__(f"Embedding {category}" + (f" (HTTP {status})" if status else ""))


class Vectors:
    def __init__(self, state: State, dimension=4096, rebuild=False):
        import zvec
        self.z = zvec
        self.state = state
        self.dimension = dimension
        self.lock = threading.RLock()
        self.failed = False
        self.root = state.root / "vectors"
        self.root.mkdir(exist_ok=True)
        row = state.one("SELECT value FROM meta WHERE key='vector_generation'")
        self.generation = row["value"] if row and not rebuild else uuid.uuid4().hex
        if not re.fullmatch(r"[a-f0-9]{32}", self.generation) or is_link(self.root):
            raise RuntimeError("Invalid owned vector generation; inspect the Mantis volume")
        path = self.root / self.generation
        if is_link(path):
            raise RuntimeError("Unexpected link in Mantis vector generation")
        if row and not rebuild and not path.exists():
            raise RuntimeError("Vector generation is missing; index_control(rebuild_vectors) explicitly rebuilds it within the embedding budget, keeping journal and revocations")
        self.collection = zvec.open(str(path)) if path.exists() else self._create(path)
        with state.transaction():
            state.run("INSERT OR REPLACE INTO meta VALUES('vector_generation',?)", (self.generation,))
            if rebuild:
                state.run("UPDATE fragments SET vector_version='',vector_id=''")
                state.changed(source=False)
        self._remove_old()

    def _create(self, path, flat=False):
        index = (self.z.FlatIndexParam(metric_type=self.z.MetricType.IP) if flat else
                 self.z.HnswIndexParam(metric_type=self.z.MetricType.IP, m=16,
                    ef_construction=100, quantize_type=self.z.QuantizeType.INT8))
        return self.z.create_and_open(str(path), self.z.CollectionSchema(name="mantis",
            vectors=self.z.VectorSchema("embedding", self.z.DataType.VECTOR_FP32, self.dimension,
                index_param=index)))

    def _hnsw(self, collection=None):
        collection = collection or self.collection
        return isinstance(collection.schema.vectors[0].index_param, self.z.HnswIndexParam)

    def _remove_old(self):
        row = self.state.one("SELECT value FROM meta WHERE key='vector_rollback_generation'")
        retained = row["value"] if row else None
        if retained and not re.fullmatch(r"[a-f0-9]{32}", retained):
            raise RuntimeError("Invalid Mantis rollback generation")
        for path in self.root.iterdir():
            if path.name not in (self.generation, retained):
                if is_link(path) or not re.fullmatch(r"[a-f0-9]{32}", path.name):
                    raise RuntimeError("Unexpected Mantis vector generation; inspect the owned volume")
                shutil.rmtree(path)

    def upsert_batch(self, rows):
        """Publish one durable Zvec segment for a bounded group of vectors."""
        for _, vector in rows:
            if len(vector) != self.dimension or not all(math.isfinite(v) for v in vector):
                raise ValueError("Embedding dimension or finite-value check failed")
        if not rows:
            return
        with self.lock:
            if self.failed:
                raise RuntimeError("Zvec write failed; restart the Mantis owner before retrying")
            try:
                result = self.collection.upsert([self.z.Doc(id=key, vectors={"embedding": list(vector)})
                                                 for key, vector in rows])
                if not all(item.ok() for item in result):
                    raise RuntimeError("Zvec rejected an embedding")
                self.collection.flush()
            except BaseException:
                self.failed = True
                raise
        # A successful write makes the frozen Flat generation stale. Retire it
        # with the established state -> vectors lock order before another write.
        with self.state.lock, self.lock:
            if self.state.one("SELECT value FROM meta WHERE key='vector_rollback_generation'"):
                with self.state.transaction():
                    self.state.run("DELETE FROM meta WHERE key='vector_rollback_generation'")
                self._remove_old()

    def storage(self):
        """On-demand disk diagnostic; never scan files in a search call."""
        path = self.root / self.generation
        files = (p for p in path.rglob("*") if p.is_file())
        count = bytes_used = 0
        for file in files:
            count += 1
            bytes_used += file.stat().st_size
        return {"generation": self.generation, "files": count, "bytes": bytes_used,
                "free_bytes": shutil.disk_usage(self.root).free}

    def compact(self, clear_deletions=False, batch=512):
        """Copy current vectors into a compact generation without buying embeddings."""
        with self.state.lock, self.lock:
            ids = [row["vector_id"] for row in self.state.all(
                "SELECT vector_id FROM fragments WHERE vector_id<>'' AND vector_version=version")]
            if len(ids) != len(set(ids)):
                raise RuntimeError("Duplicate current vector IDs; inspect Mantis state before compaction")
            if shutil.disk_usage(self.root).free < max(1 << 30, len(ids) * self.dimension * 4 * 2):
                raise RuntimeError("Not enough free space for a second Mantis vector generation")
            generation = uuid.uuid4().hex
            # Bulk copy uses Flat and one HNSW construction, avoiding hundreds
            # of incremental graph segments during a full revocation rebuild.
            new = self._create(self.root / generation, flat=True)
            published = False
            try:
                for start in range(0, len(ids), batch):
                    keys = ids[start:start + batch]
                    docs = self.collection.fetch(keys)
                    if len(docs) != len(keys):
                        raise RuntimeError("A current Mantis vector is missing; keep the old generation")
                    result = new.upsert(list(docs.values()))
                    if not all(item.ok() for item in result):
                        raise RuntimeError("Zvec rejected a copied Mantis vector")
                    new.flush()
                new.optimize()
                new.create_index("embedding", self.z.HnswIndexParam(
                    metric_type=self.z.MetricType.IP, m=16, ef_construction=100,
                    quantize_type=self.z.QuantizeType.INT8))
                new.close()
                new = self.z.open(str(self.root / generation))
                if not self._hnsw(new):
                    raise RuntimeError("Compacted Mantis generation is not HNSW")
                for start in range(0, len(ids), batch):
                    keys = ids[start:start + batch]
                    if len(new.fetch(keys, include_vector=False)) != len(keys):
                        raise RuntimeError("Copied Mantis vector generation failed reopen verification")
                with self.state.transaction():
                    self.state.run("INSERT OR REPLACE INTO meta VALUES('vector_generation',?)", (generation,))
                    self.state.run("DELETE FROM meta WHERE key='vector_rollback_generation'")
                published = True
                old = self.collection
                self.collection, self.generation = new, generation
                old.close()
                self._remove_old()
                if clear_deletions:
                    self.state.cleanup_files()
                    self.state.run("DELETE FROM vector_deletes")
                    self.state.run("UPDATE tombstones SET cleanup=0")
                return {"vectors": len(ids), **self.storage()}
            except BaseException:
                if not published:
                    new.close()
                raise

    def query(self, vector, limit=200, allowed_ids=None):
        with self.lock:
            if allowed_ids is not None:
                # SQLite selects this scope before its candidate cap. A global ANN
                # window must not hide a small project's vectors behind foreign data.
                scores = []
                keys = list(allowed_ids)
                for begin in range(0, len(keys), 400):
                    docs = self.collection.fetch(keys[begin:begin + 400])
                    values = docs.values() if hasattr(docs, 'values') else docs
                    scores.extend((sum(a*b for a,b in zip(vector, doc.vector('embedding'))), doc.id)
                                  for doc in values)
                return [key for _, key in sorted(scores, reverse=True)[:limit]]
            if not self._hnsw():
                return [doc.id for doc in self.collection.query(
                    self.z.Query(field_name="embedding", vector=vector), topk=limit)]
            # INT8 ANN keeps lookup fast; exact FP32 reranking preserves the
            # existing hybrid search's score order and broad candidate window.
            hits = self.collection.query(self.z.Query(field_name="embedding", vector=vector,
                param=self.z.HnswQueryParam(ef=HNSW_EF)), topk=max(limit, HNSW_CANDIDATES))
            docs = self.collection.fetch([doc.id for doc in hits])
            if len(docs) != len(hits):
                raise RuntimeError("HNSW candidate vanished during exact reranking")
            return [key for _, key in sorted(
                ((sum(a * b for a, b in zip(vector, docs[doc.id].vector("embedding"))), doc.id)
                 for doc in hits), reverse=True)[:limit]]

    def existing(self, keys):
        with self.lock:
            if self.failed:
                raise RuntimeError("Zvec write failed; restart the Mantis owner before inspecting durability")
            return set(self.collection.fetch(keys, include_vector=False)) if keys else set()

    def purge(self):
        """Copy only current vectors, then physically retire old owned generations.

        SQLite is locked through the swap so a concurrent revoke cannot publish
        a copied stale generation. No embeddings are purchased for this rebuild.
        """
        with self.state.lock, self.lock:
            pending = self.state.all("SELECT id FROM vector_deletes")
            tombstone = self.state.one("SELECT issue_id FROM tombstones WHERE cleanup=1 LIMIT 1")
            if not pending and not tombstone:
                self._remove_old()
                return
            # A frozen rollback copy may contain a newly revoked vector even
            # when that ID is already absent from the active HNSW generation.
            self.state.run("DELETE FROM meta WHERE key='vector_rollback_generation'")
            # A revoked spool row may never have reached Zvec. After a crash
            # its deterministic ID still has to be checked before retiring
            # the delete intent, but absent IDs need no full generation copy.
            if not any(self.collection.fetch([row["id"] for row in pending[start:start + 512]],
                                             include_vector=False)
                       for start in range(0, len(pending), 512)):
                self.state.run("DELETE FROM vector_deletes")
                self.state.run("UPDATE tombstones SET cleanup=0 WHERE cleanup=1")
                self._remove_old()
                return
            self.compact(clear_deletions=True)

    def close(self):
        self.collection.close()


class Embeddings:
    def __init__(self, state, key, cap=5.0, max_price=0.04, timeout=120, connect_timeout=5,
                 retries=2, connection_factory=None):
        if (not math.isfinite(cap) or cap < 0 or not math.isfinite(max_price) or max_price <= 0 or
                not math.isfinite(timeout) or timeout <= 0 or not math.isfinite(connect_timeout) or
                connect_timeout <= 0 or retries < 0 or retries > 5):
            raise ValueError("Invalid embedding budget, price, timeout or retry count")
        self.state, self.key, self.cap, self.max_price = state, key, cap, max_price
        self.timeout, self.connect_timeout, self.retries = timeout, connect_timeout, retries
        self.connection_factory = connection_factory or self._new_connection
        self.connections = LifoQueue(maxsize=16)
        self.request_lock = threading.Lock()
        self.request_events = deque(maxlen=2048)
        self.last_failure = None

    def close(self):
        while True:
            try:
                self.connections.get_nowait()[1].close()
            except Empty:
                return

    def _new_connection(self):
        host = "openrouter.ai"
        proxy = getproxies().get("https")
        if proxy and not proxy_bypass(host):
            parsed = urlsplit(proxy if "://" in proxy else "http://" + proxy)
            if parsed.scheme not in {"http", "https"} or not parsed.hostname:
                raise OSError("Unsupported HTTPS proxy configuration")
            connection = http.client.HTTPSConnection(parsed.hostname,
                                                     parsed.port or (443 if parsed.scheme == "https" else 80),
                                                     timeout=self.connect_timeout)
            tunnel_headers = {}
            if parsed.username is not None:
                credentials = f"{parsed.username}:{parsed.password or ''}".encode("utf-8")
                tunnel_headers["Proxy-Authorization"] = "Basic " + base64.b64encode(credentials).decode("ascii")
            connection.set_tunnel(host, 443, headers=tunnel_headers)
            return connection
        return http.client.HTTPSConnection(host, timeout=self.connect_timeout)

    def _borrow_connection(self, fresh=False):
        if not fresh:
            while True:
                try:
                    released, connection = self.connections.get_nowait()
                except Empty:
                    break
                if time.monotonic() - released < EMBEDDING_CONNECTION_IDLE_SECONDS:
                    return connection
                connection.close()
        return self.connection_factory()

    def _release_connection(self, connection):
        try:
            self.connections.put_nowait((time.monotonic(), connection))
        except Full:
            connection.close()

    @staticmethod
    def _retry_after(value):
        if not value:
            return 0
        try:
            seconds = float(value)
            return max(0, seconds) if math.isfinite(seconds) else 0
        except (TypeError, ValueError):
            try:
                return max(0, (parsedate_to_datetime(value) - datetime.now(timezone.utc)).total_seconds())
            except (TypeError, ValueError, OverflowError):
                return 0

    @staticmethod
    def _category(status):
        return {401: "authentication", 402: "payment", 403: "permission", 408: "timeout",
                429: "rate_limited"}.get(
            status, "provider_unavailable" if status >= 500 else "provider_rejected")

    @staticmethod
    def _network_cause(exc):
        current, seen = exc, set()
        for _ in range(8):
            cause = getattr(current, "__cause__", None)
            if cause is None or id(cause) in seen:
                break
            seen.add(id(cause))
            current = cause
        errno = current.errno if isinstance(current, OSError) and isinstance(current.errno, int) else None
        return type(current).__name__, errno

    def _record(self, started, request_bytes, response_bytes, attempt, category, status=0,
                error_type="", cause_type="", os_errno=None, phase="", reused=False):
        event = {"at": self.state.clock(), "seconds": round(time.monotonic() - started, 3),
                 "request_bytes": request_bytes, "response_bytes": response_bytes,
                 "attempt": attempt, "category": category, "http_status": status,
                 "error_type": error_type, "cause_type": cause_type, "os_errno": os_errno,
                 "phase": phase, "connection_reused": reused}
        with self.request_lock:
            self.request_events.append(event)
            if category != "ok":
                self.last_failure = dict(event)

    def diagnostics(self):
        with self.request_lock:
            cutoff = self.state.clock() - 300
            while self.request_events and self.request_events[0]["at"] < cutoff:
                self.request_events.popleft()
            events = list(self.request_events)
            last_failure = dict(self.last_failure) if self.last_failure else None
        durations = sorted(item["seconds"] for item in events)
        sizes = sorted(item["request_bytes"] for item in events)
        failures = {}
        for item in events:
            if item["category"] != "ok":
                failures[item["category"]] = failures.get(item["category"], 0) + 1
        def percentile(values, fraction):
            return values[int((len(values) - 1) * fraction)] if values else None
        return {"attempts_5m": len(events), "successes_5m": len(events) - sum(failures.values()),
                "failures_5m": failures, "request_bytes_p50": percentile(sizes, 0.5),
                "request_bytes_p95": percentile(sizes, 0.95),
                "seconds_p50": percentile(durations, 0.5), "seconds_p95": percentile(durations, 0.95),
                "last_attempt": dict(events[-1]) if events else None, "last_failure": last_failure}

    def embed(self, texts, *, timeout=None, retries=None, total_timeout=None):
        if not self.key:
            raise EmbeddingError("not_configured")
        request_timeout = self.timeout if timeout is None else timeout
        request_retries = self.retries if retries is None else retries
        if (not math.isfinite(request_timeout) or request_timeout <= 0 or
                not isinstance(request_retries, int) or request_retries < 0 or request_retries > 5 or
                (total_timeout is not None and (not math.isfinite(total_timeout) or total_timeout <= 0))):
            raise ValueError("Invalid embedding request timeout or retry count")
        deadline = time.monotonic() + total_timeout if total_timeout is not None else None
        def remaining(maximum):
            value = min(maximum, deadline - time.monotonic()) if deadline is not None else maximum
            if value <= 0:
                raise EmbeddingError("timeout")
            return value
        # UTF-8 byte count is a conservative input-token bound for this tokenizer.
        reserve = (sum(len(text.encode("utf-8")) + 32 for text in texts)) * self.max_price / 1_000_000
        body = {"model": "qwen/qwen3-embedding-8b", "input": texts, "dimensions": 4096,
                "encoding_format": "float", "provider": {"sort": "latency", "max_price": {"prompt": self.max_price}}}
        request_bytes = encode(body).encode("utf-8")
        headers = {"Authorization": "Bearer " + self.key, "Content-Type": "application/json"}
        for attempt in range(1, request_retries + 2):
            remaining(request_timeout)
            # Every network attempt may be billed even when its response is lost.
            try:
                charge = self.state.reserve(reserve, self.cap)
            except RuntimeError as exc:
                raise EmbeddingError("budget") from exc
            started, response_bytes, status = time.monotonic(), 0, 0
            connection = None
            phase, reused = "connect", False
            try:
                connection = self._borrow_connection(fresh=attempt > 1)
                reused = connection.sock is not None
                if connection.sock is None:
                    connection.timeout = remaining(self.connect_timeout)
                    connection.connect()
                phase = "send"
                connection.sock.settimeout(remaining(min(30, request_timeout)))
                connection.request("POST", "/api/v1/embeddings", body=request_bytes, headers=headers)
                phase = "headers"
                connection.sock.settimeout(remaining(request_timeout))
                response = connection.getresponse()
                status = response.status
                if status >= 400:
                    retry_after = self._retry_after(response.getheader("Retry-After"))
                    raise EmbeddingError(self._category(status), status, retry_after)
                phase = "body"
                connection.sock.settimeout(remaining(request_timeout))
                payload = response.read(MAX_EMBEDDING_RESPONSE_BYTES + 1)
                response_bytes = len(payload)
                if response_bytes > MAX_EMBEDDING_RESPONSE_BYTES:
                    raise ValueError("Embedding response exceeds its size limit")
                if response.will_close:
                    connection.close()
                else:
                    self._release_connection(connection)
                connection = None
                phase = "validate"
                data = json.loads(payload)
                rows = sorted(data["data"], key=lambda row: row["index"])
                if [row["index"] for row in rows] != list(range(len(texts))):
                    raise ValueError("Incomplete embeddings response")
                vectors = [row["embedding"] for row in rows]
                if any(len(vector) != 4096 or not all(math.isfinite(x) for x in vector) for vector in vectors):
                    raise ValueError("Invalid embedding vector")
                cost = data.get("usage", {}).get("cost")
                if cost is not None and (not math.isfinite(float(cost)) or float(cost) < 0):
                    raise ValueError("Invalid provider cost")
                if cost is not None:
                    self.state.settle(charge, float(cost))
                self._record(started, len(request_bytes), response_bytes, attempt, "ok", status,
                             phase=phase, reused=reused)
                return vectors
            except (OSError, http.client.HTTPException) as exc:
                error = EmbeddingError("timeout" if isinstance(exc, TimeoutError) else "network")
                cause_type, os_errno = self._network_cause(exc)
                self._record(started, len(request_bytes), response_bytes, attempt, error.category,
                             status, type(exc).__name__, cause_type, os_errno, phase, reused)
            except EmbeddingError as exc:
                error = exc
                self._record(started, len(request_bytes), response_bytes, attempt, error.category,
                             status, "HTTP" if status else "", phase=phase, reused=reused)
            except (KeyError, TypeError, ValueError, IndexError) as exc:
                error = EmbeddingError("invalid_response")
                self._record(started, len(request_bytes), response_bytes, attempt, error.category,
                             status, type(exc).__name__, phase=phase, reused=reused)
            finally:
                if connection is not None:
                    connection.close()
            if attempt > request_retries or error.category not in {"timeout", "network", "rate_limited", "provider_unavailable"}:
                raise error
            # Respect long Retry-After by returning control to the index scheduler.
            if error.retry_after > 60:
                raise error
            delay = max(error.retry_after, 0 if total_timeout is not None and error.category == "network"
                        else min(8, 2 ** (attempt - 1)) + random.random() * 0.25)
            if deadline is not None and delay >= deadline - time.monotonic():
                raise error
            if delay:
                time.sleep(delay)
        raise RuntimeError("Unreachable embedding retry state")


class SearchCache:
    """Bounded process-local derived data; callers own snapshot/version keys."""

    def __init__(self, entries, byte_limit, entry_limit):
        self.entries, self.byte_limit, self.entry_limit = entries, byte_limit, entry_limit
        self.values = OrderedDict()
        self.bytes = 0
        self.lock = threading.Lock()

    @staticmethod
    def size(value):
        return sys.getsizeof(value) + (sum(SearchCache.size(item) for item in value)
                                     if isinstance(value, tuple) else 0)

    def get(self, key):
        with self.lock:
            item = self.values.get(key)
            if item is None:
                return None
            self.values.move_to_end(key)
            return item[0]

    def put(self, key, value):
        # Include conservative per-entry bookkeeping as well as Python strings,
        # tuples and keys. Oversize cards/candidate sets remain fully searchable.
        size = self.size(key) + self.size(value) + 256
        if size > min(self.entry_limit, self.byte_limit):
            return
        with self.lock:
            previous = self.values.pop(key, None)
            if previous is not None:
                self.bytes -= previous[1]
            self.values[key] = (value, size)
            self.bytes += size
            while len(self.values) > self.entries or self.bytes > self.byte_limit:
                self.bytes -= self.values.popitem(last=False)[1][1]


class Index:
    def __init__(self, state, api, vectors=None, embeddings=None, interval=30, overlap=300, sync_projects=()):
        self.state, self.api, self.vectors, self.embeddings = state, api, vectors, embeddings
        self.interval, self.overlap = max(1, interval), max(1, overlap)
        self.sync_projects = {int(project) for project in sync_projects}
        self.stop = threading.Event()
        self.paused = threading.Event()
        if state.one("SELECT value FROM meta WHERE key='index_paused'")["value"] == "1":
            self.paused.set()
        self.worker = None
        self.work_lock = threading.Lock()
        self.search_semantic_slots = threading.BoundedSemaphore(2)
        self.search_cursor_lock = threading.Lock()
        self.search_cursors = OrderedDict()
        self.text_cache = SearchCache(TEXT_CACHE_ENTRIES, TEXT_CACHE_BYTES, 4 << 20)
        self.card_cache = SearchCache(CARD_CACHE_ENTRIES, CARD_CACHE_BYTES, 64 << 10)
        self.embedding_worker = None
        self.embedding_lock = threading.RLock()
        # Serializes a Zvec flush with physical cleanup, without blocking
        # SQLite readers and issue revocation for the duration of disk I/O.
        self.vector_flush_lock = threading.Lock()
        self.embedding_inflight = {}
        self.embedding_claimed = set()
        self.embedding_cooldowns = {}
        self.embedding_busy = False
        self.embedding_workers = max(1, min(8, int(os.environ.get("MANTIS_EMBEDDING_WORKERS", EMBEDDING_WORKERS))))
        self.embedding_batch = max(1, min(64, int(os.environ.get("MANTIS_EMBEDDING_BATCH_SIZE", EMBEDDING_REQUEST_BATCH))))
        self.embedding_events = deque()
        self.embedding_ready_events = deque()
        self.embedding_dispatches = 0
        self.embedding_last_seconds = None
        self.embedding_stage = "idle"
        self.attachment_worker = None
        self.attachment_work_lock = threading.Lock()
        self.attachment_enabled = os.environ.get("MANTIS_ATTACHMENT_EXTRACT_ENABLED", "false").lower() in {"true", "1", "yes"}
        self.attachment_stage = "disabled" if not self.attachment_enabled else "idle"
        self.attachment_error = ""
        self._initial_progress = {}
        self._query_cache = OrderedDict()
        self._query_pending = {}
        self._query_lock = threading.Lock()
        self._query_hits = self._query_misses = self._query_shared = 0
        self.remote_status = "not_checked"
        self.semantic_status = "not_configured" if not embeddings or not vectors else "pending"
        self.stage = "idle"
        self.embedding_attempts = 0
        self.embedding_retry_at = 0
        self.last_embedding_error = None
        self.cleanup()

    def embedding_diagnostics(self, detail=False):
        with self.embedding_lock:
            self._trim_embedding_events()
            result = {"stage": self.stage, "embedding_stage": self.embedding_stage,
                      "last_error_category": (self.last_embedding_error or {}).get("category"),
                      "last_error_at": (self.last_embedding_error or {}).get("at"),
                      "consecutive_failures": self.embedding_attempts,
                      "next_retry_at": self.embedding_retry_at or None,
                      "workers": self.embedding_workers, "batch_size": self.embedding_batch,
                      "in_flight_batches": len(self.embedding_inflight),
                      "in_flight_fragments": len(self.embedding_claimed),
                      "spooled_5m": sum(count for _, count, ok in self.embedding_events if ok),
                      "ready_5m": sum(count for _, count in self.embedding_ready_events),
                      "failed_batches_5m": sum(1 for _, _, ok in self.embedding_events if not ok),
                      "last_batch_seconds": self.embedding_last_seconds}
            if self.embeddings and hasattr(self.embeddings, "diagnostics"):
                result["provider_requests"] = self.embeddings.diagnostics()
            if detail and self.last_embedding_error:
                result["last_error"] = dict(self.last_embedding_error)
            return result

    def _trim_embedding_events(self):
        cutoff = self.state.clock() - 300
        while self.embedding_events and self.embedding_events[0][0] < cutoff:
            self.embedding_events.popleft()
        while self.embedding_ready_events and self.embedding_ready_events[0][0] < cutoff:
            self.embedding_ready_events.popleft()

    def embedding_active(self):
        with self.embedding_lock:
            return (self.embedding_busy or bool(self.embedding_inflight) or
                    (self.paused.is_set() and self.vectors and not getattr(self.vectors, "failed", False) and
                     bool(self.state.one("SELECT 1 FROM embedding_spool LIMIT 1"))))

    def _embedding_failure(self, exc):
        with self.embedding_lock:
            category = exc.category if isinstance(exc, EmbeddingError) else (
                "vector_storage" if isinstance(exc, (OSError, IOError)) or
                getattr(self.vectors, "failed", False) else "internal")
            self.embedding_attempts += 1
            delay = min(900, 30 * 2 ** min(self.embedding_attempts - 1, 5))
            if category in {"network", "timeout", "provider_unavailable"}:
                # An intermittent provider must not idle a large backfill for
                # many minutes after a burst of connection resets.
                delay = min(delay, 60)
            if isinstance(exc, EmbeddingError) and exc.retry_after:
                delay = max(delay, min(900, exc.retry_after))
            if category in {"authentication", "payment", "permission", "budget", "vector_storage"}:
                delay = max(delay, 3600)
            if category in {"authentication", "payment", "permission", "budget", "vector_storage", "rate_limited"} or self.embedding_attempts >= 2:
                self.embedding_retry_at = max(self.embedding_retry_at, self.state.clock() + delay)
            self.last_embedding_error = {"category": category, "at": self.state.clock(),
                                         "http_status": exc.status if isinstance(exc, EmbeddingError) else None,
                                         "reservation": "unknown_until_reconciled" if isinstance(exc, EmbeddingError)
                                         and category not in {"not_configured", "budget"} else "not_created"}
            self.semantic_status = "error:" + category

    def _embedding_success(self):
        with self.embedding_lock:
            self.embedding_attempts = 0
            self.embedding_retry_at = 0
            self.semantic_status = "partial" if self.state.one(
                "SELECT 1 FROM fragments WHERE version<>vector_version LIMIT 1") else "ready"

    def query_vector(self, query):
        # Cache only the embedding of the exact model input, never result cards,
        # source text or permissions. Pagination/filter changes reuse this input.
        key = (PROFILE, digest(query))
        with self._query_lock:
            if key in self._query_cache:
                self._query_cache.move_to_end(key)
                self._query_hits += 1
                return list(self._query_cache[key]), "hit"
            pending = self._query_pending.get(key)
            owner = pending is None
            if owner:
                pending = Future()
                self._query_pending[key] = pending
                self._query_misses += 1
            else:
                self._query_shared += 1
        if not owner:
            return list(pending.result(timeout=QUERY_EMBEDDING_WAIT_SECONDS)), "shared"
        try:
            # One recovery attempt shares the original interactive time budget.
            # Bulk indexing keeps its independent read/retry configuration.
            vector = array("d", self.embeddings.embed(
                [query], timeout=QUERY_EMBEDDING_TIMEOUT_SECONDS, retries=1,
                total_timeout=QUERY_EMBEDDING_TIMEOUT_SECONDS)[0])
            if not vector:
                raise ValueError("Empty query embedding")
            self._embedding_success()
            with self._query_lock:
                self._query_cache[key] = vector
                while len(self._query_cache) > QUERY_EMBEDDING_CACHE_SIZE:
                    self._query_cache.popitem(last=False)
                self._query_pending.pop(key)
            pending.set_result(vector)
            return list(vector), "miss"
        except BaseException as exc:
            with self._query_lock:
                self._query_pending.pop(key, None)
            pending.set_exception(exc)
            raise

    def query_cache_status(self):
        with self._query_lock:
            return {"storage": "memory", "entries": len(self._query_cache), "limit": QUERY_EMBEDDING_CACHE_SIZE,
                    "pending": len(self._query_pending), "hits": self._query_hits,
                    "misses": self._query_misses, "shared": self._query_shared}

    def cleanup(self, physical=True):
        # Cached files must be removed as soon as access is revoked. Vector
        # compaction can wait for an in-progress flush because SQLite has
        # already excluded the revoked vector from search results.
        try:
            with self.state.lock:
                self.state.cleanup_files()
            if not physical:
                return True
            if not self.vector_flush_lock.acquire(blocking=False):
                return False
            try:
                with self.state.lock:
                    if self.vectors:
                        self.vectors.purge()
                    else:
                        # Keep pending cleanup until the vector backend is available.
                        if not (self.state.root / "vectors").exists():
                            self.state.run("UPDATE tombstones SET cleanup=0")
                    return True
            finally:
                self.vector_flush_lock.release()
        except (RuntimeError, OSError) as exc:
            # SQLite has already excluded revoked sources. A broken vector
            # backend must not prevent independent lexical updates/reads.
            self.semantic_status = "cleanup pending: " + str(exc)[:160]
            return False

    def refresh(self, issue_id, allow_cache=True, *, request_api=None, context_cache=None, physical_cleanup=True):
        observed_at = self.state.clock()
        client = request_api or self.api
        try:
            issue, etag = (client.visible_issue(issue_id, context_cache=context_cache)
                           if context_cache is not None else client.visible_issue(issue_id))
            self.cleanup(physical=physical_cleanup)
            self.state.put_issue(issue, etag, observed_at)
            self.remote_status = "available"
            return issue, etag, False
        except ApiError as exc:
            try:
                absent = client.confirm_absence(issue_id, exc)
            except ApiError:
                absent = False
            if absent:
                self.state.purge_issue(issue_id)
                self.cleanup(physical=physical_cleanup)
                raise
            self.remote_status = "unavailable"
            cached = self.state.one("SELECT * FROM issues WHERE id=?", (issue_id,)) if allow_cache else None
            if cached:
                return json.loads(cached["data"]), cached["etag"], True
            raise

    def catalogs(self):
        projects = self.api.projects()
        current = {int(p["id"]) for p in projects}
        for project in projects:
            pid = int(project["id"])
            old = self.state.one("SELECT status FROM projects WHERE id=?", (pid,))
            if old:
                self.state.run("UPDATE projects SET data=?,status=CASE WHEN status='access_removed' THEN 'initializing' ELSE status END WHERE id=?",
                               (encode(project), pid))
            else:
                self.state.run("INSERT INTO projects(id,data) VALUES(?,?)", (pid, encode(project)))
        missing = [r["id"] for r in self.state.all("SELECT id FROM projects WHERE status<>'access_removed'") if r["id"] not in current]
        if missing:
            self.api.me()
            confirmed = {int(p["id"]) for p in self.api.projects()}
            for pid in missing:
                if pid not in confirmed:
                    self.state.purge_project(pid)
        try:
            tags = self.api.tags()
            previous = self.state.one("SELECT data FROM catalog WHERE key='tags'")
            self.state.put_catalog("tags", tags)
            if not previous or previous["data"] != encode(tags):
                self.state.changed()
        except ApiError:
            pass  # Issue delta is independent of the optional SOAP tag catalog.

    def _page(self, project_id, page, size=100):
        rows = self.api.headers(project_id, page, size)
        times = [timestamp(r.get("updated_at") or r.get("last_updated")) for r in rows]
        if times != sorted(times, reverse=True):
            raise RuntimeError("Mantis page is not ordered by modification date; checkpoint unchanged")
        return rows

    def sync_project(self, project_id, page_budget=40, work_budget=10):
        deadline = time.monotonic() + work_budget
        project = self.state.one("SELECT * FROM projects WHERE id=?", (project_id,))
        if not project or project["status"] == "access_removed":
            return
        if project["status"] == "initializing":
            page = project["import_page"]
            observed_at = self.state.clock()
            verifying = project["import_verify"]
            rows = self._page(project_id, page) if verifying else self.api.initial_page(project_id, page, 100)
            headers = rows if verifying else [r.get("issue") or {"id": r.get("denied_id") or r["skipped_id"], "updated_at": r["updated_at"]} for r in rows]
            signature = [(int(r["id"]), timestamp(r["updated_at"])) for r in headers]
            dates = [modified for _, modified in signature]
            if dates != sorted(dates, reverse=True):
                raise RuntimeError("Initial page is not ordered by modification date")
            if not project["import_start"] and dates:
                self.state.run("UPDATE projects SET import_start=? WHERE id=?",
                               (max(dates), project_id))
            # Resume a bounded slice of this exact visible page. No persistent
            # format changes: after a restart the page is safely replayed.
            identity = digest([page, verifying, rows])
            progress = self._initial_progress.get(project_id)
            if not progress or progress[0] != identity:
                progress = [identity, 0]
                self._initial_progress[project_id] = progress
            processed = False
            for position, row in enumerate(rows):
                if position < progress[1]:
                    continue
                if self.stop.is_set() or self.paused.is_set():
                    return
                if processed and time.monotonic() >= deadline:
                    return
                if row.get("skipped_id") or (verifying and object_id(row["project"]) != project_id):
                    progress[1] = position + 1
                    continue
                if verifying:
                    stored = self.state.one("SELECT modified FROM issues WHERE id=?", (int(row["id"]),))
                    modified = timestamp(row["updated_at"])
                    if not stored or stored["modified"] != modified or modified >= project["import_start"] - self.overlap:
                        try:
                            self.refresh(int(row["id"]), allow_cache=False)
                        except ApiError as exc:
                            if not self.state.one("SELECT issue_id FROM tombstones WHERE issue_id=?", (int(row["id"]),)) or exc.status not in (403, 404):
                                raise
                elif row.get("denied_id"):
                    self.state.purge_issue(row["denied_id"], project_id)
                else:
                    self.cleanup()
                    self.state.put_issue(row["issue"], observed_at=observed_at)
                progress[1] = position + 1
                processed = True
            self._initial_progress.pop(project_id, None)
            fingerprint = digest([project["import_digest"], signature])
            if len(rows) < 100:
                if verifying and fingerprint == project["previous_digest"]:
                    self.state.run("UPDATE projects SET status='catching_up',checkpoint=import_start WHERE id=?", (project_id,))
                else:
                    # Initial import alone enumerates the full project. Resume
                    # compact verification until two complete passes agree; a
                    # deletion ahead of a page must not skip an unchanged issue.
                    self.state.run("UPDATE projects SET import_page=1,import_verify=1,import_digest='',previous_digest=? WHERE id=?", (fingerprint, project_id))
            else:
                self.state.run("UPDATE projects SET import_page=?,import_digest=? WHERE id=?", (page + 1, fingerprint, project_id))
            self.state.run("UPDATE projects SET error='' WHERE id=?", (project_id,))
            return
        boundary = max(0, project["checkpoint"] - self.overlap)
        # Two complete recent-window enumerations must agree, including equal
        # timestamps. Otherwise retain the watermark and retry on the next tick.
        def scan():
            found = {}
            previous_page = None
            for page in range(1, page_budget + 1):
                if self.stop.is_set() or self.paused.is_set():
                    raise RuntimeError("Synchronization cancelled; checkpoint retained")
                if time.monotonic() >= deadline:
                    raise RuntimeError("Delta time budget reached; checkpoint retained, continuing on the next cycle")
                rows = self._page(project_id, page)
                signature = tuple((int(r["id"]), timestamp(r["updated_at"]), object_id(r["project"])) for r in rows)
                if signature and signature == previous_page:
                    raise RuntimeError("Mantis repeated a page; checkpoint retained")
                previous_page = signature
                for issue_id, modified, owner in signature:
                    if modified >= boundary:
                        found[issue_id] = (modified, owner)
                if len(rows) < 100 or (rows and timestamp(rows[-1]["updated_at"]) < boundary):
                    return found
            raise RuntimeError("Recent delta window exceeded its page budget; checkpoint retained")
        first, second = scan(), scan()
        if first != second:
            raise RuntimeError("Mantis pagination moved; checkpoint retained for the next bounded attempt")
        upper = max((modified for modified, _ in second.values()), default=project["checkpoint"])
        signature = digest(sorted(second.items()))
        server_time = getattr(self.api, "server_time", 0)
        for issue_id, (modified, owner) in second.items():
            if owner != project_id:
                continue
            stored = self.state.one("SELECT modified FROM issues WHERE id=?", (issue_id,))
            seen = self.state.one("SELECT signature,modified FROM delta_progress WHERE project_id=? AND issue_id=?", (project_id, issue_id))
            # Equal-second edits have no version in compact headers: refresh the
            # overlap, hash fragments, and never buy unchanged embeddings again.
            old_unchanged = stored and stored["modified"] == modified and server_time and modified < server_time - self.overlap
            already_fetched = seen and seen["signature"] == signature and seen["modified"] == modified
            if not old_unchanged and not already_fetched:
                if time.monotonic() >= deadline:
                    raise RuntimeError("Delta fetch time budget reached; saved progress resumes on the next cycle")
                self.refresh(issue_id, allow_cache=False)
                self.state.run("INSERT OR REPLACE INTO delta_progress VALUES(?,?,?,?)", (project_id, issue_id, modified, signature))
        if scan() != second:
            raise RuntimeError("Mantis changed during delta fetch; checkpoint retained")
        with self.state.transaction():
            self.state.run("UPDATE projects SET checkpoint=?,status='current',verified=?,error='' WHERE id=?",
                           (upper, self.state.clock(), project_id))
            self.state.run("DELETE FROM delta_progress WHERE project_id=?", (project_id,))

    def flush_embedding_spool(self):
        """Flush paid vectors once, then atomically mark their SQLite versions ready."""
        if not self.vectors:
            return 0
        with self.vector_flush_lock:
            with self.state.lock:
                self.state.run("""DELETE FROM embedding_spool WHERE NOT EXISTS
                    (SELECT 1 FROM fragments f WHERE f.id=embedding_spool.fragment_id
                     AND f.version=embedding_spool.version)""")
                rows = self.state.all("""SELECT s.fragment_id,s.version,s.vector FROM embedding_spool s
                    JOIN fragments f ON f.id=s.fragment_id AND f.version=s.version
                    ORDER BY s.created,s.fragment_id LIMIT ?""", (EMBEDDING_DISK_BATCH,))
                if not rows:
                    return 0
            keys = {row["fragment_id"]: digest([row["fragment_id"], row["version"]]) for row in rows}
            present = self.vectors.existing(list(keys.values()))
            missing = []
            for row in rows:
                key = keys[row["fragment_id"]]
                if key not in present:
                    vector = array("f")
                    vector.frombytes(row["vector"])
                    missing.append((key, vector))
            self.vectors.upsert_batch(missing)
            with self.state.transaction():
                ready = 0
                for row in rows:
                    key = keys[row["fragment_id"]]
                    current = self.state.one("SELECT version FROM embedding_spool WHERE fragment_id=?",
                                             (row["fragment_id"],))
                    if current and current["version"] == row["version"]:
                        ready += self.state.run(
                            "UPDATE fragments SET vector_id=?,vector_version=? WHERE id=? AND version=?",
                            (key, row["version"], row["fragment_id"], row["version"])).rowcount
                        self.state.run("DELETE FROM embedding_spool WHERE fragment_id=? AND version=?",
                                       (row["fragment_id"], row["version"]))
                    else:
                        self.state.run("INSERT OR IGNORE INTO vector_deletes VALUES(?)", (key,))
                if ready:
                    self.state.changed(source=False)
            return ready

    def _embedding_candidates(self, recent):
        """One recent lane protects freshness; other lanes drain the oldest backlog."""
        selected = sorted(self.sync_projects)
        scope = (" AND i.project_id IN (" + ",".join("?" for _ in selected) + ")") if selected else ""
        now = self.state.clock()
        self.embedding_cooldowns = {key: until for key, until in self.embedding_cooldowns.items() if until > now}
        window = self.embedding_batch + len(self.embedding_claimed) + len(self.embedding_cooldowns)
        # Start from the pending-only index. Walking all issues in date order
        # scanned the ready corpus while holding State.lock when the queue was
        # empty or the remaining work belonged to an old issue. Rank compact
        # keys first and load text only for the bounded selected batch.
        order = "i.modified DESC,i.id,f.id" if recent else "f.id"
        output_order = "c.modified DESC,c.issue_id,c.id" if recent else "c.id"
        rows = self.state.all("WITH candidates AS ("
            "SELECT f.id,f.issue_id,i.modified FROM fragments f INDEXED BY fragments_pending "
            "JOIN issues i ON i.id=f.issue_id WHERE f.version<>f.vector_version AND NOT EXISTS "
            "(SELECT 1 FROM embedding_spool s WHERE s.fragment_id=f.id AND s.version=f.version)" + scope +
            f" ORDER BY {order} LIMIT ?) "
            "SELECT f.* FROM candidates c JOIN fragments f ON f.id=c.id "
            f"ORDER BY {output_order}", (*selected, min(window, 2048)))
        return [row for row in rows if row["id"] not in self.embedding_claimed
                and (row["id"], row["version"]) not in self.embedding_cooldowns][:self.embedding_batch]

    def _dispatch_embedding(self, pool):
        with self.embedding_lock:
            if self.paused.is_set() or self.stop.is_set() or getattr(self.vectors, "failed", False) or self.state.clock() < self.embedding_retry_at:
                return False
            self.embedding_busy = True
            self.embedding_stage = "select"
            try:
                rows = self._embedding_candidates(recent=self.embedding_dispatches % self.embedding_workers == 0)
                if not rows:
                    return False
                present = self.vectors.existing([digest([r["id"], r["version"]]) for r in rows])
                missing = []
                for row in rows:
                    key = digest([row["id"], row["version"]])
                    if key in present:
                        with self.state.transaction():
                            if self.state.run("UPDATE fragments SET vector_id=?,vector_version=? WHERE id=? AND version=?",
                                              (key, row["version"], row["id"], row["version"])).rowcount:
                                self.state.changed(source=False)
                    else:
                        missing.append(row)
                if missing:
                    future = pool.submit(self.embeddings.embed, [row["text"] for row in missing])
                    self.embedding_inflight[future] = (missing, time.monotonic())
                    self.embedding_claimed.update(row["id"] for row in missing)
                    self.embedding_dispatches += 1
                return True
            finally:
                self.embedding_busy = False
                self.embedding_stage = "provider" if self.embedding_inflight else "idle"

    def _publish_embedding(self, future):
        with self.embedding_lock:
            rows, started = self.embedding_inflight[future]
            self.embedding_busy = True
            self.embedding_stage = "publish"
        try:
            values = future.result()
            if len(values) != len(rows):
                raise ValueError("Incomplete embeddings response")
            vectors = []
            for vector in values:
                if len(vector) != self.vectors.dimension or not all(math.isfinite(v) for v in vector):
                    raise ValueError("Embedding dimension or finite-value check failed")
                data = array("f", vector)
                if not all(math.isfinite(v) for v in data):
                    raise ValueError("Embedding cannot be represented by finite FP32 values")
                vectors.append(data.tobytes())
            saved = 0
            with self.state.transaction():
                for row, data in zip(rows, vectors):
                    current = self.state.one("SELECT version FROM fragments WHERE id=?", (row["id"],))
                    if current and current["version"] == row["version"]:
                        self.state.run("INSERT OR REPLACE INTO embedding_spool VALUES(?,?,?,?)",
                                       (row["id"], row["version"], data, self.state.clock()))
                        saved += 1
            with self.embedding_lock:
                self.embedding_events.append((self.state.clock(), saved, True))
                self.embedding_last_seconds = round(time.monotonic() - started, 3)
            self._embedding_success()
            if self.paused.is_set() or self.stop.is_set():
                self._flush_due_embeddings(force=True)
        except Exception as exc:
            with self.embedding_lock:
                delay = 60 if isinstance(exc, EmbeddingError) and exc.category == "rate_limited" else 30
                for row in rows:
                    self.embedding_cooldowns[(row["id"], row["version"])] = self.state.clock() + delay
                self.embedding_events.append((self.state.clock(), 0, False))
                self.embedding_last_seconds = round(time.monotonic() - started, 3)
            self._embedding_failure(exc)
        finally:
            with self.embedding_lock:
                del self.embedding_inflight[future]
                self.embedding_claimed.difference_update(row["id"] for row in rows)
                self.embedding_busy = False
                self.embedding_stage = "provider" if self.embedding_inflight else "idle"

    def _flush_due_embeddings(self, force=False):
        if not self.vectors or getattr(self.vectors, "failed", False):
            return 0
        spool = self.state.one("SELECT COUNT(*) AS n,MIN(created) AS oldest FROM embedding_spool")
        if not spool["n"] or not (force or spool["n"] >= EMBEDDING_DISK_BATCH or
                (spool["oldest"] and self.state.clock() - spool["oldest"] >= EMBEDDING_FLUSH_MAX_AGE)):
            return 0
        with self.embedding_lock:
            self.embedding_busy = True
            self.embedding_stage = "flush"
        try:
            count = self.flush_embedding_spool()
            with self.embedding_lock:
                self.embedding_ready_events.append((self.state.clock(), count))
            return count
        finally:
            with self.embedding_lock:
                self.embedding_busy = False
                self.embedding_stage = "provider" if self.embedding_inflight else "idle"

    def _embedding_loop(self):
        if not self.vectors:
            return
        with ThreadPoolExecutor(max_workers=self.embedding_workers, thread_name_prefix="mantis-embed-http") as pool:
            while not self.stop.is_set() or self.embedding_inflight:
                if self.embeddings and not self.stop.is_set() and not self.paused.is_set():
                    try:
                        while len(self.embedding_inflight) < self.embedding_workers and self.state.clock() >= self.embedding_retry_at:
                            if not self._dispatch_embedding(pool):
                                break
                    except Exception as exc:
                        self._embedding_failure(exc)
                if self.embedding_inflight:
                    done, _ = wait(tuple(self.embedding_inflight), timeout=1, return_when=FIRST_COMPLETED)
                    for future in done:
                        self._publish_embedding(future)
                else:
                    self.stop.wait(1)
                    if self.embeddings and self.state.clock() >= self.embedding_retry_at and not self.embedding_inflight and \
                            not self.state.one("SELECT 1 FROM fragments WHERE version<>vector_version LIMIT 1"):
                        self.semantic_status = "ready"
                try:
                    self._flush_due_embeddings(force=self.paused.is_set() or self.stop.is_set())
                except Exception as exc:
                    self._embedding_failure(exc)
            try:
                self._flush_due_embeddings(force=True)
            except Exception as exc:
                self._embedding_failure(exc)

    def tick(self):
        if not self.work_lock.acquire(blocking=False):
            return
        try:
            self.stage = "catalogs"
            try:
                self.catalogs()
                self.remote_status = "available"
            except Exception:
                self.remote_status = "unavailable"
            for project in self.state.all("SELECT id,status FROM projects WHERE status<>'access_removed'"):
                if self.sync_projects and project["id"] not in self.sync_projects:
                    continue
                if self.stop.is_set() or self.paused.is_set():
                    return
                try:
                    self.stage = "sync_project"
                    self.sync_project(project["id"])
                except Exception as exc:
                    self.state.run("UPDATE projects SET error=?,status=CASE WHEN status='initializing' THEN status ELSE 'retrying' END WHERE id=?", (str(exc)[:300], project["id"]))
            try:
                self.stage = "cleanup"
                self.cleanup()
            except Exception as exc:
                self.semantic_status = "cleanup pending: " + str(exc)[:160]
        finally:
            self.stage = "idle"
            self.work_lock.release()

    def extract_pending(self, limit=2):
        if not self.attachment_enabled or self.paused.is_set() or self.stop.is_set():
            return 0
        if not self.attachment_work_lock.acquire(blocking=False):
            return 0
        completed = 0
        try:
            self.attachment_stage = "backfill"
            if self.state.rehydrate_attachment():
                completed += 1
            if not self.state.next_attachment():
                self.state.enqueue_existing_attachments(100)
            for slot in range(limit):
                if self.paused.is_set() or self.stop.is_set():
                    break
                row = self.state.next_attachment(retry_first=bool(slot % 2))
                if not row:
                    break
                issue_id, file_id = int(row["issue_id"]), int(row["file_id"])
                try:
                    self.attachment_stage = "verify_source"
                    issue, _, stale = self.refresh(issue_id, allow_cache=False)
                    if stale:
                        raise ApiError("Mantis did not freshly verify the attachment")
                    info = file_descriptors(issue).get(file_id)
                    if not info:
                        self.state.drop_attachment(issue_id, file_id)
                        continue
                    if row["descriptor"] != info["descriptor"]:
                        self.state.invalidate_attachment(issue_id, file_id, info["descriptor"])
                    if info["size"] > MAX_INPUT:
                        self.state.publish_attachment(issue_id,file_id,info["descriptor"],"",
                            {"status":"too_large","reason":"input_bytes","segments":[]})
                        completed += 1
                        continue
                    self.attachment_stage = "download"
                    response, _ = self.api.request(f"issues/{issue_id}/files/{file_id}",
                                                   max_response_bytes=8 * 1024 * 1024)
                    files = response.get("files") or []
                    source = next((file for file in files if object_id(file) == file_id), None)
                    if not source or not isinstance(source.get("content"), str) or \
                            (not source["content"] and info["size"] > 0):
                        self.state.defer_missing_attachment(issue_id, file_id)
                        self.attachment_error = "source_bytes_missing"
                        completed += 1
                        continue
                    payload = base64.b64decode(source["content"], validate=True)
                    if len(payload) > MAX_INPUT:
                        result = {"status":"too_large","reason":"input_bytes","segments":[]}
                    else:
                        self.attachment_stage = "parse"
                        child_env = {key: value for key, value in os.environ.items()
                                     if key.upper() in {"PATH", "SYSTEMROOT", "TEMP", "TMP"}}
                        child_env["PYTHONIOENCODING"] = "utf-8"
                        child_env["PYTHONPATH"] = str(Path(__file__).parent)
                        try:
                            child = subprocess.run([sys.executable, "-m", "mantis_extract", info["filename"]],
                                                   input=payload, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                                   env=child_env, timeout=20, check=False)
                            if child.returncode or len(child.stdout) > 1_000_000:
                                raise RuntimeError("parser_failed")
                            result = json.loads(child.stdout.decode("utf-8"))
                            segments = result.get("segments")
                            if result.get("status") not in {"ready", "partial", "unsupported", "too_large", "failed"} or \
                                    not isinstance(segments, list) or len(segments) > 1000 or \
                                    any(not isinstance(s, dict) or not isinstance(s.get("location"), dict)
                                        for s in segments) or \
                                    sum(len(str(s.get("text", ""))) for s in segments) > 100_000:
                                raise RuntimeError("parser_contract")
                        except (subprocess.TimeoutExpired, RuntimeError, ValueError, UnicodeDecodeError, json.JSONDecodeError):
                            result = {"status":"failed","reason":"parser_failed_or_timeout","segments":[]}
                    self.attachment_stage = "publish"
                    if self.state.publish_attachment(issue_id,file_id,info["descriptor"],
                                                     hashlib.sha256(payload).hexdigest(),result):
                        completed += 1
                    self.attachment_error = ""
                except ApiError as exc:
                    if exc.status == 413:
                        current = self.state.one("SELECT descriptor FROM attachment_extracts WHERE issue_id=? AND file_id=?",
                                                 (issue_id,file_id))
                        if current:
                            self.state.publish_attachment(issue_id,file_id,current["descriptor"],"",
                                {"status":"too_large","reason":"response_bytes","segments":[]})
                    else:
                        self.state.retry_attachment(issue_id,file_id,"mantis_unavailable",300)
                    self.attachment_error = "file_too_large" if exc.status == 413 else \
                        "mantis_unavailable" if not exc.status else f"mantis_http_{exc.status}"
                except Exception:
                    self.state.retry_attachment(issue_id,file_id,"extraction_retry",300)
                    self.attachment_error = "extraction_retry"
        finally:
            self.attachment_stage = "idle"
            self.attachment_work_lock.release()
        return completed

    def start(self):
        if self.worker and self.worker.is_alive():
            return
        self.stop.clear()
        def run():
            while not self.stop.is_set():
                if not self.paused.is_set():
                    self.tick()
                self.stop.wait(self.interval)
        self.worker = threading.Thread(target=run, name="mantis-index", daemon=True)
        self.worker.start()
        if self.vectors:
            def run_embeddings():
                while not self.stop.is_set():
                    try:
                        self._embedding_loop()
                    except Exception as exc:
                        self._embedding_failure(exc)
                        self.embedding_stage = "retrying"
                    self.stop.wait(1)
            self.embedding_worker = threading.Thread(target=run_embeddings, name="mantis-embeddings", daemon=True)
            self.embedding_worker.start()
        if self.attachment_enabled:
            def extract_loop():
                while not self.stop.is_set():
                    if not self.paused.is_set():
                        try:
                            self.extract_pending()
                        except Exception:
                            self.attachment_error = "extractor_cycle_failed"
                    self.stop.wait(self.interval)
            self.attachment_worker = threading.Thread(target=extract_loop, name="mantis-attachments", daemon=True)
            self.attachment_worker.start()

    def close(self):
        self.stop.set()
        if self.worker:
            self.worker.join(timeout=self.api.settings.timeout_seconds * 6 + 5)
            if self.worker.is_alive():
                raise RuntimeError("Mantis worker is still stopping; keep its state owner open")
        if self.attachment_worker:
            self.attachment_worker.join(timeout=self.api.settings.timeout_seconds * 6 + 45)
            if self.attachment_worker.is_alive():
                raise RuntimeError("Mantis attachment worker is still stopping; keep its state owner open")
        if self.embedding_worker:
            attempts = getattr(self.embeddings, "retries", 0) + 1
            self.embedding_worker.join(timeout=max(180, getattr(self.embeddings, "timeout", 0) * attempts +
                                                   60 * (attempts - 1) + 45))
            if self.embedding_worker.is_alive():
                raise RuntimeError("Mantis embedding worker is still stopping; keep its state owner open")
        if self.embeddings and hasattr(self.embeddings, "close"):
            self.embeddings.close()
        if self.vectors:
            self.vectors.close()
        self.state.close()

    def metadata(self, project_id):
        key = f"project:{int(project_id)}"
        try:
            value = self.api.metadata(project_id)
            self.state.put_catalog(key, value)
            return {**value, "access_check": "fresh", "last_verified": self.state.clock()}
        except ApiError:
            cached = self.state.one("SELECT data,verified FROM catalog WHERE key=?", (key,))
            if not cached:
                raise
            return {**json.loads(cached["data"]), "access_check": "cached", "last_verified": cached["verified"]}

    def project_participants(self, project_id, query="", limit=10, cursor="", handlers_only=False):
        if int(project_id) <= 0 or not isinstance(query, str) or len(query) > 120:
            raise ValueError("Provide a project_id and a query of at most 120 characters")
        limit = max(1, min(int(limit), 20))
        identity = digest([int(project_id), query.casefold(), bool(handlers_only)])
        page, position = 1, 0
        if cursor:
            try:
                token = json.loads(base64.urlsafe_b64decode(cursor))
                if token["identity"] != identity:
                    raise ValueError()
                page, position = int(token["page"]), int(token["position"])
                if not 1 <= page <= 10000 or not 0 <= position < 100:
                    raise ValueError()
            except Exception as exc:
                raise ValueError("Participant query changed or cursor is invalid; restart without cursor") from exc
        participants = []
        scanned = 0
        exhausted = False
        for _ in range(5):
            rows = self.api.project_users(project_id, page, 100, handlers_only)
            if position > len(rows):
                raise ValueError("Project participants changed during pagination; restart without cursor")
            for at in range(position, len(rows)):
                user = rows[at]
                name = str(user.get("name") or "")
                real_name = str(user.get("real_name") or "")
                if query.casefold() not in (name + " " + real_name).casefold():
                    continue
                participants.append({"id": object_id(user), "name": name[:120],
                                     "real_name": real_name[:120], "access_level": user.get("access_level")})
                if len(participants) >= limit:
                    next_page, next_position = (page + 1, 0) if at + 1 >= len(rows) else (page, at + 1)
                    more = at + 1 < len(rows) or len(rows) == 100
                    next_cursor = base64.urlsafe_b64encode(encode({"identity": identity,
                        "page": next_page, "position": next_position}).encode()).decode() if more else ""
                    return {"project_id": int(project_id), "participants": participants,
                            "next_cursor": next_cursor, "access_check": "fresh", "scanned_pages": scanned + 1}
            scanned += 1
            if len(rows) < 100:
                exhausted = True
                break
            page, position = page + 1, 0
        next_cursor = "" if exhausted else base64.urlsafe_b64encode(encode({"identity": identity,
            "page": page, "position": 0}).encode()).decode()
        return {"project_id": int(project_id), "participants": participants, "next_cursor": next_cursor,
                "access_check": "fresh", "scanned_pages": scanned}

    def search(self, query, filters=None, mode="all", limit=10, cursor="", semantic=True,
               sort_by="relevance", similar_to=0):
        try:
            with SearchReader(self.state) as reader:
                return self._search(query, filters, mode, limit, cursor, semantic, sort_by, similar_to, reader)
        except sqlite3.OperationalError as exc:
            if "locked" not in str(exc).lower():
                raise
            return {"ok": False, "status": "index_busy",
                    "continuation": "Search index is briefly busy; retry the same query and cursor"}

    def _search(self, query, filters, mode, limit, cursor, semantic, sort_by, similar_to, reader):
        search_started = stage_started = time.monotonic()
        timings = {}
        def checkpoint(stage):
            nonlocal stage_started
            elapsed = time.monotonic() - stage_started
            timings[stage] = round(elapsed * 1000, 2)
            if elapsed > 10:
                logging.getLogger(__name__).warning(
                    "Mantis search stage latency: stage=%s elapsed=%.3fs", stage, elapsed)
            stage_started = time.monotonic()
        if mode not in {"all", "comments", "filenames", "attachment_contents"}:
            raise ValueError("mode must be all, comments, filenames or attachment_contents")
        if sort_by not in {"relevance", "updated_at", "created_at"}:
            raise ValueError("sort_by must be relevance, updated_at or created_at")
        if not isinstance(query, str) or len(query) > 2000:
            raise ValueError("Query must be at most 2000 characters")
        if isinstance(similar_to, bool) or int(similar_to) < 0:
            raise ValueError("similar_to must be a positive issue ID")
        similar_to = int(similar_to)
        if similar_to:
            if query.strip():
                raise ValueError("Use either query or similar_to, not both")
            source_row = reader.one("SELECT json_extract(data,'$.summary','$.description','$.steps_to_reproduce') AS text "
                                    "FROM issues WHERE id=?", (similar_to,))
            if not source_row:
                raise ValueError("Source issue is not indexed; call read_ticket for its ID, then repeat similar_to")
            source = dict(zip(("summary", "description", "steps_to_reproduce"), json.loads(source_row["text"])))
            query = (str(source.get("summary") or "")[:240] + "\n" +
                     str(source.get("description") or "")[:900] + "\n" +
                     str(source.get("steps_to_reproduce") or "")[:400]).strip()
            if not query:
                raise ValueError("Source issue has no searchable summary or description")
        filters = dict(filters or {})
        allowed = {"project_ids", "project_id", "status", "tags", "custom_fields", "created_after", "created_before", "updated_after", "updated_before",
                   "handler_id", "reporter_id", "priority", "severity", "version", "target_version", "fixed_in_version"}
        if set(filters) - allowed:
            raise ValueError("Unsupported filters: " + ", ".join(sorted(set(filters) - allowed)))
        project_scope = None
        if 'project_ids' in filters:
            raw_scope = filters['project_ids']
            if not isinstance(raw_scope, list) or len(raw_scope) > 200 or any(
                    isinstance(item, bool) or not isinstance(item, int) or item <= 0 for item in raw_scope):
                raise ValueError('project_ids must be a list of at most 200 positive integer IDs')
            project_scope = tuple(sorted(set(raw_scope)))
            if 'project_id' in filters and (isinstance(filters['project_id'], bool) or
                    project_scope != (int(filters['project_id']),)):
                raise ValueError('project_id conflicts with project_ids')
            filters['project_ids'] = list(project_scope)
        elif 'project_id' in filters:
            if isinstance(filters['project_id'], bool) or int(filters['project_id']) <= 0:
                raise ValueError('project_id must be positive')
            project_scope = (int(filters['project_id']),)
        scope_sql = '' if project_scope is None else (' AND i.project_id IN (' +
                    (','.join('?' for _ in project_scope) if project_scope else 'NULL') + ')')
        scope_args = () if project_scope is None else project_scope
        for name in ("handler_id", "reporter_id", "priority", "severity"):
            if name in filters and (isinstance(filters[name], bool) or int(filters[name]) < 0):
                raise ValueError(name + " must be a non-negative Mantis ID")
        if filters.get("custom_fields"):
            if not filters.get("project_id"):
                raise ValueError("custom_fields requires project_id and project metadata")
            cached_meta = reader.one("SELECT data FROM catalog WHERE key=?", (f"project:{int(filters['project_id'])}",))
            if not cached_meta:
                raise ValueError("Project metadata is not cached; call mantis_metadata for this project, then repeat the filter")
            meta = json.loads(cached_meta["data"])
            definitions = {str(f["field"]["id"]): f for f in meta["custom_fields"]}
            if set(map(str, filters["custom_fields"])) - definitions.keys():
                raise ValueError("Unknown custom field for this project; call mantis_metadata")
        limit = max(1, min(int(limit), 20))
        identity = digest([query, filters, mode, semantic, sort_by, similar_to])
        session_id = ""
        step = 0
        seen = set()
        if cursor:
            try:
                token = json.loads(base64.urlsafe_b64decode(cursor))
                if token["query"] != identity or not isinstance(token["session"], str):
                    raise ValueError()
                session_id, step = token["session"], int(token["step"])
                with self.search_cursor_lock:
                    now = time.monotonic()
                    for key, entry in list(self.search_cursors.items()):
                        if now - entry["touched"] > SEARCH_CURSOR_TTL_SECONDS:
                            del self.search_cursors[key]
                    session = self.search_cursors.get(session_id)
                    if not session or session["identity"] != identity or session["step"] != step:
                        raise ValueError()
                    seen = set(session["seen"])
                    session["touched"] = now
                    self.search_cursors.move_to_end(session_id)
                if len(seen) > SEARCH_CANDIDATE_LIMIT:
                    raise ValueError()
            except Exception as exc:
                raise ValueError("Search cursor expired or invalid; restart without cursor") from exc
        exact = re.fullmatch(r"#?(\d+)", query.strip())
        scoped_vector_ids = None
        if project_scope is not None and semantic and query.strip():
            scoped_vector_ids = [row['vector_id'] for row in reader.all(
                "SELECT f.vector_id FROM fragments f JOIN issues i ON i.id=f.issue_id "
                "WHERE f.vector_id<>'' AND f.version=f.vector_version" + scope_sql +
                ' ORDER BY i.modified DESC,f.id LIMIT ?', (*scope_args, SEARCH_CANDIDATE_LIMIT))]
        semantic_keys = []
        query_semantics = "not_requested"
        query_cache = "not_requested"
        if semantic:
            query_semantics = "unavailable"
            query_cache = "unavailable"
            if self.vectors and self.embeddings and query.strip():
                if not self.search_semantic_slots.acquire(blocking=False):
                    query_semantics = "busy:semantic_search_capacity"
                else:
                    def semantic_candidates():
                        try:
                            started = time.monotonic()
                            vector, cache = self.query_vector(query)
                            embedded = time.monotonic()
                            keys = (self.vectors.query(vector) if scoped_vector_ids is None else
                                    self.vectors.query(vector, allowed_ids=scoped_vector_ids))
                            queried = time.monotonic()
                            elapsed = time.monotonic() - started
                            if elapsed > 10:
                                logging.getLogger(__name__).warning(
                                    "Mantis semantic latency: embedding=%.3fs vector_query=%.3fs",
                                    embedded - started, queried - embedded)
                            return keys, cache, {"query_embedding": round((embedded - started) * 1000, 2),
                                                 "vector_search": round((queried - embedded) * 1000, 2)}
                        finally:
                            self.search_semantic_slots.release()
                    pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="mantis-search-semantic")
                    submitted = False
                    try:
                        future = pool.submit(semantic_candidates)
                        submitted = True
                        semantic_keys, query_cache, semantic_timings = future.result(
                            timeout=QUERY_SEMANTIC_BUDGET_SECONDS)
                        timings.update(semantic_timings)
                        query_semantics = "available"
                    except FutureTimeoutError:
                        query_semantics = "timeout:interactive_semantic_budget"
                    except Exception as exc:
                        query_semantics = str(exc)[:180]
                    finally:
                        if not submitted:
                            self.search_semantic_slots.release()
                        pool.shutdown(wait=False, cancel_futures=True)
        checkpoint("semantic_query")
        # Freeze only the local read phase. Provider calls and HNSW traversal
        # finish first, so neither can hold SQLite's read lock while waiting.
        snapshot_at = reader.begin_snapshot()
        ranks = {}
        tokens = re.findall(r"\w+", query, re.UNICODE)
        text_hits = text_misses = card_hits = card_misses = 0
        source_revision = reader.source_revision()
        def text_candidates(expression):
            nonlocal text_hits, text_misses
            key = (source_revision, expression, project_scope, SEARCH_CANDIDATE_LIMIT)
            candidates = self.text_cache.get(key)
            if candidates is not None:
                text_hits += 1
                return candidates
            text_misses += 1
            if project_scope is None:
                candidates = tuple(row['id'] for row in reader.all(
                    'SELECT id FROM search_text WHERE search_text MATCH ? ORDER BY rank LIMIT ?',
                    (expression, SEARCH_CANDIDATE_LIMIT)))
            else:
                candidates = tuple(row['id'] for row in reader.all(
                    'SELECT search_text.id FROM search_text JOIN fragments f ON f.id=search_text.id '
                    'JOIN issues i ON i.id=f.issue_id WHERE search_text MATCH ?' + scope_sql +
                    ' ORDER BY rank LIMIT ?', (expression, *scope_args, SEARCH_CANDIDATE_LIMIT)))
            self.text_cache.put(key, candidates)
            return candidates
        if tokens:
            expression = " OR ".join('"' + t.replace('"', '""') + '"' for t in tokens)
            if len(tokens) > 1:
                all_terms = " AND ".join('"' + t.replace('"', '""') + '"' for t in tokens)
                for rank, key in enumerate(text_candidates(all_terms)):
                    ranks[key] = 2 + 1 / (60 + rank)
            for rank, key in enumerate(text_candidates(expression)):
                ranks.setdefault(key, 1 / (60 + rank))
        if query.strip():
            filename_started = time.monotonic()
            # The covering partial index avoids random reads of fragment bodies.
            # rowid order preserves the previous limited filename candidate set.
            filename_sql = ("SELECT id FROM fragments INDEXED BY fragments_filename_lookup "
                            "WHERE kind='filename' AND instr(folded,?)>0 ORDER BY rowid LIMIT ?") if project_scope is None else (
                            "SELECT f.id FROM fragments f INDEXED BY fragments_filename_lookup "
                            "JOIN issues i ON i.id=f.issue_id WHERE f.kind='filename' AND instr(f.folded,?)>0" +
                            scope_sql + ' ORDER BY f.rowid LIMIT ?')
            for row in reader.all(filename_sql, (query.casefold(), *scope_args, SEARCH_CANDIDATE_LIMIT)):
                ranks[row["id"]] = ranks.get(row["id"], 0) + 1
            timings["filename_lookup"] = round((time.monotonic() - filename_started) * 1000, 2)
        else:
            source_kind = {"comments": "comment", "filenames": "filename",
                           "attachment_contents": "attachment_content"}.get(mode)
            rows = reader.all('SELECT MIN(f.id) AS id FROM fragments f JOIN issues i ON i.id=f.issue_id WHERE (? IS NULL OR f.kind=?)' + scope_sql + ' GROUP BY i.id ORDER BY i.modified DESC,i.id LIMIT ?', (source_kind, source_kind, *scope_args, SEARCH_CANDIDATE_LIMIT))
            ranks.update({row["id"]: 1 / (60 + rank) for rank, row in enumerate(rows)})
        if exact:
            for row in reader.all('SELECT f.id FROM fragments f JOIN issues i ON i.id=f.issue_id WHERE f.issue_id=?' + scope_sql, (int(exact[1]), *scope_args)):
                ranks[row["id"]] = 10
        if semantic_keys:
            holders = ",".join("?" for _ in semantic_keys)
            found = {row["vector_id"]: row["id"] for row in reader.all(
                f"SELECT vector_id,id FROM fragments WHERE vector_id IN ({holders}) "
                "AND version=vector_version", semantic_keys)}
            for rank, key in enumerate(semantic_keys):
                if key in found:
                    fragment = found[key]
                    ranks[fragment] = ranks.get(fragment, 0) + 1 / (60 + rank)
        checkpoint("candidate_ranking")
        def matches(issue, names):
            if project_scope is not None and object_id(issue['project']) not in project_scope:
                return False
            if filters.get("project_id") and object_id(issue["project"]) != int(filters["project_id"]):
                return False
            if "status" in filters and object_id(issue.get("status")) != int(filters["status"]):
                return False
            for name, field in (("handler_id", "handler"), ("reporter_id", "reporter"),
                                ("priority", "priority"), ("severity", "severity")):
                if name in filters and object_id(issue.get(field)) != int(filters[name]):
                    return False
            for name in ("version", "target_version", "fixed_in_version"):
                if name in filters and str(issue.get(name) or "").casefold() != str(filters[name]).casefold():
                    return False
            tags = issue.get("tags", [])
            available = {str(object_id(t)) for t in tags} | {names.get(object_id(t), t.get("name", "")) for t in tags}
            if not set(map(str, filters.get("tags", []))) <= available:
                return False
            custom = {str(object_id(f.get("field"))): str(f.get("value", "")) for f in issue.get("custom_fields", [])}
            if any(custom.get(str(k)) != str(v) for k, v in filters.get("custom_fields", {}).items()):
                return False
            for field in ("created", "updated"):
                value = timestamp(issue.get(field + "_at"))
                if field + "_after" in filters and value < timestamp(filters[field + "_after"]):
                    return False
                if field + "_before" in filters and value > timestamp(filters[field + "_before"]):
                    return False
            return True
        def grouped():
            nonlocal card_hits, card_misses
            groups = {}
            # Read only card/filter fields, once per issue. Joining the entire
            # issue (including every comment) to each fragment multiplies I/O.
            fields = ("summary", "project", "status", "tags", "custom_fields", "created_at", "updated_at",
                      "handler", "reporter", "priority", "severity", "version", "target_version", "fixed_in_version")
            paths = ",".join("'$." + field + "'" for field in fields)
            issue_ids = set()
            parsed = {}
            known_tags = reader.one("SELECT data FROM catalog WHERE key='tags'")
            tags = known_tags["data"] if known_tags else "[]"
            names = {object_id(t): t.get("name", "") for t in json.loads(tags)}
            ranked = sorted(ranks.items(), key=lambda item: -item[1])
            for start in range(0, len(ranked), 400):
                batch = ranked[start:start + 400]
                keys = [key for key, _ in batch]
                placeholders = ",".join("?" for _ in keys)
                rows = {row["id"]: row for row in reader.all(
                    "SELECT f.id,f.issue_id,i.verified,i.hash,f.kind,f.note_id,f.file_id,"
                    "f.source,f.text FROM fragments f JOIN issues i ON i.id=f.issue_id "
                    f"WHERE f.id IN ({placeholders})", keys) if row["issue_id"] not in seen}
                new_issues = {row["issue_id"] for row in rows.values()} - issue_ids
                issue_ids.update(new_issues)
                if new_issues:
                    versions = {row["issue_id"]: row["hash"] for row in rows.values()}
                    cards = {}
                    ids = []
                    for issue_id in new_issues:
                        card = self.card_cache.get((issue_id, versions[issue_id]))
                        if card is None:
                            card_misses += 1
                            ids.append(issue_id)
                        else:
                            card_hits += 1
                            cards[issue_id] = card
                    for begin in range(0, len(ids), 400):
                        slice_ids = ids[begin:begin + 400]
                        holders = ",".join("?" for _ in slice_ids)
                        for item in reader.all(
                                f"SELECT id,json_extract(data,{paths}) AS card FROM issues WHERE id IN ({holders})", slice_ids):
                            cards[item["id"]] = item["card"]
                            self.card_cache.put((item["id"], versions[item["id"]]), item["card"])
                    # Cache immutable JSON only: nested response/filter objects
                    # must not let a caller mutate another search's compact card.
                    for issue_id, card in cards.items():
                        parsed[issue_id] = {field: value for field, value in zip(fields, json.loads(card))
                                            if value is not None}
                for key, rank in batch:
                    row = rows.get(key)
                    if not row or row["issue_id"] in seen or row["issue_id"] == similar_to or (mode != "all" and row["kind"] != {
                            "comments": "comment", "filenames": "filename",
                            "attachment_contents": "attachment_content"}[mode]):
                        continue
                    issue = parsed.get(row["issue_id"])
                    if not issue or not matches(issue, names):
                        continue
                    entry = groups.setdefault(row["issue_id"], {"id": row["issue_id"], "summary": str(issue.get("summary", ""))[:240],
                        "project": {"id": object_id(issue.get("project")), "name": str((issue.get("project") or {}).get("name", ""))[:120]},
                        "status": issue.get("status"), "created_at": issue.get("created_at"), "updated_at": issue.get("updated_at"),
                        "handler": issue.get("handler"), "score": 0, "matches": [],
                        "last_verified": row["verified"], "url": self.api.settings.base_url + f"/view.php?id={row['issue_id']}"})
                    entry["score"] = max(entry["score"], rank)
                    if len(entry["matches"]) < 3:
                        position = next((row["text"].casefold().find(t.casefold()) for t in tokens if t.casefold() in row["text"].casefold()), 0)
                        attachment = json.loads(row["source"]) if row["kind"] == "attachment_content" else {}
                        filename = (attachment.get("filename", "") if attachment else row["source"]
                                    if row["kind"] == "filename" else "")
                        match = {"type": row["kind"], "note_id": row["note_id"], "file_id": row["file_id"],
                            "filename": filename[:1000], "filename_truncated": len(filename) > 1000,
                            "snippet": row["text"][max(0, position - 70):max(0, position - 70) + 280],
                            "url": entry["url"] + (f"#c{row['note_id']}" if row["note_id"] else "")}
                        if attachment:
                            match["location"] = attachment.get("location", {})
                            match["file_url"] = self.api.settings.base_url + \
                                f"/file_download.php?file_id={int(row['file_id'])}&type=bug"
                        entry["matches"].append(match)
                # A relevance page needs one more card to prove continuation.
                # Continue through ties so the stable issue-ID tiebreaker is
                # unaffected by where a 400-fragment disk batch ended.
                if sort_by == "relevance" and len(groups) > limit:
                    cutoff = sorted((entry["score"] for entry in groups.values()), reverse=True)[limit]
                    if start + len(batch) == len(ranked) or ranked[start + len(batch)][1] < cutoff:
                        break
            if sort_by == "relevance":
                ordered = sorted(groups.values(), key=lambda r: (-r["score"], r["id"]))
            else:
                ordered = sorted(groups.values(), key=lambda r: (timestamp(r.get(sort_by)), r["id"]), reverse=True)
            return ordered
        groups = grouped()
        for entry in groups:
            entry["access_check"] = "cached"
        checkpoint("group_candidates")
        snapshot = reader.health()
        corpus_status = "partial" if self.semantic_status == "ready" and snapshot["embedding_backlog"] else self.semantic_status
        result = {"ok": True, "issues": [], "next_cursor": "", "read_view": "index_snapshot",
                "snapshot_at": snapshot_at, "similar_to": similar_to or None,
                "similarity_mode": ("semantic" if query_semantics == "available" else "lexical_fallback") if similar_to else None,
                 "candidate_limit": SEARCH_CANDIDATE_LIMIT, "candidate_window_limited": (len(ranks) >= SEARCH_CANDIDATE_LIMIT or
                     (scoped_vector_ids is not None and len(scoped_vector_ids) >= SEARCH_CANDIDATE_LIMIT)),
                "semantic_query": query_semantics, "semantic_corpus": corpus_status,
                "query_embedding_cache": query_cache,
                "local_cache": {"text_hits": text_hits, "text_misses": text_misses,
                                "card_hits": card_hits, "card_misses": card_misses},
                "attachment_extraction": {"enabled": self.attachment_enabled,
                                           **reader.attachment_status()},
                "mantis": self.remote_status, "silent_changes": "Newly visible sources without updated_at require an issue refresh",
                "index": {"issues": snapshot["issues"], "embedding_backlog": snapshot["embedding_backlog"],
                          "projects": len(snapshot["projects"]), "projects_pending": sum(p["status"] not in {"current", "access_removed"} for p in snapshot["projects"])},
                "timing_ms": timings, "output_char_limit": 12000}
        if project_scope is not None:
            indexed_projects = {p['id'] for p in snapshot['projects'] if p['status'] != 'access_removed'}
            result['project_scope'] = {'project_ids': list(project_scope),
                                       'unindexed_project_ids': sorted(set(project_scope) - indexed_projects),
                                       'pending_project_ids': sorted(p['id'] for p in snapshot['projects']
                                                                     if p['id'] in project_scope and p['status'] != 'current')}
        for entry in groups[:limit]:
            result["issues"].append(entry)
            # Reserve space for the cursor; even an unfiltered request remains
            # bounded. Page advance uses emitted cards, not the requested limit.
            if len(encode(result)) > 11600:
                result["issues"].pop()
                if not result["issues"]:
                    raise ValueError("One result exceeds the compact output budget; narrow the query or read its exact issue ID")
                break
        checkpoint("output")
        emitted = len(result["issues"])
        with self.search_cursor_lock:
            if session_id:
                session = self.search_cursors.get(session_id)
                if not session or session["identity"] != identity or session["step"] != step:
                    raise ValueError("Search cursor expired or advanced; restart without cursor")
            if len(groups) > emitted:
                if not session_id:
                    session_id = uuid.uuid4().hex
                    session = {"identity": identity, "step": 0, "seen": set(), "touched": time.monotonic()}
                    self.search_cursors[session_id] = session
                session["seen"].update(entry["id"] for entry in result["issues"])
                session["step"] += 1
                session["touched"] = time.monotonic()
                self.search_cursors.move_to_end(session_id)
                while len(self.search_cursors) > SEARCH_CURSOR_CAPACITY:
                    self.search_cursors.popitem(last=False)
                result["next_cursor"] = base64.urlsafe_b64encode(encode({"query": identity,
                    "session": session_id, "step": session["step"]}).encode()).decode()
            elif session_id:
                del self.search_cursors[session_id]
        timings["total"] = round((time.monotonic() - search_started) * 1000, 2)
        return result
