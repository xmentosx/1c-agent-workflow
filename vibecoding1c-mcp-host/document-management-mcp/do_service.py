"""Synchronization, extraction and retrieval for one configured 1C:DO source."""
from __future__ import annotations

import base64
import hashlib
import json
import math
import sqlite3
import threading
import time
from collections import OrderedDict
from concurrent.futures import Future
from datetime import datetime, timedelta, timezone
from urllib.error import URLError
from urllib.request import Request, build_opener

import do_fragment
from do_extract import FORMATS, MAX_FILE_BYTES, extract
from do_figures import illustration
from do_source import DMService, NoRedirect, SourceDenied, SourceError, link_id
from do_store import Store, now, pack_vector

MODEL = "qwen/qwen3-embedding-8b"
QUERY_CACHE_SIZE = 256
QUERY_CACHE_TTL_SECONDS = 24 * 60 * 60


class EmbeddingError(Exception):
    pass


class Embeddings:
    def __init__(self, token, timeout=20):
        self.token = token
        self.timeout = timeout
        self.opener = build_opener(NoRedirect())
        self._query_lock = threading.Lock()
        self._query_cache = OrderedDict()
        self._query_pending = {}

    def vectors(self, texts):
        body = json.dumps({"model": MODEL, "input": texts, "encoding_format": "float"}).encode("utf-8")
        request = Request("https://openrouter.ai/api/v1/embeddings", data=body,
                          headers={"Authorization": f"Bearer {self.token}", "Content-Type": "application/json"})
        try:
            with self.opener.open(request, timeout=self.timeout) as response:
                raw = response.read(12_000_001)
            if len(raw) > 12_000_000:
                raise ValueError
            result = sorted(json.loads(raw)["data"], key=lambda item: item["index"])
            if [r["index"] for r in result] != list(range(len(texts))):
                raise ValueError
            return [self.normalize(r["embedding"]) for r in result]
        except (URLError, OSError, TypeError, IndexError, KeyError, ValueError, OverflowError):
            raise EmbeddingError("embedding_unavailable") from None

    @staticmethod
    def normalize(vector):
        if len(vector) != 4096:
            raise ValueError
        norm = math.sqrt(sum(x * x for x in vector))
        if not math.isfinite(norm) or norm == 0:
            raise ValueError
        return pack_vector([x / norm for x in vector])

    def query(self, query):
        text = "Instruct: Given a question, retrieve relevant passages in internal documents.\nQuery: " + query
        key = hashlib.sha256(f"{MODEL}\0{text}".encode("utf-8")).digest()
        with self._query_lock:
            cached = self._query_cache.pop(key, None)
            if cached is not None and cached[0] > time.monotonic():
                self._query_cache[key] = cached
                return cached[1]
            pending = self._query_pending.get(key)
            owner = pending is None
            if owner:
                pending = Future()
                self._query_pending[key] = pending
        if not owner:
            return pending.result()

        try:
            vector = self.vectors([text])[0]
        except BaseException as exc:
            with self._query_lock:
                self._query_pending.pop(key)
                pending.set_exception(exc)
            raise

        with self._query_lock:
            self._query_cache[key] = (time.monotonic() + QUERY_CACHE_TTL_SECONDS, vector)
            if len(self._query_cache) > QUERY_CACHE_SIZE:
                self._query_cache.popitem(last=False)
            self._query_pending.pop(key)
            pending.set_result(vector)
        return vector


class Paths:
    def __init__(self, folders):
        self.folders = folders
        self.cache = {None: ([], True)}

    def find(self, folder):
        cached = self.cache.get(folder)
        if cached is not None:
            return cached
        suffix = []
        current = folder
        visited = set()
        while current and current not in visited and current in self.folders:
            if current in self.cache:
                prefix, complete = self.cache[current]
                self.cache[folder] = (prefix + suffix[::-1], complete)
                return self.cache[folder]
            item = self.folders[current]
            suffix.append(item.name)
            visited.add(current)
            current = item.parent
        self.cache[folder] = (suffix[::-1], current is None)
        return self.cache[folder]


