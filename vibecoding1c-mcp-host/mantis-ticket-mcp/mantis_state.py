"""The Mantis service's durable state. No dependency on another MCP owner."""
from __future__ import annotations

import hashlib
import html
import inspect
import json
import logging
import os
import re
import sqlite3
import threading
import time
import weakref
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path

from mantis_extract import PARSER_VERSION, SUPPORTED, extension


SCHEMA_VERSION = 1
PROFILE = "qwen/qwen3-embedding-8b:4096:chars1800-overlap180-v1"
OWNER = "itl-mantis-ticket-state-v1"
PRIVATE_PROJECT = 50
REHYDRATE_ATTACHMENT_QUERY = (
    "SELECT e.*,i.data FROM attachment_extracts e JOIN issues i ON i.id=e.issue_id "
    "WHERE e.status IN ('ready','partial') AND e.segments<>'[]' AND NOT EXISTS "
    "(SELECT 1 FROM fragments f INDEXED BY fragments_issue "
    "WHERE f.issue_id=e.issue_id AND f.file_id=e.file_id AND f.kind='attachment_content') LIMIT 1")


def is_link(path):
    return path.is_symlink() or getattr(path, "is_junction", lambda: False)()


def encode(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def digest(value):
    return hashlib.sha256(encode(value).encode("utf-8")).hexdigest()


def object_id(value):
    return int(value.get("id", 0) if isinstance(value, dict) else value or 0)


def timestamp(value):
    if not value:
        return 0.0
    if isinstance(value, (float, int)):
        return float(value)
    parsed = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("Mantis timestamp must include its server timezone")
    return parsed.timestamp()


def clean_issue(issue):
    """Retain API source text/metadata, never attachment bytes or extracted text."""
    result = json.loads(encode(issue))
    for owner in [result] + result.get("notes", []):
        for key in ("attachments", "files"):
            if key in owner:
                owner[key] = [{k: v for k, v in f.items() if k in {
                    "id", "filename", "name", "size", "content_type", "file_type",
                    "created_at", "reporter", "bugnote_id", "note_id"}}
                    for f in owner[key]]
    return result


def sources(issue, *, include_attachments=True):
    issue_id = int(issue["id"])
    for name in ("summary", "description", "steps_to_reproduce", "additional_information"):
        if issue.get(name):
            yield f"{issue_id}:{name}", name, 0, 0, str(issue[name])
    for note in issue.get("notes") or []:
        if note.get("text"):
            yield f"{issue_id}:note:{note['id']}", "comment", int(note["id"]), 0, str(note["text"])
    if include_attachments:
        yield from attachment_sources(issue)


def attachment_sources(issue):
    issue_id = int(issue["id"])
    seen = set()
    # Notes first: the same file can also appear in the issue attachment list.
    for owner in (issue.get("notes") or []) + [issue]:
        note_id = int(owner["id"]) if owner is not issue else 0
        for file in (owner.get("attachments") or []) + (owner.get("files") or []):
            file_id = int(file["id"])
            if file_id not in seen:
                seen.add(file_id)
                parent = note_id or object_id(file.get("bugnote_id") or file.get("note_id"))
                yield f"{issue_id}:file:{file_id}", "filename", parent, file_id, str(file.get("filename") or file.get("name") or "")


def source_fragments(issue_id, sources):
    for source, kind, note, file, text in sources:
        plain = text if kind == "filename" else html.unescape(text)
        for index, start in enumerate(range(0, len(plain), 1620)):
            fragment = plain[start:start + 1800]
            yield (f"{source}:{index}", issue_id, kind, note, file,
                   text if kind == "filename" else source, fragment, fragment.casefold(),
                   digest([PROFILE, fragment]))


def file_descriptors(issue):
    """Visible Mantis file IDs are immutable source identities; metadata detects replacement."""
    result = {}
    for owner in (issue.get("notes") or []) + [issue]:
        parent = int(owner["id"]) if owner is not issue else 0
        for file in (owner.get("attachments") or []) + (owner.get("files") or []):
            file_id = int(file["id"])
            if file_id in result:
                continue
            name = str(file.get("filename") or file.get("name") or "")
            note_id = parent or object_id(file.get("bugnote_id") or file.get("note_id"))
            descriptor = digest([PARSER_VERSION, file_id, note_id, name, file.get("size"),
                                 file.get("created_at"), file.get("content_type") or file.get("file_type")])
            result[file_id] = {"descriptor": descriptor, "filename": name, "note_id": note_id,
                               "size": int(file.get("size") or 0)}
    return result


@dataclass(frozen=True)
class SearchLookup:
    connection: sqlite3.Connection
    owner: State
    revision: int
    epoch: int
    schema: int


class _LookupCursor(sqlite3.Cursor):
    def execute(self, sql, parameters=()):
        self.connection._before_lookup_sql(sql)
        return super().execute(sql, parameters)

    def executemany(self, sql, parameters):
        self.connection._before_lookup_sql(sql)
        return super().executemany(sql, parameters)

    def executescript(self, script):
        self.connection._before_lookup_sql(script, script=True)
        return super().executescript(script)


class _LookupConnection(sqlite3.Connection):
    def _before_lookup_sql(self, sql, *, script=False):
        reference = getattr(self, '_lookup_owner', None)
        owner = reference() if reference is not None else None
        if owner is not None:
            owner._before_lookup_sql(sql, script=script)

    def cursor(self, factory=None):
        if factory is not None:
            # Preserve custom cursor behavior, but do not attest its unknown
            # future writes with the optional identity hint.
            self._before_lookup_sql('', script=True)
        return super().cursor(_LookupCursor if factory is None else factory)

    def execute(self, sql, parameters=()):
        return self.cursor().execute(sql, parameters)

    def executemany(self, sql, parameters):
        return self.cursor().executemany(sql, parameters)

    def executescript(self, script):
        return self.cursor().executescript(script)


class State:
    def __init__(self, root: Path, attachments: Path, clock=time.time):
        self.root = Path(root).resolve()
        self.attachments = Path(attachments).resolve()
        self.root.mkdir(parents=True, exist_ok=True)
        marker = self.root / "owner.json"
        if marker.exists():
            if json.loads(marker.read_text(encoding="utf-8")).get("owner") != OWNER:
                raise RuntimeError("State directory belongs to another owner; configure a separate empty Mantis statePath")
        elif any(p.name != "owner.lock" for p in self.root.iterdir()):
            raise RuntimeError("Unrecognized non-empty state directory; configure a separate empty Mantis statePath")
        self.clock = clock
        self.lock = threading.RLock()
        self._lookup_ready = self._lookup_trusted = self._lookup_statement = False
        self._lookup_changes = self._lookup_epoch = self._lookup_writes = 0
        self._lookup_statement_thread = None
        self._lookup_cache = None
        self.owner_file = (self.root / "owner.lock").open("a+b")
        self.owner_file.seek(0)
        try:
            if os.name == "nt":
                import msvcrt
                if self.owner_file.read(1) == b"":
                    self.owner_file.write(b"0")
                    self.owner_file.flush()
                self.owner_file.seek(0)
                msvcrt.locking(self.owner_file.fileno(), msvcrt.LK_NBLCK, 1)
            else:
                import fcntl
                fcntl.flock(self.owner_file.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as exc:
            self.owner_file.close()
            raise RuntimeError("Mantis state already has an owner; stop that Mantis instance before reusing its volume") from exc
        try:
            if not marker.exists():
                marker.write_text(encode({"owner": OWNER}), encoding="utf-8")
            existing_database = (self.root / "mantis.sqlite").exists()
            self.db = sqlite3.connect(str(self.root / "mantis.sqlite"), check_same_thread=False,
                                      isolation_level=None, timeout=10, factory=_LookupConnection)
            self.db._lookup_owner = weakref.ref(self)
            self.db.row_factory = sqlite3.Row
            version = self.db.execute("PRAGMA user_version").fetchone()[0]
            if version not in (0, SCHEMA_VERSION):
                raise RuntimeError(f"Unsupported Mantis state schema {version}; use the matching binary and preserve this journal/revocation volume")
            self.db.executescript("""
                PRAGMA journal_mode=DELETE;
                PRAGMA secure_delete=ON;
                PRAGMA foreign_keys=ON;
                CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                INSERT OR IGNORE INTO meta VALUES('revision','0');
                INSERT OR IGNORE INTO meta(key,value) SELECT 'source_revision',value FROM meta WHERE key='revision';
                UPDATE meta SET value=(SELECT value FROM meta WHERE key='revision')
                    WHERE key='source_revision' AND CAST(value AS INTEGER)<
                        (SELECT CAST(value AS INTEGER) FROM meta WHERE key='revision');
                CREATE TABLE IF NOT EXISTS projects(id INTEGER PRIMARY KEY, data TEXT NOT NULL,
                    checkpoint REAL NOT NULL DEFAULT 0, import_page INTEGER NOT NULL DEFAULT 1,
                    import_start REAL NOT NULL DEFAULT 0, status TEXT NOT NULL DEFAULT 'initializing',
                    import_verify INTEGER NOT NULL DEFAULT 0, import_digest TEXT NOT NULL DEFAULT '',
                    previous_digest TEXT NOT NULL DEFAULT '',
                    verified REAL NOT NULL DEFAULT 0, error TEXT NOT NULL DEFAULT '');
                CREATE TABLE IF NOT EXISTS issues(id INTEGER PRIMARY KEY, project_id INTEGER NOT NULL,
                    modified REAL NOT NULL, data TEXT NOT NULL, hash TEXT NOT NULL, etag TEXT NOT NULL,
                    verified REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS fragments(id TEXT PRIMARY KEY, issue_id INTEGER NOT NULL,
                    kind TEXT NOT NULL, note_id INTEGER NOT NULL, file_id INTEGER NOT NULL,
                    source TEXT NOT NULL, text TEXT NOT NULL, folded TEXT NOT NULL, version TEXT NOT NULL,
                    vector_version TEXT NOT NULL DEFAULT '', vector_id TEXT NOT NULL DEFAULT '');
                CREATE INDEX IF NOT EXISTS fragments_issue ON fragments(issue_id);
                CREATE INDEX IF NOT EXISTS fragments_kind ON fragments(kind);
                CREATE INDEX IF NOT EXISTS fragments_filename_lookup ON fragments(folded,id) WHERE kind='filename';
                CREATE INDEX IF NOT EXISTS fragments_filename_scope ON fragments(folded,id,issue_id) WHERE kind='filename';
                CREATE INDEX IF NOT EXISTS fragments_vector ON fragments(vector_id);
                CREATE INDEX IF NOT EXISTS fragments_ready_vector ON fragments(vector_id)
                    WHERE vector_id<>'' AND vector_version=version;
                CREATE INDEX IF NOT EXISTS fragments_pending ON fragments(id) WHERE version<>vector_version;
                CREATE INDEX IF NOT EXISTS issues_search ON issues(id,hash,verified);
                CREATE INDEX IF NOT EXISTS issues_search_scope ON issues(id,hash,verified,project_id);
                CREATE INDEX IF NOT EXISTS issues_modified ON issues(modified DESC,id);
                CREATE INDEX IF NOT EXISTS issues_project_search ON issues(project_id,modified DESC,id);
                CREATE INDEX IF NOT EXISTS fragments_search_owner ON fragments(id,issue_id);
                CREATE INDEX IF NOT EXISTS fragments_search_card ON fragments(id,issue_id,version,kind);
                -- Opt-in for new readers; old exact-ID selectors keep their
                -- original fragment row order. Every valid TEXT kind qualifies.
                CREATE INDEX IF NOT EXISTS fragments_search_issue ON fragments(issue_id,kind,id) WHERE kind>='';
                CREATE VIRTUAL TABLE IF NOT EXISTS search_text USING fts5(id UNINDEXED, text, tokenize='unicode61');
                CREATE TABLE IF NOT EXISTS vector_deletes(id TEXT PRIMARY KEY);
                CREATE TABLE IF NOT EXISTS embedding_spool(fragment_id TEXT PRIMARY KEY,
                    version TEXT NOT NULL, vector BLOB NOT NULL, created REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS cache_deletes(issue_id INTEGER NOT NULL, file_id INTEGER NOT NULL,
                    PRIMARY KEY(issue_id,file_id));
                CREATE TABLE IF NOT EXISTS tombstones(issue_id INTEGER PRIMARY KEY, project_id INTEGER,
                    created REAL NOT NULL, cleanup INTEGER NOT NULL DEFAULT 1);
                CREATE TABLE IF NOT EXISTS project_revocations(project_id INTEGER PRIMARY KEY, created REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS operations(id TEXT PRIMARY KEY, actor TEXT NOT NULL,
                    issue_id INTEGER NOT NULL DEFAULT 0, project_id INTEGER NOT NULL DEFAULT 0,
                    payload_hash TEXT NOT NULL, payload TEXT NOT NULL, status TEXT NOT NULL,
                    steps TEXT NOT NULL, created REAL NOT NULL, updated REAL NOT NULL,
                    cancel_requested INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE IF NOT EXISTS uploads(file_id INTEGER PRIMARY KEY, issue_id INTEGER NOT NULL,
                    sha256 TEXT NOT NULL, operation_id TEXT NOT NULL, created REAL NOT NULL,
                    replaced_by INTEGER NOT NULL DEFAULT 0);
                CREATE TABLE IF NOT EXISTS audit(id INTEGER PRIMARY KEY, actor TEXT NOT NULL,
                    action TEXT NOT NULL, object_id TEXT NOT NULL, outcome TEXT NOT NULL, created REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS charges(id TEXT PRIMARY KEY, month TEXT NOT NULL,
                    reserved REAL NOT NULL, actual REAL, status TEXT NOT NULL, created REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS catalog(key TEXT PRIMARY KEY, data TEXT NOT NULL, verified REAL NOT NULL);
                CREATE TABLE IF NOT EXISTS delta_progress(project_id INTEGER NOT NULL, issue_id INTEGER NOT NULL,
                    modified REAL NOT NULL, signature TEXT NOT NULL, PRIMARY KEY(project_id,issue_id));
                CREATE TABLE IF NOT EXISTS attachment_extracts(issue_id INTEGER NOT NULL, file_id INTEGER NOT NULL,
                    descriptor TEXT NOT NULL, status TEXT NOT NULL, content_hash TEXT NOT NULL DEFAULT '',
                    segments TEXT NOT NULL DEFAULT '[]', error TEXT NOT NULL DEFAULT '',
                    retry_at REAL NOT NULL DEFAULT 0, updated REAL NOT NULL,
                    PRIMARY KEY(issue_id,file_id));
                CREATE INDEX IF NOT EXISTS attachment_extracts_work ON attachment_extracts(status,retry_at);
            """)
            self.db.execute(f"PRAGMA user_version={SCHEMA_VERSION}")
            # This is the sole profile in v1. Never silently rebuild a changed model.
            row = self.one("SELECT value FROM meta WHERE key='profile'")
            if row and row["value"] != PROFILE:
                raise RuntimeError("Mantis embedding profile differs; explicit index migration is required (keep journal and revocations)")
            self.run("INSERT OR IGNORE INTO meta VALUES('profile',?)", (PROFILE,))
            # An older index has no durable pause bit. Upgrading it starts paused
            # so a restarted worker cannot grow the disk before qualification.
            self.run("INSERT OR IGNORE INTO meta VALUES('index_paused',?)", ("1" if existing_database else "0",))
            # Rebuildable connection-local lookup, never durable authority or
            # a format migration. FTS5's UNINDEXED id otherwise scans all text
            # under a source transaction and blocks unrelated audit/readers.
            # TEMP changes share the SAME SQL rollback as the canonical FTS
            # insert/delete. Old binaries reopen the unchanged main database.
            self.db.executescript("""
                -- No affinity: preserve the native type of private legacy IDs.
                CREATE TEMP TABLE mantis_search_rowids(fts_rowid INTEGER PRIMARY KEY, fragment_id NOT NULL);
                CREATE INDEX temp.mantis_search_fragment ON mantis_search_rowids(fragment_id);
                INSERT INTO temp.mantis_search_rowids SELECT rowid,id FROM main.search_text;
            """)
            self._lookup_changes = self.db.total_changes
            self._lookup_schema = self.db.execute('PRAGMA schema_version').fetchone()[0]
            self._lookup_temp_schema = self.db.execute('PRAGMA temp.schema_version').fetchone()[0]
            # The optimized native rowid/rank plan is qualified for canonical
            # TEXT IDs. Other native types keep the original FTS rank path.
            self._lookup_trusted = (not self.one("SELECT 1 FROM sqlite_schema WHERE type='trigger' LIMIT 1") and
                                   not self.one("SELECT 1 FROM temp.mantis_search_rowids WHERE typeof(fragment_id)<>'text' LIMIT 1"))
            self._lookup_ready = True
            # Reconcile a v1 volume before starting search or embedding workers.
            for row in self.all("SELECT DISTINCT project_id FROM issues"):
                if not self.indexes_attachments(row["project_id"]):
                    with self.transaction():
                        self._remove_project_attachments(row["project_id"])
            if self._lookup_trusted:
                initial = self.search_lookup_snapshot()
                if initial is not None:
                    initial.connection.close()
        except Exception:
            self._lookup_cache = None
            if hasattr(self, "db"):
                self.db.close()
            self.owner_file.close()
            raise

    def close(self):
        with self.lock:
            self._lookup_trusted = False
            self._lookup_epoch += 1
            self._lookup_cache = None
            self.db.close()
            self.owner_file.close()

    @contextmanager
    def transaction(self):
        with self.lock:
            self._notice_unowned_lookup_changes()
            started = time.monotonic()
            caller = inspect.currentframe().f_back.f_code.co_name
            self.db.execute("BEGIN IMMEDIATE")
            try:
                yield
                self._notice_unowned_lookup_changes()
                self._lookup_statement = True
                self.db.execute("COMMIT")
            except BaseException:
                # SQLITE_FULL/IOERR can already have rolled the transaction back.
                # A secondary rollback failure must never hide the original cause.
                if self.db.in_transaction:
                    try:
                        self._lookup_statement = True
                        self.db.execute("ROLLBACK")
                    except sqlite3.Error:
                        logging.getLogger(__name__).error("Mantis transaction rollback failed")
                raise
            finally:
                self._lookup_changes = getattr(self.db, 'total_changes', None)
                self._lookup_statement = False
                elapsed = time.monotonic() - started
                if elapsed > 10:
                    logging.getLogger(__name__).warning(
                        "Mantis state transaction latency: caller=%s held=%.3fs", caller, elapsed)

    def run(self, sql, args=()):
        with self.lock:
            self._notice_unowned_lookup_changes()
            self._lookup_statement = True
            self._lookup_statement_thread = threading.get_ident()
            try:
                return self.db.execute(sql, args)
            finally:
                self._lookup_changes = getattr(self.db, 'total_changes', None)
                self._lookup_statement = False
                self._lookup_statement_thread = None

    def _before_lookup_sql(self, sql, *, script=False):
        # Observe default connection AND cursor writes before SQLite starts
        # them. A raw cursor can otherwise change FTS while another thread's
        # owned audit masks the total_changes gap and later publishes its count.
        if not self._lookup_ready:
            return
        owned = self._lookup_statement and self._lookup_statement_thread == threading.get_ident()
        first = sql.lstrip().split(None, 1)[0].upper() if sql.strip() else ''
        if not script and first in {'SELECT', 'EXPLAIN', 'PRAGMA', 'BEGIN', 'COMMIT',
                                     'END', 'ROLLBACK', 'SAVEPOINT', 'RELEASE'}:
            return
        sensitive = any(name in sql.lower() for name in ('search_text', 'mantis_search_rowids'))
        if script or not owned or sensitive:
            self._lookup_epoch += 1
            if script or not owned or not self._lookup_writes:
                self._lookup_trusted = False

    def _notice_unowned_lookup_changes(self):
        # Raw/private SQL remains supported through the native FTS read path.
        # It must never authorize a cached ID after an unversioned rowid reuse.
        changes = getattr(self.db, 'total_changes', None)
        if self._lookup_ready and (changes is None or changes != self._lookup_changes):
            self._lookup_trusted = False
            self._lookup_epoch += 1
            self._lookup_changes = changes

    @contextmanager
    def _search_projection_write(self):
        with self.lock:
            self._notice_unowned_lookup_changes()
            self._lookup_writes += 1
            try:
                yield
            finally:
                self._lookup_writes -= 1

    def search_lookup_snapshot(self):
        # Retain ONE immutable copy of the existing TEMP hint. A busy audit or
        # publication need not force random native content reads when identity
        # is unchanged. Refresh only under the existing owner lock; clone only
        # from the frozen copy, BEFORE the reader's main transaction.
        cached = self._lookup_cache
        if self.lock.acquire(blocking=False):
            try:
                self._notice_unowned_lookup_changes()
                if not self._lookup_trusted or self.db.in_transaction:
                    return None
                schema = self.db.execute('PRAGMA schema_version').fetchone()[0]
                temp_schema = self.db.execute('PRAGMA temp.schema_version').fetchone()[0]
                if schema != self._lookup_schema or temp_schema != self._lookup_temp_schema:
                    self._lookup_trusted = False
                    return None
                revision = self.source_revision()
                if cached is None or cached.revision != revision or cached.epoch != self._lookup_epoch:
                    frozen = sqlite3.connect(':memory:', check_same_thread=False)
                    try:
                        self.db.backup(frozen, name='temp')
                        frozen.execute('PRAGMA query_only=ON')
                    except BaseException:
                        frozen.close()
                        raise
                    cached = SearchLookup(frozen, self, revision, self._lookup_epoch, schema)
                    self._lookup_cache = cached
            finally:
                self.lock.release()
        if cached is None or not self.search_lookup_current(cached):
            return None
        snapshot = sqlite3.connect(':memory:')
        try:
            # The local reference keeps this immutable source alive even when
            # another thread replaces the cache or closes State. Never close
            # a retained source underneath a concurrent backup.
            cached.connection.backup(snapshot)
            snapshot.execute('PRAGMA query_only=ON')
            if not self.search_lookup_current(cached):
                snapshot.close()
                return None
            return SearchLookup(snapshot, self, cached.revision, cached.epoch, cached.schema)
        except BaseException:
            snapshot.close()
            raise

    def search_lookup_current(self, lookup):
        # No lock or writer SQL here: the caller already holds a main read txn.
        # An owned audit/COMMIT can be between its changes and counter update;
        # FTS changes additionally advance the epoch BEFORE their statement.
        epoch = self._lookup_epoch
        if lookup.owner is not self or not self._lookup_trusted or lookup.epoch != epoch:
            return False
        try:
            changes_current = self._lookup_statement or getattr(self.db, 'total_changes', None) == self._lookup_changes
        except sqlite3.ProgrammingError:  # Graceful owner shutdown raced this read.
            return False
        return bool(changes_current and self._lookup_trusted and self._lookup_epoch == epoch)

    def all(self, sql, args=()):
        with self.lock:
            self._notice_unowned_lookup_changes()
            before = getattr(self.db, 'total_changes', None)
            if self._lookup_ready and 'search_text' in sql.lower():
                self._lookup_epoch += 1
            self._lookup_statement = True
            self._lookup_statement_thread = threading.get_ident()
            try:
                return [dict(row) for row in self.db.execute(sql, args).fetchall()]
            finally:
                # A canonical FTS read can flush its pending index internally.
                # Raw/private mutation through all() is never lookup authority.
                if getattr(self.db, 'total_changes', None) != before and not self._lookup_writes:
                    self._lookup_trusted = False
                self._lookup_changes = getattr(self.db, 'total_changes', None)
                self._lookup_statement = False
                self._lookup_statement_thread = None

    def one(self, sql, args=()):
        rows = self.all(sql, args)
        return rows[0] if rows else None

    def revision(self):
        return int(self.one("SELECT value FROM meta WHERE key='revision'")["value"])

    def source_revision(self):
        return int(self.one("SELECT value FROM meta WHERE key='source_revision'")["value"])

    def changed(self, *, source=True):
        self.run("UPDATE meta SET value=CAST(value AS INTEGER)+1 WHERE key IN ('revision','source_revision')"
                 if source else "UPDATE meta SET value=CAST(value AS INTEGER)+1 WHERE key='revision'")

    def maintenance_update(self, **values):
        """Additive v1 meta only; no second queue, schema or pointer format."""
        with self.lock:
            row = self.one("SELECT value FROM meta WHERE key='vector_maintenance'")
            status = json.loads(row["value"]) if row else {"version": 1, "phase": "idle", "oldest_at": None}
            status.update(values)
            self.run("INSERT OR REPLACE INTO meta VALUES('vector_maintenance',?)", (encode(status),))
            return status

    def maintenance_pending(self):
        with self.lock:
            status = self.maintenance_status()
            if status["oldest_at"] is None:
                # Existing v1 deletes have no timestamp. Tombstones retain the
                # original revoke time; for legacy vector-only debt adoption
                # starts now and is explicitly recorded, never on every retry.
                row = self.one("SELECT MIN(created) AS oldest FROM tombstones WHERE cleanup=1")
                oldest = row["oldest"] if row and row["oldest"] is not None else self.clock()
                legacy = bool((row and row["oldest"] is not None) or self.one("SELECT 1 FROM vector_deletes LIMIT 1"))
                return self.maintenance_update(oldest_at=oldest, deadline_at=oldest + 3600,
                                               phase="pending", legacy_debt_adopted=legacy)
            return status

    def queue_vector_delete(self, key):
        # Callers own the source/spool transaction: first debt time and the
        # intent commit together, including revoke during an in-flight flush.
        self.maintenance_pending()
        self.run("INSERT OR IGNORE INTO vector_deletes VALUES(?)", (key,))

    def maintenance_completed(self):
        with self.lock:
            if self.one("SELECT 1 FROM vector_deletes LIMIT 1") or self.one(
                    "SELECT 1 FROM tombstones WHERE cleanup=1 LIMIT 1"):
                return self.maintenance_status()
            return self.maintenance_update(phase="idle", oldest_at=None, deadline_at=None,
                                           reason="", candidate=None, failures=0, retry_at=None)

    def maintenance_status(self):
        row = self.one("SELECT value FROM meta WHERE key='vector_maintenance'")
        status = json.loads(row["value"]) if row else {"version": 1, "phase": "idle", "oldest_at": None}
        oldest, deadline = status.get("oldest_at"), status.get("deadline_at")
        return {**status, "age_seconds": max(0, self.clock() - oldest) if oldest is not None else 0,
                "deadline_missed": bool(deadline is not None and self.clock() > deadline),
                "continuation": ("Free capacity without deleting protected evidence; the same owner rechecks admission"
                    if status["phase"] == "deferred" else
                    "Inspect retained failure; pause and use existing compact_vectors or restart the same owner after diagnosis"
                    if status["phase"] == "failed" else "Observe the existing Mantis maintenance worker")}

    def audit(self, actor, action, target, outcome):
        started = time.monotonic()
        with self.lock:
            acquired = time.monotonic()
            self.run("INSERT INTO audit(actor,action,object_id,outcome,created) VALUES(?,?,?,?,?)",
                     (actor or "system", action, str(target), outcome, self.clock()))
            finished = time.monotonic()
        return {"audit_lock_wait": round((acquired - started) * 1000, 2),
                "audit_write": round((finished - acquired) * 1000, 2)}

    def put_catalog(self, key, data):
        self.run("INSERT OR REPLACE INTO catalog VALUES(?,?,?)", (key, encode(data), self.clock()))

    @staticmethod
    def _project_indexes_attachments(row):
        return (row is not None and row["status"] != "access_removed" and
                object_id(json.loads(row["data"]).get("view_state")) == PRIVATE_PROJECT)

    def indexes_attachments(self, project_id):
        return self._project_indexes_attachments(
            self.one("SELECT data,status FROM projects WHERE id=?", (project_id,)))

    def put_project(self, project):
        project_id = int(project["id"])
        data = encode(project)
        with self.lock:
            old = self.one("SELECT data,status FROM projects WHERE id=?", (project_id,))
            if old and old["data"] == data and old["status"] != "access_removed":
                return
            with self.transaction():
                if old:
                    self.run("UPDATE projects SET data=?,status=CASE WHEN status='access_removed' THEN 'initializing' ELSE status END WHERE id=?",
                             (data, project_id))
                else:
                    self.run("INSERT INTO projects(id,data) VALUES(?,?)", (project_id, data))
                enabled = self.indexes_attachments(project_id)
                if enabled and not self._project_indexes_attachments(old):
                    self._restore_project_attachments(project_id)
                elif not enabled and self._project_indexes_attachments(old):
                    self._remove_project_attachments(project_id)

    def _remove_project_attachments(self, project_id):
        rows = self.all("SELECT f.* FROM issues i JOIN fragments f ON f.issue_id=i.id "
                        "WHERE i.project_id=? AND f.kind IN ('filename','attachment_content')", (project_id,))
        self._remove_fragments(rows)
        extracts = self.run("DELETE FROM attachment_extracts WHERE issue_id IN "
                            "(SELECT id FROM issues WHERE project_id=?)", (project_id,))
        if rows or extracts.rowcount:
            self.changed()

    def _restore_project_attachments(self, project_id):
        restored = False
        for row in self.all("SELECT data FROM issues WHERE project_id=?", (project_id,)):
            issue = json.loads(row["data"])
            files = file_descriptors(issue)
            if files:
                self._insert_fragments(source_fragments(issue["id"], attachment_sources(issue)))
                for file_id, info in files.items():
                    self._queue_attachment(issue["id"], file_id, info["descriptor"], info["filename"])
                restored = True
        if restored:
            self.changed()

    def put_issue(self, issue, etag="", observed_at=None):
        issue = clean_issue(issue)
        issue_id, project_id = int(issue["id"]), object_id(issue["project"])
        data, version = encode(issue), digest(issue)
        with self.transaction():
            revoked = self.one("SELECT created FROM tombstones WHERE issue_id=?", (issue_id,))
            if revoked and observed_at is not None and revoked["created"] >= observed_at:
                raise RuntimeError("Access changed during the read; retry a fresh issue read")
            revoked_project = self.one("SELECT created FROM project_revocations WHERE project_id=?", (project_id,))
            project = self.one("SELECT data,status FROM projects WHERE id=?", (project_id,))
            if (project and project["status"] == "access_removed") or (revoked_project and observed_at is not None and revoked_project["created"] >= observed_at):
                raise RuntimeError("Project access changed during the read; retry after a fresh project catalog")
            index_attachments = self._project_indexes_attachments(project)
            previous = self.one("SELECT hash,CASE WHEN ? THEN NULL ELSE data END AS data FROM issues WHERE id=?",
                                (index_attachments, issue_id))
            self.run("INSERT OR REPLACE INTO issues VALUES(?,?,?,?,?,?,?)",
                     (issue_id, project_id, timestamp(issue.get("updated_at") or issue.get("last_updated")), data, version, etag, self.clock()))
            if previous and previous["hash"] == version:
                return False
            old = {row["id"]: row for row in self.all("SELECT * FROM fragments WHERE issue_id=?", (issue_id,))}
            visible = file_descriptors(issue)
            indexed = visible if index_attachments else {}
            extracted = {row["file_id"]: row for row in self.all(
                "SELECT * FROM attachment_extracts WHERE issue_id=?", (issue_id,))}
            keep = set()
            replacements = []
            removed = set()
            for row in source_fragments(issue_id, sources(issue, include_attachments=index_attachments)):
                key = row[0]
                keep.add(key)
                if key in old and old[key]["version"] == row[-1]:
                    continue
                if key in old:
                    removed.add(key)
                replacements.append(row)
            for key, row in old.items():
                if row["kind"] == "attachment_content" and row["file_id"] in indexed and \
                        row["file_id"] in extracted and extracted[row["file_id"]]["descriptor"] == indexed[row["file_id"]]["descriptor"]:
                    keep.add(key)
            removed.update(old.keys() - keep)
            previous_files = (file_descriptors(json.loads(previous["data"])) if previous and previous["data"]
                              else {row["file_id"] for row in old.values() if row["file_id"]})
            hidden = set(previous_files) - visible.keys()
            for file_id in hidden:
                self.run("INSERT OR IGNORE INTO cache_deletes VALUES(?,?)", (issue_id, file_id))
            self._remove_fragments([old[key] for key in removed])
            self._insert_fragments(replacements)
            for file_id, info in indexed.items():
                previous_extract = extracted.get(file_id)
                if not previous_extract or previous_extract["descriptor"] != info["descriptor"]:
                    self._queue_attachment(issue_id, file_id, info["descriptor"], info["filename"])
            for file_id in extracted.keys() - indexed.keys():
                self.run("DELETE FROM attachment_extracts WHERE issue_id=? AND file_id=?", (issue_id, file_id))
            visible_notes = {int(note["id"]) for note in issue.get("notes", [])}
            for upload in self.all("SELECT file_id,operation_id FROM uploads WHERE issue_id=? AND replaced_by>0", (issue_id,)):
                if upload["file_id"] in hidden:
                    # Replacing our own file is not a loss of access: only its own upload is cleaned.
                    hidden.discard(upload["file_id"])
                    self._redact_operations("id", upload["operation_id"])
            if hidden or any(row["note_id"] and row["note_id"] not in visible_notes for row in old.values()):
                # A removed private source must not survive inside write payloads.
                self._redact_operations("issue_id", issue_id)
            self.changed()
        return True

    def _insert_fragments(self, rows):
        for row in rows:
            self.run("INSERT INTO fragments(id,issue_id,kind,note_id,file_id,source,text,folded,version) VALUES(?,?,?,?,?,?,?,?,?)", row)
            self._insert_search_row(row[0], row[6])

    def _queue_attachment(self, issue_id, file_id, descriptor, filename):
        status = "pending" if extension(filename) in SUPPORTED else "unsupported"
        self.run("INSERT OR REPLACE INTO attachment_extracts"
                 "(issue_id,file_id,descriptor,status,content_hash,segments,error,retry_at,updated)"
                 " VALUES(?,?,?,?,?,?,?,?,?)",
                 (issue_id, file_id, descriptor, status, "", "[]",
                  "" if status == "pending" else "format", 0, self.clock()))

    def _insert_search_row(self, key, text):
        with self._search_projection_write():
            if not isinstance(key, str):
                self._lookup_trusted = False
            rowid = self.run("INSERT INTO search_text(id,text) VALUES(?,?)", (key, text)).lastrowid
            self.run("INSERT INTO temp.mantis_search_rowids VALUES(?,?)", (rowid, key))

    def _search_rowids(self, ids):
        with self._search_projection_write():
            return self._search_rowids_owned(ids)

    def _search_rowids_owned(self, ids):
        placeholders = ",".join("?" for _ in ids)
        hints = self.all(f"SELECT fts_rowid FROM temp.mantis_search_rowids WHERE fragment_id IN ({placeholders})", ids)
        keys, found, rows = set(ids), set(), []
        for start in range(0, len(hints), 400):
            part = [r["fts_rowid"] for r in hints[start:start + 400]]
            for row in self.all("SELECT rowid,id FROM search_text WHERE rowid IN (" + ",".join("?" for _ in part) + ")", part):
                # The derived lookup never authorizes a delete of another ID.
                if row["id"] in keys:
                    rows.append(row); found.add(row["id"])
        missing = list(keys - found)
        if missing:
            # Preserve private legacy SQL seed/import compatibility. Canonical
            # writers above and startup populate every row, including duplicate
            # legacy IDs; normal update/revoke never enters this corpus scan.
            for row in self.all("SELECT rowid,id FROM search_text WHERE id IN (" + ",".join("?" for _ in missing) + ")", missing):
                with self._search_projection_write():
                    self.run("INSERT OR REPLACE INTO temp.mantis_search_rowids VALUES(?,?)", (row["rowid"], row["id"]))
                rows.append(row)
        return rows

    def _remove_fragments(self, rows):
        # Resolve exact legacy/canonical FTS rowids through the State-local
        # index. All FTS data writes still go through the virtual-table API.
        for start in range(0, len(rows), 400):
            batch = rows[start:start + 400]
            ids = [row["id"] for row in batch]
            placeholders = ",".join("?" for _ in ids)
            spooled = {(row["fragment_id"], row["version"]) for row in self.all(
                f"SELECT fragment_id,version FROM embedding_spool WHERE fragment_id IN ({placeholders})", ids)}
            for row in self._search_rowids(ids):
                with self._search_projection_write():
                    self.run("DELETE FROM search_text WHERE rowid=?", (row["rowid"],))
                    self.run("DELETE FROM temp.mantis_search_rowids WHERE fts_rowid=?", (row["rowid"],))
            for row in batch:
                # A flush can have read a paid vector from the spool but not
                # published its SQLite version yet. Queue its deterministic ID
                # before removing the spool so a crash cannot leave an orphan.
                key = row["vector_id"] or (digest([row["id"], row["version"]])
                                            if (row["id"], row["version"]) in spooled else "")
                if key:
                    self.queue_vector_delete(key)
                self.run("DELETE FROM embedding_spool WHERE fragment_id=?", (row["id"],))
                self.run("DELETE FROM fragments WHERE id=?", (row["id"],))

    def enqueue_existing_attachments(self, limit=100):
        """Pace the filename backfill; newly refreshed issues enqueue directly.

        A changed format set restarts it once, so files recorded as unsupported
        are requeued without re-extracting or re-embedding the other formats.
        """
        formats = ",".join(sorted(SUPPORTED))
        with self.transaction():
            saved = self.one("SELECT value FROM meta WHERE key='attachment_backfill_rowid'")
            known = self.one("SELECT value FROM meta WHERE key='attachment_backfill_formats'")
            cursor = int(saved["value"]) if saved and known and known["value"] == formats else 0
            self.run("INSERT OR REPLACE INTO meta VALUES('attachment_backfill_formats',?)", (formats,))
            rows = self.all("SELECT f.rowid,f.issue_id,f.file_id,f.source FROM fragments f "
                            "JOIN issues i ON i.id=f.issue_id WHERE f.kind='filename' AND f.rowid>? "
                            "ORDER BY f.rowid LIMIT ?", (cursor, limit))
            for row in rows:
                status = "pending" if extension(row["source"]) in SUPPORTED else "unsupported"
                self.run("INSERT OR IGNORE INTO attachment_extracts"
                         "(issue_id,file_id,descriptor,status,content_hash,segments,error,retry_at,updated)"
                         " VALUES(?,?,?,?,?,?,?,?,?)", (row["issue_id"], row["file_id"], "", status,
                         "", "[]", "" if status == "pending" else "format", 0, self.clock()))
                if status == "pending":
                    self.run("UPDATE attachment_extracts SET status='pending',error='',retry_at=0,updated=? "
                             "WHERE issue_id=? AND file_id=? AND status='unsupported' AND error='format'",
                             (self.clock(), row["issue_id"], row["file_id"]))
            if rows:
                self.run("INSERT OR REPLACE INTO meta VALUES('attachment_backfill_rowid',?)", (str(rows[-1]["rowid"]),))
            self.run("INSERT OR REPLACE INTO meta VALUES('attachment_backfill_complete',?)",
                     ("1" if len(rows) < limit else "0",))
            return len(rows)

    def next_attachment(self, retry_first=False):
        return self.one("SELECT e.*,i.data FROM attachment_extracts e JOIN issues i ON i.id=e.issue_id "
                        "WHERE e.status IN ('pending','source_unavailable') AND e.retry_at<=? "
                        "ORDER BY CASE WHEN (e.error<>'')=? THEN 0 ELSE 1 END,"
                        "e.updated DESC,e.issue_id,e.file_id LIMIT 1",
                        (self.clock(),int(retry_first)))

    def invalidate_attachment(self, issue_id, file_id, descriptor):
        with self.transaction():
            row = self.one("SELECT descriptor FROM attachment_extracts WHERE issue_id=? AND file_id=?", (issue_id,file_id))
            if not row or row["descriptor"] == descriptor:
                return
            old = self.all("SELECT * FROM fragments WHERE issue_id=? AND file_id=? AND kind='attachment_content'",
                           (issue_id,file_id))
            self._remove_fragments(old)
            self.run("UPDATE attachment_extracts SET descriptor=?,status='pending',content_hash='',segments='[]',"
                     "error='',retry_at=0,updated=? WHERE issue_id=? AND file_id=?",
                     (descriptor,self.clock(),issue_id,file_id))
            if old:
                self.changed()

    def publish_attachment(self, issue_id, file_id, descriptor, content_hash, result):
        """One transaction binds extracted text to the still-visible file descriptor."""
        with self.transaction():
            row = self.one("SELECT descriptor FROM attachment_extracts WHERE issue_id=? AND file_id=?",
                           (issue_id,file_id))
            issue_row = self.one("SELECT data FROM issues WHERE id=?", (issue_id,))
            if not row or not issue_row or row["descriptor"] != descriptor:
                return False
            info = file_descriptors(json.loads(issue_row["data"])).get(file_id)
            if not info or info["descriptor"] != descriptor:
                return False
            old = self.all("SELECT * FROM fragments WHERE issue_id=? AND file_id=? AND kind='attachment_content'",
                           (issue_id,file_id))
            self._remove_fragments(old)
            segments = result.get("segments", []) if result["status"] in {"ready", "partial"} else []
            for number, segment in enumerate(segments):
                text = str(segment["text"])
                key = f"{issue_id}:file:{file_id}:content:{number}"
                source = encode({"filename": info["filename"], "location": segment["location"]})
                self.run("INSERT INTO fragments(id,issue_id,kind,note_id,file_id,source,text,folded,version)"
                         " VALUES(?,?,?,?,?,?,?,?,?)", (key,issue_id,"attachment_content",info["note_id"],file_id,
                         source,text,text.casefold(),digest([PROFILE,text])))
                self._insert_search_row(key, text)
            self.run("UPDATE attachment_extracts SET status=?,content_hash=?,segments=?,error=?,retry_at=0,updated=? "
                     "WHERE issue_id=? AND file_id=?", (result["status"],content_hash,encode(segments),
                     str(result.get("reason") or "")[:80],self.clock(),issue_id,file_id))
            self.changed()
            return True

    def retry_attachment(self, issue_id, file_id, error, delay=300):
        self.run("UPDATE attachment_extracts SET status='pending',error=?,retry_at=?,updated=? "
                 "WHERE issue_id=? AND file_id=?", (str(error)[:80],self.clock()+delay,self.clock(),issue_id,file_id))

    def defer_missing_attachment(self, issue_id, file_id):
        # Mantis 2.28.1 omits content when the backing file is absent. Retain
        # a visible coverage gap and retry daily in case storage is restored.
        self.run("UPDATE attachment_extracts SET status='source_unavailable',error='missing_source_bytes',"
                 "retry_at=?,updated=? WHERE issue_id=? AND file_id=?",
                 (self.clock()+86400,self.clock(),issue_id,file_id))

    def drop_attachment(self, issue_id, file_id):
        with self.transaction():
            old = self.all("SELECT * FROM fragments WHERE issue_id=? AND file_id=? AND kind='attachment_content'",
                           (issue_id,file_id))
            self._remove_fragments(old)
            self.run("DELETE FROM attachment_extracts WHERE issue_id=? AND file_id=?", (issue_id,file_id))
            if old:
                self.changed()

    def rehydrate_attachment(self):
        row = self.one(REHYDRATE_ATTACHMENT_QUERY)
        if not row:
            return False
        info = file_descriptors(json.loads(row["data"])).get(row["file_id"])
        if not info:
            self.drop_attachment(row["issue_id"],row["file_id"])
            return False
        if info["descriptor"] != row["descriptor"]:
            self.invalidate_attachment(row["issue_id"],row["file_id"],info["descriptor"])
            return False
        return self.publish_attachment(row["issue_id"],row["file_id"],row["descriptor"],row["content_hash"],
                                       {"status":row["status"],"segments":json.loads(row["segments"]),
                                        "reason":row["error"]})

    def attachment_status(self):
        counts = {row["status"]: row["n"] for row in self.all(
            "SELECT status,COUNT(*) AS n FROM attachment_extracts GROUP BY status")}
        backfill = self.one("SELECT value FROM meta WHERE key='attachment_backfill_complete'")
        return {"counts": counts, "pending": counts.get("pending", 0), "ready": counts.get("ready", 0),
                "partial": counts.get("partial", 0), "unsupported": counts.get("unsupported", 0),
                "too_large": counts.get("too_large", 0), "failed": counts.get("failed", 0),
                "source_unavailable": counts.get("source_unavailable", 0),
                "backfill_complete": bool(backfill and backfill["value"] == "1")}

    def purge_issue(self, issue_id, project_id=0):
        with self.transaction():
            self._purge_issue(issue_id, project_id)

    def _redact_operations(self, column, target):
        assert column in {"id", "issue_id", "project_id"}
        for row in self.all(f"SELECT id,steps FROM operations WHERE {column}=?", (target,)):
            minimal = [{"status": step["status"], "result": {
                key: value for key, value in (step.get("result") or {}).items()
                if key in {"issue_id", "note_id", "file_id", "file_ids", "tag_id"}}}
                for step in json.loads(row["steps"])]
            self.run("UPDATE operations SET payload='{}',steps=?,status='access_removed' WHERE id=?", (encode(minimal), row["id"]))

    def _purge_issue(self, issue_id, project_id=0):
        previous = self.one("SELECT project_id FROM issues WHERE id=?", (issue_id,))
        project_id = previous["project_id"] if previous else project_id
        self.maintenance_pending()
        self.run("INSERT OR REPLACE INTO tombstones VALUES(?,?,?,1)", (issue_id, project_id, self.clock()))
        self._remove_fragments(self.all("SELECT * FROM fragments WHERE issue_id=?", (issue_id,)))
        self.run("DELETE FROM attachment_extracts WHERE issue_id=?", (issue_id,))
        self.run("DELETE FROM issues WHERE id=?", (issue_id,))
        self._redact_operations("issue_id", issue_id)
        self.changed()

    def purge_project(self, project_id):
        with self.transaction():
            self.run("INSERT OR REPLACE INTO project_revocations VALUES(?,?)", (project_id, self.clock()))
            for row in self.all("SELECT id FROM issues WHERE project_id=?", (project_id,)):
                self._purge_issue(row["id"], project_id)
            self._redact_operations("project_id", project_id)
            self.run("DELETE FROM catalog WHERE key=?", (f"project:{project_id}",))
            self.run("DELETE FROM delta_progress WHERE project_id=?", (project_id,))
            self.run("UPDATE projects SET data=?,status='access_removed',checkpoint=0,import_page=1,import_start=0,import_verify=0,import_digest='',previous_digest='' WHERE id=?", (encode({"id": project_id}), project_id))

    def cleanup_files(self):
        for row in self.all("SELECT * FROM cache_deletes"):
            directory = self.attachments / str(int(row["issue_id"]))
            if is_link(directory):
                raise RuntimeError("Refusing symlink in Mantis attachment cache")
            if directory.exists():
                for path in directory.glob(f"{int(row['file_id'])}-*"):
                    if path.is_file() or path.is_symlink():
                        path.unlink()
            self.run("DELETE FROM cache_deletes WHERE issue_id=? AND file_id=?", (row["issue_id"], row["file_id"]))
        for row in self.all("SELECT issue_id FROM tombstones WHERE cleanup=1"):
            # IDs are numeric; never follow symlinks or delete a foreign directory.
            directory = self.attachments / str(int(row["issue_id"]))
            if is_link(directory):
                raise RuntimeError("Refusing symlink in Mantis attachment cache")
            if directory.exists():
                for entry in directory.iterdir():
                    if entry.is_file() or entry.is_symlink():
                        entry.unlink()
                    else:
                        raise RuntimeError("Unexpected directory in Mantis attachment cache")
                directory.rmdir()

    def reserve(self, amount, cap):
        import uuid
        month = datetime.fromtimestamp(self.clock(), timezone.utc).strftime("%Y-%m")
        with self.transaction():
            spent = self.one("SELECT COALESCE(SUM(COALESCE(actual,reserved)),0) AS total FROM charges WHERE month=? OR status='unknown'", (month,))["total"]
            if amount <= 0 or spent + amount > cap:
                raise RuntimeError("Embedding monthly budget reached; lexical search remains available")
            charge = uuid.uuid4().hex
            self.run("INSERT INTO charges VALUES(?,?,?,?,?,?)", (charge, month, amount, None, "unknown", self.clock()))
            return charge

    def settle(self, charge, actual=None):
        # Missing actual billing retains the conservative reservation, not zero.
        self.run("UPDATE charges SET actual=COALESCE(?,reserved),status='settled' WHERE id=?", (actual, charge))

    def health(self):
        projects = self.all("SELECT id,status,checkpoint,verified,error FROM projects ORDER BY id")
        for project in projects:
            project["seconds_since_success"] = max(0, self.clock() - project["verified"]) if project["verified"] else None
        return {"schema": SCHEMA_VERSION, "profile": PROFILE, "revision": self.revision(),
                "issues": self.one("SELECT COUNT(*) AS n FROM issues")["n"],
                "embedding_backlog": self.one("SELECT COUNT(*) AS n FROM fragments WHERE version<>vector_version")["n"],
                "embedding_spooled": self.one("SELECT COUNT(*) AS n FROM embedding_spool")["n"],
                "cleanup_pending": self.one("SELECT COUNT(*) AS n FROM tombstones WHERE cleanup=1")["n"],
                "vector_deletes_pending": self.one("SELECT COUNT(*) AS n FROM vector_deletes")["n"],
                "cache_deletes_pending": self.one("SELECT COUNT(*) AS n FROM cache_deletes")["n"],
                "catalog_verified": self.all("SELECT key,verified FROM catalog"),
                "projects": projects,
                "cost": self.all("SELECT month,SUM(COALESCE(actual,reserved)) AS accounted_usd,SUM(status='unknown') AS unresolved FROM charges GROUP BY month")}


class SearchReader:
    """A read-only connection keeps search independent of the writer's Python lock."""

    health = State.health
    attachment_status = State.attachment_status
    revision = State.revision
    source_revision = State.source_revision
    maintenance_status = State.maintenance_status

    def __init__(self, state: State):
        self.clock = state.clock
        self._lookup_owner = state
        self._fts_lookup = None
        self.db = sqlite3.connect((state.root / "mantis.sqlite").as_uri() + "?mode=ro",
                                  uri=True, timeout=2)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA query_only=ON")

    def __enter__(self):
        return self

    def __exit__(self, *args):
        try:
            if self._fts_lookup is not None:
                self._fts_lookup.connection.close()
                self._fts_lookup = None
        finally:
            self.db.close()

    def prepare_fts_lookup(self):
        if not self.db.in_transaction and self._fts_lookup is None:
            self._fts_lookup = self._lookup_owner.search_lookup_snapshot()

    def fts_ids(self, rowids):
        lookup = self._fts_lookup
        if lookup is None or not self._lookup_owner.search_lookup_current(lookup):
            return None
        if self.source_revision() != lookup.revision or self.db.execute('PRAGMA schema_version').fetchone()[0] != lookup.schema:
            return None
        found = {}
        for start in range(0, len(rowids), 400):
            keys = rowids[start:start + 400]
            marks = ','.join('?' for _ in keys)
            found.update(lookup.connection.execute(
                f'SELECT fts_rowid,fragment_id FROM mantis_search_rowids WHERE fts_rowid IN ({marks})', keys))
        # Private legacy seeding can add sparse/duplicate rowids. Resolve every
        # missing value through FTS in this SAME main snapshot, never omit it.
        missing = [key for key in rowids if key not in found]
        actual = self.native_fts_ids(missing)
        if actual is None:
            return None
        found.update(zip(missing, actual))
        return tuple(found[key] for key in rowids) if all(key in found for key in rowids) else None

    def native_fts_ids(self, rowids):
        # A busy/moved optional hint must not send a canonical scope through
        # rank-ordered random content reads. Read the authoritative virtual
        # table in physical rowid order in this SAME reader snapshot, then
        # restore every original native rank position, including duplicates.
        keys = sorted(set(rowids))
        found = {}
        for start in range(0, len(keys), 400):
            part = keys[start:start + 400]
            marks = ','.join('?' for _ in part)
            found.update((row['rowid'], row['id']) for row in self.all(
                f'SELECT rowid,id FROM search_text WHERE rowid IN ({marks})', part))
        return tuple(found[key] for key in rowids) if all(key in found for key in rowids) else None

    def begin_snapshot(self):
        """Freeze local SQL reads after external semantic work has finished."""
        self.db.execute("BEGIN")
        self.one("SELECT value FROM meta WHERE key='source_revision'")
        return self.clock()

    def all(self, sql, args=()):
        return [dict(row) for row in self.db.execute(sql, args).fetchall()]

    def one(self, sql, args=()):
        rows = self.all(sql, args)
        return rows[0] if rows else None
