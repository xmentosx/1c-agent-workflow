"""Atomic projection of the last successful source observation."""
from __future__ import annotations

import json
import re
import sqlite3
import struct
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

import numpy as np
import snowballstemmer

import do_fragment
from do_extract import FORMATS, MAX_FILE_BYTES
from do_source import Attachment

TOKEN = re.compile(r"[^\W_]+", re.UNICODE)
RUSSIAN = re.compile(r"[а-яё]+")
VECTOR_PROFILE = "openrouter:qwen/qwen3-embedding-8b"
SEMANTIC_MMAP_BYTES = 1 << 30


def now():
    return datetime.now(timezone.utc).isoformat()


def literal(text):
    return " ".join(text.casefold().split())


def lexemes(text):
    words = TOKEN.findall(literal(text))
    stemmer = snowballstemmer.stemmer("russian")
    return " ".join(stemmer.stemWord(word) if RUSSIAN.fullmatch(word) else word for word in words)


SCHEMA = """
CREATE TABLE IF NOT EXISTS metadata (name TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS documents (
    id TEXT PRIMARY KEY, name TEXT NOT NULL, link TEXT NOT NULL,
    path TEXT NOT NULL, complete INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS files (
    id TEXT PRIMARY KEY, doc TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    name TEXT NOT NULL, extension TEXT NOT NULL, version TEXT NOT NULL,
    modified TEXT NOT NULL, size INTEGER NOT NULL, revision TEXT NOT NULL,
    status TEXT NOT NULL, retry_after TEXT
);
CREATE TABLE IF NOT EXISTS entries (
    id INTEGER PRIMARY KEY AUTOINCREMENT, doc TEXT NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    file TEXT REFERENCES files(id) ON DELETE CASCADE, kind TEXT NOT NULL,
    text TEXT NOT NULL, location TEXT, lexemes TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS entries_doc ON entries(doc);
CREATE INDEX IF NOT EXISTS entries_file ON entries(file);
CREATE TABLE IF NOT EXISTS vectors (
    entry INTEGER PRIMARY KEY REFERENCES entries(id) ON DELETE CASCADE,
    profile TEXT NOT NULL, input_hash TEXT NOT NULL, data BLOB NOT NULL
);
CREATE INDEX IF NOT EXISTS vectors_input ON vectors(profile, input_hash);
CREATE VIRTUAL TABLE IF NOT EXISTS lexical USING fts5(lexemes);
CREATE TRIGGER IF NOT EXISTS add_lexical AFTER INSERT ON entries BEGIN
    INSERT INTO lexical(rowid, lexemes) VALUES (new.id, new.lexemes);
END;
CREATE TRIGGER IF NOT EXISTS remove_lexical AFTER DELETE ON entries BEGIN
    DELETE FROM lexical WHERE rowid=old.id;
END;
"""