def cursor_dump(values):
    return base64.urlsafe_b64encode(json.dumps(values).encode()).decode().rstrip("=")


def cursor_load(cursor):
    if not cursor or len(cursor) > 1024:
        raise ValueError("invalid_cursor")
    try:
        return json.loads(base64.b64decode(cursor + "=" * (-len(cursor) % 4), altchars=b"-_", validate=True))
    except (ValueError, UnicodeError):
        raise ValueError("invalid_cursor") from None


def load_config(path):
    with open(path, encoding="utf-8-sig") as file:
        data = json.load(file)
    for field in ("publication", "username", "password", "openrouter_key"):
        if not isinstance(data.get(field), str) or not data[field].strip():
            raise ValueError("missing_" + field)
    mode = data.get("access_mode", "token")
    token = data.get("client_token")
    if mode == "token":
        if (not isinstance(token, str) or len(token) < 24 or not token.isascii()
                or any(c.isspace() for c in token)):
            raise ValueError("invalid_client_token")
    elif mode == "corporate_network":
        if token is not None:
            raise ValueError("remove_client_token_for_corporate_network")
    else:
        raise ValueError("invalid_access_mode")
    data["client_token"] = token
    for field, default, minimum, maximum in (
        ("sync_interval_seconds", 300, 10, 900), ("source_timeout_seconds", 15, 2, 60),
        ("source_list_limit", 2000, 10, 20000),
    ):
        value = data.get(field, default)
        if type(value) is not int or not minimum <= value <= maximum:
            raise ValueError("invalid_" + field)
        data[field] = value
    return data


