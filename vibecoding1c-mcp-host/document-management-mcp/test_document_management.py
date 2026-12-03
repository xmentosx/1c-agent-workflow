from __future__ import annotations

import asyncio
import base64
import io
import json
import os
import sqlite3
import tempfile
import threading
import unittest
import uuid
import xml.etree.ElementTree as ET
from concurrent.futures import Future, ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch

import httpx
from docx import Document
from openpyxl import Workbook
from PIL import Image
from pypdf import PdfWriter
from pypdf.generic import DecodedStreamObject, DictionaryObject, NameObject

from do_extract import MAX_FILE_BYTES, extract
from do_figures import MAX_IMAGE_BYTES, illustration
from do_service import EmbeddingError, Embeddings, Service, load_config
from do_source import Attachment, Card, DMService, DOCUMENT, Folder, SourceDenied, SourceError, link_id
from do_store import VECTOR_PROFILE, Store, pack_vector
from server import create_mcp

BASE = "http://doc.example.test/published"
DOC_ID = "01fbf304-51f6-4e29-aa6e-002590e786ff"
FILE_ID = "bc23266c-4c7e-460a-b7b7-389a4ef4fdce"
TOKEN = "fixture-test-token-123456789"


def link_for(key):
    flat = uuid.UUID(key).hex
    ref = flat[16:] + flat[12:16] + flat[8:12] + flat[:8]
    return "e1cib/data/Справочник.ВнутренниеДокументы?ref=" + ref


WORD_STEP = "Откройте настройки контрольных показателей, как показано на рис. 2."
PDF_STEP = "Set the project filter as shown in Figure 2."


def picture(color):
    output = io.BytesIO()
    Image.new("RGB", (200, 80), color).save(output, "PNG")
    output.seek(0)
    return output


def word_fixture(duplicate=False):
    doc = Document()
    doc.add_paragraph("Сначала откройте отчёт, см. рис. 1.")
    doc.add_paragraph().add_run().add_picture(picture("blue"))
    doc.add_paragraph("Рис. 1. Отчёт")
    doc.add_paragraph(WORD_STEP)
    doc.add_paragraph().add_run().add_picture(picture("red"))
    doc.add_paragraph("Рис. 2. Настройки контрольных показателей")
    doc.add_paragraph("Закройте окно.")
    doc.add_paragraph("Измените правила группировки по исполнителям.")
    doc.add_paragraph().add_run().add_picture(picture("green"))
    doc.add_paragraph("Рис. 3. Группировка по исполнителям")
    inline = doc.add_paragraph("Выберите профиль.")
    inline.add_run().add_picture(picture("purple"))
    table = doc.add_table(rows=1, cols=1)
    table.cell(0, 0).text = "Переключите представление списка."
    table.cell(0, 0).add_paragraph().add_run().add_picture(picture("orange"))
    if duplicate:
        doc.add_paragraph("Измените другой показатель.")
        doc.add_paragraph().add_run().add_picture(picture("black"))
        doc.add_paragraph("Рис. 2. Другой показатель")
    output = io.BytesIO()
    doc.save(output)
    return output.getvalue()


def pdf_fixture(duplicate=False, scan=False):
    writer = PdfWriter()
    page = writer.add_blank_page(555, 500)
    font = DictionaryObject({NameObject("/Type"): NameObject("/Font"),
                             NameObject("/Subtype"): NameObject("/Type1"),
                             NameObject("/BaseFont"): NameObject("/Helvetica")})
    page[NameObject("/Resources")] = DictionaryObject({
        NameObject("/Font"): DictionaryObject({NameObject("/F1"): font})
    })
    artwork = ("1 0 0 rg 36 340 78 46 re f 0 0 1 rg 150 340 91 46 re f "
               "0 0 0 RG 114 361 m 150 361 l S 0 0.6 0 rg 305 340 150 46 re f")
    text = (f"BT /F1 10 Tf 36 420 Td ({PDF_STEP}) Tj ET "
            "BT /F1 10 Tf 305 420 Td (Update team settings.) Tj ET "
            "BT /F1 8 Tf 155 350 Td (Callout) Tj ET "
            "BT /F1 10 Tf 36 323 Td (Figure 2. Project filter.) Tj ET "
            f"BT /F1 10 Tf 305 323 Td (Figure {'2' if duplicate else '3'}. Team settings.) Tj ET")
    contents = DecodedStreamObject()
    contents.set_data((artwork if scan else artwork + " 0 0 0 rg " + text).encode())
    page[NameObject("/Contents")] = writer._add_object(contents)
    output = io.BytesIO()
    writer.write(output)
    return output.getvalue()