class Store:
    def __init__(self, path, identity):
        self.path = Path(path)
        self.path.parent.mkdir(parents=True, exist_ok=True)
        with self.connect() as db:
            db.executescript(SCHEMA)
            # FTS5 needs its own secure-delete setting in addition to SQLite's pragma.
            db.execute("INSERT INTO lexical(lexical, rank) VALUES('secure-delete', 1)")
            self.set_meta(db, "schema", "1", ignore_existing=True)
            self.set_meta(db, "identity", identity, ignore_existing=True)
            if self.meta(db, "identity") != identity or self.meta(db, "schema") != "1":
                raise ValueError("index_identity_mismatch_rebuild_required")

    @contextmanager
    def connect(self, write=False):
        db = sqlite3.connect(self.path, timeout=10)
        db.row_factory = sqlite3.Row
        db.create_function("literal", 1, literal, deterministic=True)
        db.execute("PRAGMA foreign_keys=ON")
        db.execute("PRAGMA secure_delete=ON")
        db.execute("PRAGMA temp_store=MEMORY")
        try:
            if write:
                db.execute("BEGIN IMMEDIATE")
            with db:
                yield db
        finally:
            db.close()

    @staticmethod
    def meta(db, name):
        row = db.execute("SELECT value FROM metadata WHERE name=?", (name,)).fetchone()
        return row[0] if row else None

    @staticmethod
    def set_meta(db, name, value, ignore_existing=False):
        policy = "IGNORE" if ignore_existing else "REPLACE"
        db.execute(f"INSERT OR {policy} INTO metadata VALUES (?,?)", (name, value))

    def observe_failure(self, attempted, reason):
        with self.connect(write=True) as db:
            self.set_meta(db, "attempted", attempted)
            self.set_meta(db, "source_state", reason)

    @staticmethod
    def add_entry(db, card, file, kind, text, location=None):
        db.execute("INSERT INTO entries(doc,file,kind,text,location,lexemes) VALUES(?,?,?,?,?,?)",
                   (card, file, kind, text, json.dumps(location) if location else None, lexemes(text)))

    def apply(self, cards, attachments, attempted):
        with self.connect(write=True) as db:
            previous_docs = {row["id"]: row for row in db.execute("SELECT * FROM documents")}
            previous_files = {row["id"]: row for row in db.execute("SELECT * FROM files")}
            for key in previous_docs.keys() - cards.keys():
                db.execute("DELETE FROM documents WHERE id=?", (key,))
            for key, row in previous_files.items():
                current = attachments.get(key)
                if current is None or (row["doc"], row["revision"]) != (current[0], current[1].revision):
                    db.execute("DELETE FROM files WHERE id=?", (key,))
            for key, (card, path, complete) in cards.items():
                db.execute("""INSERT INTO documents VALUES(?,?,?,?,?)
                              ON CONFLICT(id) DO UPDATE SET name=excluded.name,link=excluded.link,
                                path=excluded.path,complete=excluded.complete""",
                           (key, card.name, card.link, json.dumps(path, ensure_ascii=False), complete))
                if key not in previous_docs or previous_docs[key]["name"] != card.name:
                    db.execute("DELETE FROM entries WHERE doc=? AND kind='document'", (key,))
                    self.add_entry(db, key, None, "document", card.name)
            for key, (card, file) in attachments.items():
                old = previous_files.get(key)
                status = ("unsupported" if file.extension not in FORMATS else
                          "too_large" if file.size > MAX_FILE_BYTES else "pending")
                db.execute("""INSERT INTO files VALUES(?,?,?,?,?,?,?,?,?,NULL)
                              ON CONFLICT(id) DO UPDATE SET name=excluded.name""",
                           (key, card, file.name, file.extension, file.version, file.modified,
                            file.size, file.revision, status))
                if old is None or (old["name"], old["doc"], old["revision"]) != (file.name, card, file.revision):
                    db.execute("DELETE FROM entries WHERE file=? AND kind='filename'", (key,))
                    self.add_entry(db, card, key, "filename", file.name)
            self.set_meta(db, "attempted", attempted)
            self.set_meta(db, "succeeded", now())
            self.set_meta(db, "source_state", "ready")

    def current_file(self, key, revision):
        with self.connect() as db:
            return db.execute("SELECT 1 FROM files WHERE id=? AND revision=?", (key, revision)).fetchone() is not None

    def pending_files(self, limit):
        with self.connect() as db:
            return [Attachment(row["id"], row["name"], row["extension"], row["version"],
                               row["modified"], row["size"]) for row in db.execute(
                """SELECT * FROM files WHERE status='pending'
                   AND (retry_after IS NULL OR retry_after<=?) ORDER BY id LIMIT ?""", (now(), limit))]

    def defer(self, file, until):
        with self.connect(write=True) as db:
            db.execute("UPDATE files SET retry_after=? WHERE id=? AND revision=?",
                       (until, file.id, file.revision))

    def save_text(self, file, result):
        with self.connect(write=True) as db:
            owner = db.execute("SELECT doc FROM files WHERE id=? AND revision=? AND status='pending'",
                               (file.id, file.revision)).fetchone()
            if owner is None:
                return False
            for segment in result["segments"]:
                self.add_entry(db, owner["doc"], file.id, "text", segment["text"], segment["location"])
            db.execute("UPDATE files SET status=?,retry_after=NULL WHERE id=?", (result["status"], file.id))
            return True

    def pending_vectors(self, limit):
        with self.connect() as db:
            return [(row["id"], row["text"]) for row in db.execute(
                """SELECT e.id,e.text FROM entries e LEFT JOIN vectors v
                     ON v.entry=e.id AND v.profile=?
                   WHERE e.kind='text' AND v.entry IS NULL ORDER BY e.id LIMIT ?""",
                (VECTOR_PROFILE, limit))]

    def cached_vectors(self, hashes):
        if not hashes:
            return {}
        placeholders = ",".join("?" for _ in hashes)
        with self.connect() as db:
            return dict(db.execute(f"""SELECT input_hash,data FROM vectors
                                       WHERE profile=? AND input_hash IN ({placeholders})""",
                                   (VECTOR_PROFILE, *hashes)).fetchall())

    def save_vectors(self, values):
        with self.connect(write=True) as db:
            db.executemany("""INSERT OR REPLACE INTO vectors
                              SELECT id,?,?,? FROM entries WHERE id=? AND kind='text'""",
                           [(VECTOR_PROFILE, digest, data, entry) for entry, digest, data in values])

    def has_search_vectors(self):
        with self.connect() as db:
            return bool(db.execute("""SELECT EXISTS(
                SELECT 1 FROM vectors v JOIN entries e ON e.id=v.entry
                WHERE v.profile=? AND e.kind='text'
            )""", (VECTOR_PROFILE,)).fetchone()[0])

    def status(self, db=None):
        if db is None:
            with self.connect() as current:
                current.execute("BEGIN")
                return self.status(current)
        last = self.meta(db, "succeeded")
        source = self.meta(db, "source_state") or "waiting"
        coverage = dict(db.execute("SELECT status,count(*) FROM files GROUP BY status").fetchall())
        total, embedded = db.execute(
            """SELECT count(*),count(v.entry) FROM entries e LEFT JOIN vectors v
                 ON e.id=v.entry AND v.profile=? WHERE e.kind='text'""", (VECTOR_PROFILE,)).fetchone()
        return {
            "index_ready": last is not None, "source_state": source,
            "stale": last is not None and source != "ready",
            "last_attempt": self.meta(db, "attempted"), "last_successful_sync": last,
            "documents": db.execute("SELECT count(*) FROM documents").fetchone()[0],
            "files": coverage, "semantic": {"ready_segments": embedded, "total_segments": total,
                                            "complete": total == embedded and not coverage.get("pending")},
        }

    @staticmethod
    def lexical_ids(db, query):
        raw = query.strip()
        phrase = raw[1:-1] if raw.startswith('"') and raw.endswith('"') else None
        match_literal = phrase if phrase is not None else (raw if any(c.isdigit() for c in raw) else None)
        terms = lexemes(phrase if phrase is not None else raw).split()
        if not terms:
            return []
        expression = ('"' + " ".join(terms) + '"' if match_literal is not None else
                      " AND ".join('"' + term + '"' for term in dict.fromkeys(terms)))
        rows = db.execute("""SELECT e.id FROM lexical JOIN entries e ON e.id=lexical.rowid
                            WHERE lexical MATCH ? AND (? IS NULL OR instr(literal(e.text),?)>0)
                            ORDER BY bm25(lexical),e.id LIMIT 200""",
                          (expression, match_literal, literal(match_literal or "")))
        return [row[0] for row in rows]

    @staticmethod
    def semantic_ids(db, vector):
        query = np.frombuffer(vector, dtype="<f4").astype(np.float64)
        scored = []
        for row in db.execute("SELECT entry,data FROM vectors WHERE profile=?", (VECTOR_PROFILE,)):
            data = row["data"]
            if len(data) == len(vector):
                score = np.dot(query, np.frombuffer(data, dtype="<f4"))
                scored.append((score, row["entry"]))
        scored.sort(key=lambda hit: (-hit[0], hit[1]))
        return [entry for _, entry in scored[:200]]

    def search(self, query, vector, offset, limit):
        with self.connect() as db:
            if vector:
                # Map the database on this read connection to avoid repeated page reads
                # across the Windows bind mount during the vector scan.
                db.execute(f"PRAGMA mmap_size={SEMANTIC_MMAP_BYTES}")
            db.execute("BEGIN")
            lexical = self.lexical_ids(db, query)
            semantic = self.semantic_ids(db, vector) if vector else []
            ranks = {}
            for hits, weight in ((semantic, 1.0), (lexical, 0.8)):
                for index, key in enumerate(hits):
                    ranks[key] = ranks.get(key, 0) + weight / (60 + index)
            ordered = sorted(ranks, key=lambda key: (-ranks[key], key))
            page = ordered[offset:offset + limit]
            results = []
            for key in page:
                row = db.execute("""SELECT e.kind,e.text,e.location,d.name,d.link,d.path,d.complete,
                                           f.id,f.name,f.status,f.extension,f.revision,d.id
                                    FROM entries e JOIN documents d ON e.doc=d.id
                                    LEFT JOIN files f ON e.file=f.id WHERE e.id=?""", (key,)).fetchone()
                result = {
                    "match": row[0], "snippet": row[1][:1000], "location": json.loads(row[2] or "null"),
                    "document": row[3], "navigation_link": row[4], "folder_path": json.loads(row[5]),
                    "folder_path_complete": bool(row[6]), "file_id": row[7], "file": row[8],
                    "extraction_status": row[9],
                }
                if row[0] == "text" and row[10] in do_fragment.FORMATS and result["location"]:
                    result["fragment"] = do_fragment.reference(
                        row[12], row[7], row[11], {"text": row[1], "location": result["location"]})
                results.append(result)
            return results, offset + limit if offset + limit < len(ordered) else None, self.status(db)


def pack_vector(values):
    return struct.pack(f"<{len(values)}f", *values)