class Service:
    def __init__(self, source, store, embeddings, extract_text=extract):
        self.source = source
        self.store = store
        self.embeddings = embeddings
        self.extract_text = extract_text
        self.sync_lock = threading.Lock()
        self.embedding_state = "waiting"

    @classmethod
    def from_config(cls, config, index_path):
        source = DMService(config["publication"], config["username"], config["password"],
                           timeout=config["source_timeout_seconds"], list_limit=config["source_list_limit"])
        identity = hashlib.sha256(f"{source.publication}\0{config['username']}".encode()).hexdigest()
        try:
            store = Store(index_path, identity)
        except (sqlite3.DatabaseError, ValueError):
            store = None
        return cls(source, store, Embeddings(config["openrouter_key"]))

    def card_batch(self, ids):
        try:
            cards = self.source.cards(ids)
            if cards.keys() != set(ids):
                raise SourceError("incomplete_card_batch")
            return cards
        except SourceDenied:
            if len(ids) == 1:
                return {}
            midpoint = len(ids) // 2
            return self.card_batch(ids[:midpoint]) | self.card_batch(ids[midpoint:])

    def synchronize(self):
        if self.store is None or not self.sync_lock.acquire(blocking=False):
            return False
        attempted = now()
        try:
            ids = list(self.source.document_ids())
            paths = Paths(self.source.folders())
            cards = {}
            files = {}
            for start in range(0, len(ids), 20):
                for key, card in self.card_batch(ids[start:start + 20]).items():
                    if card.deleted:
                        continue
                    attachments = self.source.files(card)
                    cards[key] = (card, *paths.find(card.folder))
                    for file_id, file in attachments.items():
                        if file_id in files:
                            raise SourceError("duplicate_source_file")
                        files[file_id] = (key, file)
            self.store.apply(cards, files, attempted)
            return True
        except SourceError as exc:
            self.store.observe_failure(attempted, str(exc))
            return False
        finally:
            self.sync_lock.release()

    def extract_batch(self):
        if self.store is None:
            return False
        pending = self.store.pending_files(8)
        for file in pending:
            if not self.store.current_file(file.id, file.revision):
                continue
            try:
                raw = self.source.download(file, MAX_FILE_BYTES)
                extracted = self.extract_text(file.extension, raw)
                self.store.save_text(file, extracted)
            except SourceError:
                until = datetime.now(timezone.utc) + timedelta(seconds=30)
                self.store.defer(file, until.isoformat())
        return bool(pending)

    def embed_batch(self):
        if self.store is None:
            return False
        entries = self.store.pending_vectors(16)
        if not entries:
            return False
        batches = {}
        for entry, text in entries:
            key = hashlib.sha256(text.encode("utf-8")).hexdigest()
            if key not in batches:
                batches[key] = (text, [])
            batches[key][1].append(entry)
        vectors = self.store.cached_vectors(list(batches))
        missing = [key for key in batches if key not in vectors]
        try:
            if missing:
                vectors.update(zip(missing, self.embeddings.vectors([batches[key][0] for key in missing])))
            self.store.save_vectors([(entry, key, data) for key, data in vectors.items()
                                     for entry in batches[key][1]])
            self.embedding_state = "ready"
            return True
        except EmbeddingError:
            self.embedding_state = "unavailable"
            return False

    def status(self):
        if self.store is None:
            return {"index_ready": False, "source_state": "index_rebuild_required", "stale": False,
                    "last_attempt": None, "last_successful_sync": None, "documents": 0, "files": {},
                    "semantic": {"ready_segments": 0, "total_segments": 0, "complete": False,
                                 "provider": self.embedding_state}, "sync_running": False}
        status = self.store.status()
        status["sync_running"] = self.sync_lock.locked()
        status["semantic"]["provider"] = self.embedding_state
        return status

    def search(self, query, mode="meaning", limit=10, offset=0):
        if not query.strip() or len(query) > 1024:
            raise ValueError("invalid_search_query")
        if mode not in ("meaning", "exact") or not 1 <= limit <= 15 or not 0 <= offset < 400:
            raise ValueError("invalid_search_parameters")
        if self.store is None:
            return {**self.status(), "requested_mode": mode, "mode": "exact",
                    "results": [], "next_offset": None}
        vector = None
        if mode == "meaning" and self.store.has_search_vectors():
            try:
                vector = self.embeddings.query(query)
            except EmbeddingError:
                self.embedding_state = "unavailable"
        results, next_offset, status = self.store.search(query, vector, offset, limit)
        using_vectors = vector is not None and status["semantic"]["ready_segments"] > 0
        return {"requested_mode": mode, "mode": "meaning" if using_vectors else "exact",
                "last_successful_sync": status["last_successful_sync"], "stale": status["stale"],
                "source_state": status["source_state"], "index_ready": status["index_ready"],
                "semantic": {**status["semantic"], "provider": self.embedding_state}, "results": results,
                "next_offset": next_offset}

    def read(self, navigation_link, file_id=None, cursor=None, fragment=None, text_anchor=None):
        key = link_id(navigation_link, self.source.publication)
        if ((fragment is not None and (file_id is None or cursor is not None))
                or (text_anchor is not None and (fragment is None or len(text_anchor) > 500
                                                 or not text_anchor.strip()))):
            raise ValueError("invalid_fragment")
        try:
            card = self.source.cards([key]).get(key)
            if card is None or card.deleted:
                return {"status": "not_available"}
            attachments = self.source.files(card)
            path, complete = Paths(self.source.folders()).find(card.folder)
            response = {"status": "ready", "document": card.name, "navigation_link": card.link,
                        "folder_path": path, "folder_path_complete": complete}
            if file_id is None:
                offset = 0
                if cursor is not None:
                    saved = cursor_load(cursor)
                    if (not isinstance(saved, list) or len(saved) != 4 or saved[:3] != [key, None, "files"]
                            or type(saved[3]) is not int or saved[3] < 0):
                        raise ValueError("invalid_cursor")
                    offset = saved[3]
                ordered = sorted(attachments.values(), key=lambda item: (item.name.casefold(), item.id))
                next_offset = offset + 40
                return {**response, "files": [
                    {"file_id": file.id, "file": file.name, "format": file.extension,
                     "size": file.size, "availability": (
                         "unsupported" if file.extension not in FORMATS else
                         "too_large" if file.size > MAX_FILE_BYTES else "available")}
                    for file in ordered[offset:next_offset]
                ], "next_cursor": (cursor_dump([key, None, "files", next_offset])
                                   if next_offset < len(ordered) else None)}
            file = attachments.get(file_id)
            if file is None:
                return {"status": "not_available"}
            location = checksum = None
            if fragment is not None:
                revision, location, checksum = do_fragment.parse(fragment, key, file_id)
                if revision != file.revision:
                    return {"status": "file_changed"}
            offset = 0
            if cursor is not None:
                saved = cursor_load(cursor)
                if (not isinstance(saved, list) or len(saved) != 4
                        or saved[:2] != [key, file_id] or type(saved[3]) is not int
                        or not 0 <= saved[3] < 3000):
                    raise ValueError("invalid_cursor")
                if saved[2] != file.revision:
                    return {"status": "file_changed"}
                offset = saved[3]
            original = None
            if file.extension not in FORMATS:
                parsed = {"status": "unsupported", "segments": []}
            elif file.size > MAX_FILE_BYTES:
                parsed = {"status": "too_large", "segments": []}
            else:
                original = self.source.download(file, MAX_FILE_BYTES)
                parsed = self.extract_text(file.extension, original)
            response.update(file_id=file_id, file=file.name, extraction_status=parsed["status"])
            if fragment is not None:
                return self.read_fragment(response, file, original, parsed["segments"], location,
                                          checksum, text_anchor)
            next_offset = offset + 8
            segments = parsed["segments"][offset:next_offset]
            if file.extension in do_fragment.FORMATS:
                segments = [{**part, "fragment": do_fragment.reference(key, file_id, file.revision, part)}
                            for part in segments]
            return {**response, "segments": segments,
                    "next_cursor": (cursor_dump([key, file_id, file.revision, next_offset])
                                    if next_offset < len(parsed["segments"]) else None)}
        except SourceDenied:
            return {"status": "not_available"}
        except SourceError as exc:
            return {"status": str(exc)}

    @staticmethod
    def read_fragment(response, file, original, segments, location, checksum, text_anchor):
        response.update(location=location, segments=[], next_cursor=None)
        if file.extension not in do_fragment.FORMATS:
            return {**response, "illustration_status": "unsupported_format"}
        if not segments:
            return {**response, "illustration_status": response["extraction_status"]}
        matches = [part for part in segments if part["location"] == location
                   and do_fragment.digest(part["text"]) == checksum]
        if len(matches) != 1:
            return {**response, "illustration_status": "fragment_not_unique" if matches else "fragment_not_found"}
        part = matches[0]
        response["segments"] = [part]
        anchor = text_anchor or part["text"]
        if text_anchor is None and (file.extension == "pdf"
                                    or sum(p["location"] == location for p in segments) > 1):
            return {**response, "illustration_status": "anchor_required"}
        needle = do_fragment.normalized(anchor)
        current = do_fragment.normalized(part["text"])
        start = current.find(needle)
        if not needle or start < 0 or current.find(needle, start + 1) >= 0:
            return {**response, "illustration_status": "anchor_not_unique" if start >= 0 else "anchor_not_found"}
        status, figure = illustration(file.extension, original, location, anchor)
        response["illustration_status"] = status
        if figure is not None:
            identifier = do_fragment.digest(json.dumps([file.id, file.revision, figure["data"]]))[:24]
            response["illustration"] = {
                **figure, "figure_id": identifier, "content_index": 1, "mime_type": "image/png",
                "file_id": file.id, "revision": file.revision, "navigation_link": response["navigation_link"],
                "location": location, "text_anchor": anchor,
            }
        return response