class FixtureSource:
    publication = BASE

    def __init__(self):
        self.body = "Положение о командировках. Регламент PR-45.".encode()
        self.version = "v1"
        self.extension = "txt"
        self.downloads = 0
        self.download_denied = False
        self.card = Card(DOC_ID, "Внутренний регламент", link_for(DOC_ID), "child")
        self.visible = True
        self.fail = False
        self.folder_calls = 0

    def document_ids(self):
        if self.fail:
            raise SourceError("source_list_truncated_limit_128")
        return [DOC_ID] if self.visible else []

    def folders(self):
        self.folder_calls += 1
        return {"child": Folder("Доступная папка", "invisible")}

    def cards(self, keys):
        if not self.visible:
            raise SourceDenied("access_denied")
        return {DOC_ID: self.card} if DOC_ID in keys else {}

    def files(self, card):
        return {FILE_ID: Attachment(FILE_ID, "Служебное положение." + self.extension, self.extension,
                                    self.version, self.version, len(self.body))}

    def download(self, expected, limit):
        self.downloads += 1
        if self.download_denied:
            raise SourceDenied("access_denied")
        return self.body


class FixtureEmbeddings:
    fail = False
    calls = 0

    def vectors(self, texts):
        self.calls += 1
        if self.fail:
            raise EmbeddingError("embedding_unavailable")
        return [pack_vector([1.0, 0.0]) for _ in texts]

    def query(self, text):
        return self.vectors([text])[0]


class ServiceTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.index = Path(temp.name) / "база с пробелами.sqlite"
        self.source = FixtureSource()
        self.embeddings = FixtureEmbeddings()
        self.service = Service(self.source, Store(self.index, "fixture"), self.embeddings)

    def test_semantic_ranking_preserves_close_scores_and_ties(self):
        query = pack_vector([1.0, 1.0])
        rows = [
            (9, VECTOR_PROFILE, pack_vector([1.0, 0.0])),
            (5, VECTOR_PROFILE, pack_vector([1.0, 0.0])),
            (8, VECTOR_PROFILE, pack_vector([1.0, 2 ** -30])),
            (4, VECTOR_PROFILE, pack_vector([3.0])),
            (3, "other-profile", pack_vector([1.0, 1.0])),
        ]
        with sqlite3.connect(":memory:") as db:
            db.row_factory = sqlite3.Row
            db.execute("CREATE TABLE vectors (entry INTEGER, profile TEXT, data BLOB)")
            db.executemany("INSERT INTO vectors VALUES (?, ?, ?)", rows)
            self.assertEqual(Store.semantic_ids(db, query), [8, 5, 9])

    def test_exact_semantic_paths_and_source_failure(self):
        self.assertFalse(self.service.status()["index_ready"])
        self.assertTrue(self.service.synchronize())
        self.assertEqual(self.source.folder_calls, 1)
        self.assertTrue(self.service.extract_batch())
        self.assertEqual(self.service.search("командировка")["mode"], "exact")
        self.assertEqual(self.embeddings.calls, 0)
        self.assertTrue(self.service.embed_batch())
        result = self.service.search("как оформить служебную поездку")
        self.assertEqual(result["mode"], "meaning")
        hit = result["results"][0]
        self.assertEqual(hit["folder_path"], ["Доступная папка"])
        self.assertFalse(hit["folder_path_complete"])
        self.assertEqual(hit["navigation_link"], self.source.card.link)
        for query in ("командировка", "PR-45", '"регламент PR-45"', "Внутренний регламент",
                      "Служебное положение.txt"):
            self.assertTrue(self.service.search(query, "exact")["results"], query)
        self.assertFalse(self.service.search("PR 45", "exact")["results"])
        self.source.fail = True
        self.assertFalse(self.service.synchronize())
        self.embeddings.fail = True
        stale = self.service.search("командировка")
        self.assertTrue(stale["stale"])
        self.assertEqual(stale["mode"], "exact")
        self.assertTrue(stale["last_successful_sync"])
        self.assertTrue(stale["results"])

    def test_revision_and_revocation_cannot_restore_old_content(self):
        self.assertTrue(self.service.synchronize())
        self.service.extract_batch()
        old_vectors = [(entry, "fixture-digest", pack_vector([1.0, 0.0]))
                       for entry, _ in self.service.store.pending_vectors(16)]
        old_file = self.source.files(self.source.card)[FILE_ID]
        self.source.body = "Новое положение".encode()
        self.source.version = "v2"
        self.assertTrue(self.service.synchronize())
        self.assertFalse(self.service.store.save_text(old_file, {"status": "ready", "segments": []}))
        self.service.store.save_vectors(old_vectors)
        self.assertFalse(self.service.search("командировка", "exact")["results"])
        self.service.extract_batch()
        self.assertTrue(self.service.search("новое", "exact")["results"])
        self.embeddings.fail = True
        self.source.visible = False
        self.source.fail = True
        self.assertFalse(self.service.synchronize())
        self.assertTrue(self.service.search("новое", "exact")["results"])
        self.assertEqual(self.service.read(self.source.card.link, FILE_ID)["status"], "not_available")
        self.source.fail = False
        self.assertTrue(self.service.synchronize())
        restarted = Service(self.source, Store(self.index, "fixture"), self.embeddings)
        self.assertEqual(restarted.status()["documents"], 0)
        self.assertFalse(restarted.search("новое", "exact")["results"])
        with restarted.store.connect() as db:
            for table in ("files", "entries", "vectors", "lexical"):
                self.assertEqual(db.execute(f"SELECT count(*) FROM {table}").fetchone()[0], 0)

    def test_live_read_without_index_and_cursor_version(self):
        self.source.body = ("Проверка содержимого " * 480).encode()
        self.assertFalse(self.service.status()["index_ready"])
        card = self.service.read(self.source.card.link)
        self.assertEqual(card["files"][0]["file_id"], FILE_ID)
        first = self.service.read(self.source.card.link, FILE_ID)
        self.assertEqual(first["extraction_status"], "ready")
        self.assertTrue(first["next_cursor"])
        self.assertTrue(self.service.read(self.source.card.link, FILE_ID, first["next_cursor"])["segments"])
        self.source.version = "v2"
        self.assertEqual(self.service.read(self.source.card.link, FILE_ID, first["next_cursor"])["status"],
                         "file_changed")
        self.assertEqual(self.service.status()["documents"], 0)

    def test_fragment_provenance_and_live_access(self):
        self.source.extension, self.source.body = "docx", word_fixture()
        self.assertTrue(self.service.synchronize())
        self.assertTrue(self.service.extract_batch())
        hit = self.service.search('"настройки контрольных показателей"', "exact")["results"]
        hit = next(result for result in hit if result["snippet"] == WORD_STEP)
        options = {"navigation_link": hit["navigation_link"], "file_id": hit["file_id"],
                   "fragment": hit["fragment"], "text_anchor": WORD_STEP}
        result = self.service.read(**options)
        self.assertEqual(result["illustration_status"], "ready")
        self.assertEqual(result["segments"], [{"text": WORD_STEP, "location": {"paragraph": 4}}])
        self.assertEqual(result["illustration"]["location"], hit["location"])
        self.assertEqual(result["illustration"]["image_location"], {"paragraph": 5})
        self.assertEqual(result["illustration"]["caption"], "Рис. 2. Настройки контрольных показателей")
        self.source.download_denied = True
        self.assertEqual(self.service.read(**options), {"status": "not_available"})
        self.source.download_denied = False
        self.source.visible = False
        downloads = self.source.downloads
        self.assertEqual(self.service.read(**options), {"status": "not_available"})
        self.assertEqual(self.source.downloads, downloads)
        self.source.visible = True
        self.source.version = "v2"
        self.assertEqual(self.service.read(**options), {"status": "file_changed"})
        self.assertEqual(self.source.downloads, downloads)
        self.assertIn("fragment", self.service.search("показатель", "exact")["results"][0])

    def test_pdf_fragment_quote_and_failure_return_text(self):
        self.source.extension, self.source.body = "pdf", pdf_fixture()
        location = self.service.read(self.source.card.link, FILE_ID)["segments"][0]
        options = {"navigation_link": self.source.card.link, "file_id": FILE_ID,
                   "fragment": location["fragment"]}
        self.assertEqual(self.service.read(**options)["illustration_status"], "anchor_required")
        self.assertEqual(self.service.read(**options, text_anchor="wrong")["illustration_status"],
                         "anchor_not_found")
        ready = self.service.read(**options, text_anchor=PDF_STEP)
        self.assertEqual(ready["illustration_status"], "ready")
        self.assertEqual(ready["illustration"]["source_kind"], "page_crop")
        with patch("do_service.illustration", return_value=("limit", None)):
            partial = self.service.read(**options, text_anchor=PDF_STEP)
            self.assertIn(PDF_STEP, partial["segments"][0]["text"])
            self.assertEqual(partial["location"], {"page": 1})
            self.assertEqual(partial["illustration_status"], "limit")

    def test_embedding_retry_and_reuse(self):
        self.service.synchronize()
        self.service.extract_batch()
        self.embeddings.fail = True
        self.assertFalse(self.service.embed_batch())
        self.assertEqual(self.service.status()["semantic"]["complete"], False)
        self.embeddings.fail = False
        self.assertTrue(self.service.embed_batch())
        self.assertTrue(self.service.status()["semantic"]["complete"])
        count = self.embeddings.calls
        self.service.synchronize()
        self.assertFalse(self.service.embed_batch())
        self.assertEqual(self.embeddings.calls, count)

    def test_unexpected_partial_card_batch_retains_verified_state(self):
        self.assertTrue(self.service.synchronize())
        self.service.extract_batch()
        with patch.object(self.source, "cards", return_value={}):
            self.assertFalse(self.service.synchronize())
        self.assertEqual(self.service.status()["source_state"], "incomplete_card_batch")
        self.assertTrue(self.service.search("командировка", "exact")["results"])

    def test_corrupt_store_reports_rebuild_and_preserves_live_read(self):
        corrupt = self.index.with_name("corrupt.sqlite")
        corrupt.write_bytes(b"fixture database is corrupt")
        service = Service.from_config({
            "publication": BASE, "username": "fixture", "password": "fixture",
            "source_timeout_seconds": 2, "source_list_limit": 10, "openrouter_key": "fixture",
        }, corrupt)
        service.source = self.source
        self.assertEqual(service.status()["source_state"], "index_rebuild_required")
        self.assertEqual(service.search("командировка")["results"], [])
        self.assertEqual(service.read(self.source.card.link, FILE_ID)["extraction_status"], "ready")
        self.assertEqual(corrupt.read_bytes(), b"fixture database is corrupt")

    def test_rollback_then_resume_pending_work(self):
        self.assertTrue(self.service.synchronize())
        self.service.extract_batch()
        self.source.body = "Новая версия".encode()
        self.source.version = "v2"
        with patch.object(self.service.store, "add_entry", side_effect=RuntimeError("fixture interrupted commit")):
            with self.assertRaises(RuntimeError):
                self.service.synchronize()
        restarted = Service(self.source, Store(self.index, "fixture"), self.embeddings)
        self.assertTrue(restarted.search("командировка", "exact")["results"])
        self.assertTrue(restarted.synchronize())
        self.assertFalse(restarted.search("командировка", "exact")["results"])
        restarted = Service(self.source, Store(self.index, "fixture"), self.embeddings)
        self.assertEqual(restarted.status()["files"], {"pending": 1})
        self.assertTrue(restarted.extract_batch())
        self.assertTrue(restarted.search("новая", "exact")["results"])

    def test_paths_reconcile_without_reextract_and_marked_card_disappears(self):
        self.assertTrue(self.service.synchronize())
        self.service.extract_batch()
        with patch.object(self.source, "folders", return_value={"child": Folder("Новое имя", None)}):
            self.assertTrue(self.service.synchronize())
        hit, = self.service.search("командировка", "exact")["results"]
        self.assertEqual(hit["folder_path"], ["Новое имя"])
        self.assertTrue(hit["folder_path_complete"])
        self.assertFalse(self.service.extract_batch())
        self.source.card = Card(DOC_ID, "Внутренний регламент", link_for(DOC_ID), None, True)
        self.assertTrue(self.service.synchronize())
        self.assertEqual(self.service.status()["documents"], 0)
        self.assertFalse(self.service.search("командировка", "exact")["results"])

    def test_http_metadata_and_tool_admission(self):
        self.service.synchronize()
        self.service.extract_batch()

        async def verify(required_token):
            app = create_mcp(self.service, required_token, background=False).http_app()
            async with app.router.lifespan_context(app), httpx.AsyncClient(
                transport=httpx.ASGITransport(app=app), base_url="http://localhost"
            ) as client:
                async def rpc(method, params, token=None):
                    headers = {"Accept": "application/json, text/event-stream"}
                    if token:
                        headers["Authorization"] = "Bearer " + token
                    reply = await client.post("/mcp", headers=headers, json={
                        "jsonrpc": "2.0", "id": 1, "method": method, "params": params,
                    })
                    self.assertEqual(reply.status_code, 200, reply.text)
                    if "application/json" in reply.headers.get("content-type", ""):
                        return reply.json()["result"]
                    return next(json.loads(line[6:])["result"] for line in reply.text.splitlines()
                                if line.startswith("data: ") and '"result"' in line)

                if required_token is None:
                    initialized = await rpc("initialize", {
                        "protocolVersion": "2025-03-26",
                        "capabilities": {},
                        "clientInfo": {"name": "metadata-test", "version": "1"},
                    })
                    instructions = initialized["instructions"]
                    for phrase in ("search_documents", "read_document", "PM4, PM5 или обеим",
                                   "Если линейку подтвердить не удалось", "навигационную ссылку",
                                   "Перейти по ссылке"):
                        self.assertIn(phrase, instructions)
                    listed = await rpc("tools/list", {})
                    search = next(tool for tool in listed["tools"] if tool["name"] == "search_documents")
                    for phrase in ("корпоративного 1С:Документооборота", "выдан доступ этому MCP",
                                   "руководства пользователей и инструкции по типовым продуктам",
                                   "При запросе продуктовой документации", "meaning", "exact", "next_offset"):
                        self.assertIn(phrase, search["description"])
                    read = next(tool for tool in listed["tools"] if tool["name"] == "read_document")
                    self.assertIn("сразу после связанного шага", read["description"])
                    self.assertIn("fragment", read["inputSchema"]["properties"])

                health = await rpc("tools/call", {"name": "health", "arguments": {}})
                self.assertTrue(health["structuredContent"]["ok"])
                if required_token is not None:
                    for key in (None, "invalid"):
                        denied = await rpc("tools/call", {"name": "document_index_status", "arguments": {}}, key)
                        self.assertTrue(denied["isError"])
                        self.assertNotIn("structuredContent", denied)
                good = await rpc("tools/call", {"name": "document_index_status", "arguments": {}}, required_token)
                self.assertTrue(good["structuredContent"]["index_ready"])
                result = await rpc("tools/call", {"name": "search_documents", "arguments": {
                    "query": "командировка", "mode": "exact",
                }}, required_token)
                self.assertTrue(result["structuredContent"]["results"])
                card = await rpc("tools/call", {"name": "read_document", "arguments": {
                    "navigation_link": self.source.card.link,
                }}, required_token)
                self.assertEqual(card["structuredContent"]["status"], "ready")
                if required_token is None:
                    self.source.extension, self.source.body = "docx", word_fixture()
                    self.source.version = "v2"
                    self.service.synchronize()
                    self.service.extract_batch()
                    search = await rpc("tools/call", {"name": "search_documents", "arguments": {
                        "query": '"настройки контрольных показателей"', "mode": "exact",
                    }})
                    self.assertEqual([block["type"] for block in search["content"]], ["text"])
                    hit = next(hit for hit in search["structuredContent"]["results"] if hit["snippet"] == WORD_STEP)
                    result = await rpc("tools/call", {"name": "read_document", "arguments": {
                        "navigation_link": hit["navigation_link"], "file_id": hit["file_id"],
                        "fragment": hit["fragment"], "text_anchor": WORD_STEP,
                    }})
                    figure = result["structuredContent"]["illustration"]
                    self.assertNotIn("data", figure)
                    block = result["content"][figure["content_index"]]
                    self.assertEqual((block["type"], block["mimeType"]), ("image", "image/png"))
                    self.assertTrue(base64.b64decode(block["data"]).startswith(b"\x89PNG"))
                    self.source.extension, self.source.body = "pdf", pdf_fixture()
                    self.source.version = "v3"
                    self.service.synchronize()
                    self.service.extract_batch()
                    search = await rpc("tools/call", {"name": "search_documents", "arguments": {
                        "query": '"set the project filter"', "mode": "exact",
                    }})
                    self.assertEqual([block["type"] for block in search["content"]], ["text"])
                    hit = search["structuredContent"]["results"][0]
                    result = await rpc("tools/call", {"name": "read_document", "arguments": {
                        "navigation_link": hit["navigation_link"], "file_id": hit["file_id"],
                        "fragment": hit["fragment"], "text_anchor": PDF_STEP,
                    }})
                    figure = result["structuredContent"]["illustration"]
                    self.assertEqual(figure["location"], {"page": 1})
                    self.assertEqual(figure["source_kind"], "page_crop")
                    self.assertEqual(result["content"][figure["content_index"]]["type"], "image")

        asyncio.run(verify(TOKEN))
        asyncio.run(verify(None))

    def test_corporate_mode_is_explicit(self):
        path = self.index.with_name("settings.json")
        settings = {"publication": BASE, "username": "fixture", "password": "fixture",
                    "openrouter_key": "fixture"}
        path.write_text(json.dumps(settings), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "invalid_client_token"):
            load_config(path)
        path.write_text(json.dumps({**settings, "client_token": TOKEN}), encoding="utf-8")
        self.assertEqual(load_config(path)["client_token"], TOKEN)
        path.write_text(json.dumps({**settings, "access_mode": "corporate_network"}), encoding="utf-8")
        self.assertIsNone(load_config(path)["client_token"])
        path.write_text(json.dumps({**settings, "access_mode": "corporate_network", "client_token": TOKEN}),
                        encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "remove_client_token_for_corporate_network"):
            load_config(path)


class EmbeddingTests(unittest.TestCase):
    def test_openrouter_request_and_normalization(self):
        provider = Embeddings("fixture-token")
        values = [3.0, 4.0] + [0.0] * 4094
        payload = json.dumps({"data": [{"index": 0, "embedding": values}]}).encode()
        with patch.object(provider.opener, "open", return_value=io.BytesIO(payload)) as mocked:
            vector = provider.query("Подборка")
        request = mocked.call_args.args[0]
        self.assertEqual(request.full_url, "https://openrouter.ai/api/v1/embeddings")
        content = json.loads(request.data)
        self.assertEqual(content["model"], "qwen/qwen3-embedding-8b")
        self.assertIn("Подборка", content["input"][0])
        self.assertEqual(vector, pack_vector([0.6, 0.8] + [0.0] * 4094))

    def test_query_cache_reuses_recent_vectors_and_evicts_old_ones(self):
        provider = Embeddings("fixture-token")
        vector = pack_vector([1.0, 0.0])
        with (patch.object(provider, "vectors", return_value=[vector]) as remote,
              patch("do_service.QUERY_CACHE_SIZE", 2),
              patch("do_service.QUERY_CACHE_TTL_SECONDS", 10),
              patch("do_service.time.monotonic", return_value=100) as clock):
            provider.query("A")
            provider.query("B")
            self.assertEqual(provider.query("A"), vector)
            self.assertEqual(remote.call_count, 2)
            provider.query("C")
            provider.query("B")
            self.assertEqual(remote.call_count, 4)
            clock.return_value = 110
            provider.query("B")
            self.assertEqual(remote.call_count, 5)

    def test_parallel_query_shares_failure_and_can_retry(self):
        provider = Embeddings("fixture-token")
        shared = threading.Event()
        vector = pack_vector([1.0, 0.0])

        class WaitingFuture(Future):
            def result(self, timeout=None):
                shared.set()
                return super().result(timeout)

        def fail_once(_texts):
            self.assertTrue(shared.wait(timeout=5))
            raise EmbeddingError("embedding_unavailable")

        with (patch("do_service.Future", WaitingFuture),
              patch.object(provider, "vectors", side_effect=fail_once) as remote,
              ThreadPoolExecutor(max_workers=2) as pool):
            calls = [pool.submit(provider.query, "Один запрос") for _ in range(2)]
            for call in calls:
                with self.assertRaises(EmbeddingError):
                    call.result(timeout=6)
            self.assertEqual(remote.call_count, 1)

        with patch.object(provider, "vectors", return_value=[vector]) as remote:
            self.assertEqual(provider.query("Один запрос"), vector)
            self.assertEqual(provider.query("Один запрос"), vector)
            remote.assert_called_once()


class SourceTests(unittest.TestCase):
    def test_navigation_link(self):
        self.assertEqual(link_id(link_for(DOC_ID), BASE), DOC_ID)
        self.assertEqual(link_id(BASE + "/ru_RU/" + link_for(DOC_ID), BASE), DOC_ID)
        for invalid in ("http://elsewhere.test/" + link_for(DOC_ID),
                        BASE + "/../" + link_for(DOC_ID),
                        link_for(DOC_ID).replace("ВнутренниеДокументы", "Файлы")):
            with self.assertRaisesRegex(ValueError, "invalid_navigation_link"):
                link_id(invalid, BASE)

    def test_soap_error_and_incomplete_list(self):
        def response(kind, payload):
            return io.BytesIO((
                '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/"'
                ' xmlns:d="http://www.1c.ru/dm" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
                f'<s:Body><d:executeResponse><d:return xsi:type="d:{kind}">{payload}'
                '</d:return></d:executeResponse></s:Body></s:Envelope>'
            ).encode())
        source = DMService(BASE, "Служебный", "fixture", list_limit=10)
        with patch.object(source.opener, "open", return_value=response(
            "DMError", "<d:description>[НарушениеПравДоступа]</d:description>"
        )):
            with self.assertRaises(SourceDenied):
                source.cards([DOC_ID])
        with patch.object(source.opener, "open", return_value=response(
            "DMGetObjectListResponse", "<d:tooManyObjects>true</d:tooManyObjects>"
        )):
            with self.assertRaisesRegex(SourceError, "source_list_truncated_limit_10"):
                source.list_objects(DOCUMENT)
        expected = Attachment(FILE_ID, "test.txt", "txt", DOC_ID, "time", 5)
        encoded = base64.b64encode(b"Hello").decode()
        with patch.object(source.opener, "open", return_value=response("DMRetrieveResponse",
            f'<d:objects xsi:type="d:DMFile"><d:objectID><d:id>{FILE_ID}</d:id></d:objectID>'
            f'<d:binaryData>{encoded[:4]}\n{encoded[4:]}</d:binaryData>'
            f'<d:activeVersion><d:objectID><d:id>{DOC_ID}</d:id></d:objectID></d:activeVersion>'
            '<d:modificationDateUniversal>time</d:modificationDateUniversal></d:objects>')):
            self.assertEqual(source.download(expected, 100), b"Hello")


class ExtractionTests(unittest.TestCase):
    def assert_text(self, extension, data, expected):
        result = extract(extension, data)
        self.assertEqual(result["status"], "ready", extension)
        self.assertIn(expected, " ".join(segment["text"] for segment in result["segments"]))
        return result

    def test_text_formats_and_xlsx(self):
        self.assert_text("txt", "Кириллица".encode("cp1251"), "Кириллица")
        for ext in ("htm", "html"):
            result = self.assert_text(ext, b"<p>visible</p><script>hidden</script>", "visible")
            self.assertNotIn("hidden", str(result))
        self.assert_text("rtf", br"{\rtf1\ansi\ansicpg1251 \'cf\'f0\'e8\'e2\'e5\'f2}", "Привет")
        output = io.BytesIO()
        document = Document()
        document.add_paragraph("Проверка DOCX")
        document.save(output)
        self.assert_text("docx", output.getvalue(), "Проверка DOCX")
        output = io.BytesIO()
        workbook = Workbook()
        workbook.active.title = "Открытый"
        workbook.active["B2"] = "Видимый текст"
        hidden = workbook.create_sheet("Скрытый")
        hidden["A1"] = "hidden element"
        hidden.sheet_state = "hidden"
        workbook.save(output)
        result = self.assert_text("xlsx", output.getvalue(), "Видимый текст")
        self.assertEqual(result["segments"][0]["location"], {"sheet": "Открытый", "range": "B2:B2"})
        self.assertNotIn("hidden element", str(result))

    def test_pdf_status_and_location(self):
        def pdf(with_text=False, password=False):
            writer = PdfWriter()
            page = writer.add_blank_page(150, 150)
            if with_text:
                font = DictionaryObject({NameObject("/Type"): NameObject("/Font"),
                                         NameObject("/Subtype"): NameObject("/Type1"),
                                         NameObject("/BaseFont"): NameObject("/Helvetica")})
                page[NameObject("/Resources")] = DictionaryObject({
                    NameObject("/Font"): DictionaryObject({NameObject("/F1"): font})
                })
                contents = DecodedStreamObject()
                contents.set_data(b"BT /F1 12 Tf 35 80 Td (PDF test) Tj ET")
                page[NameObject("/Contents")] = writer._add_object(contents)
            if password:
                writer.encrypt("fixture")
            output = io.BytesIO()
            writer.write(output)
            return output.getvalue()

        result = self.assert_text("pdf", pdf(with_text=True), "PDF test")
        self.assertEqual(result["segments"][0]["location"], {"page": 1})
        self.assertEqual(extract("pdf", pdf())["status"], "no_text")
        self.assertEqual(extract("pdf", pdf(password=True))["status"], "encrypted")
        self.assertEqual(extract("docx", b"invalid")["status"], "parse_error")
        self.assertEqual(extract("txt", b"x" * (MAX_FILE_BYTES + 1))["status"], "too_large")

    def test_docx_picture_selection(self):
        data = word_fixture()
        cases = [
            ({"paragraph": 4}, WORD_STEP, (255, 0, 0)),
            ({"paragraph": 8}, "Измените правила группировки по исполнителям.", (0, 128, 0)),
            ({"paragraph": 11}, "Выберите профиль.", (128, 0, 128)),
            ({"table": 1, "row": 1, "column": 1}, "Переключите представление списка.", (255, 165, 0)),
        ]
        for location, anchor, color in cases:
            with self.subTest(location=location):
                status, figure = illustration("docx", data, location, anchor)
                self.assertEqual(status, "ready")
                with Image.open(io.BytesIO(base64.b64decode(figure["data"]))) as image:
                    self.assertEqual(image.getpixel((1, 1)), color)
        self.assertEqual(illustration("docx", data, {"paragraph": 7}, "Закройте окно."), ("no_match", None))
        self.assertEqual(illustration("docx", word_fixture(duplicate=True), {"paragraph": 4}, WORD_STEP),
                         ("ambiguous", None))

    def test_pdf_compound_figure_excludes_neighbor_column(self):
        location = {"page": 1}
        status, figure = illustration("pdf", pdf_fixture(), location, PDF_STEP)
        self.assertEqual(status, "ready")
        self.assertLess(figure["bounds_pt"][2], 305)
        pixels = base64.b64decode(figure["data"])
        self.assertLessEqual(len(pixels), MAX_IMAGE_BYTES)
        with Image.open(io.BytesIO(pixels)) as image:
            colors = set(image.get_flattened_data())
        self.assertIn((255, 0, 0), colors)
        self.assertIn((0, 0, 255), colors)
        self.assertNotIn((0, 153, 0), colors)
        self.assertEqual(illustration("pdf", pdf_fixture(duplicate=True), location, PDF_STEP), ("ambiguous", None))
        self.assertEqual(illustration("pdf", pdf_fixture(scan=True), location, PDF_STEP), ("no_text", None))

    def test_legacy_excel(self):
        fixture = Path(__file__).with_name("fixtures") / "sample.xls"
        result = self.assert_text("xls", fixture.read_bytes(), "Видимое")
        self.assertNotIn("hidden element", str(result))
        self.assertEqual(result["segments"][0]["location"], {"sheet": "Лист", "range": "B2:B2"})

    @unittest.skipUnless(hasattr(os, "memfd_create"), "legacy DOC reader runs in the Linux component image")
    def test_legacy_word(self):
        fixture = Path(__file__).with_name("fixtures") / "sample.doc"
        result = self.assert_text("doc", fixture.read_bytes(), "Проверка кириллицы")
        self.assertIn("Реестр 42", result["segments"][0]["text"])


if __name__ == "__main__":
    unittest.main()
