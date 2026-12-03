"""Bounded text extraction shared by direct reads and indexing."""
from __future__ import annotations

import io
import json
import os
import subprocess
import sys
import zipfile
from html.parser import HTMLParser
from pathlib import Path

FORMATS = frozenset(("doc", "docx", "rtf", "pdf", "htm", "html", "txt", "xls", "xlsx"))
MAX_FILE_BYTES = 32 * 1024 * 1024
MAX_TEXT = 250_000
CHUNK = 1_000


def decode_text(data):
    if data.startswith((b"\xff\xfe", b"\xfe\xff")):
        return data.decode("utf-16")
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        return data.decode("cp1251", errors="replace")


def check_zip(data):
    with zipfile.ZipFile(io.BytesIO(data)) as archive:
        entries = archive.infolist()
        if any(item.flag_bits & 1 for item in entries):
            raise PermissionError
        if len(entries) > 4000 or sum(item.file_size for item in entries) > 80_000_000:
            raise OverflowError


class VisibleHTML(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.hidden = []
        self.parts = []

    def handle_starttag(self, tag, attrs):
        if tag in ("script", "style", "template", "head"):
            self.hidden.append(tag)
        elif not self.hidden and tag in ("p", "br", "li", "tr", "div", "section"):
            self.parts.append("\n")

    def handle_endtag(self, tag):
        if self.hidden and self.hidden[-1] == tag:
            self.hidden.pop()
        elif not self.hidden and tag in ("p", "li", "td", "div", "section"):
            self.parts.append(" ")

    def handle_data(self, data):
        if not self.hidden:
            self.parts.append(data)


def office_doc(data):
    # A seekable, anonymous in-memory file keeps the original off disk even on timeout.
    if not hasattr(os, "memfd_create"):
        raise RuntimeError("legacy_reader_unavailable")
    fd = os.memfd_create("docflow-original")
    with os.fdopen(fd, "w+b") as original:
        original.write(data)
        original.seek(0)
        result = subprocess.run(
            ["catdoc", "-d", "utf-8", f"/proc/self/fd/{fd}"],
            pass_fds=(fd,), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            timeout=10, check=False,
        )
    if result.returncode:
        raise ValueError
    return result.stdout.decode("utf-8", errors="replace")


def cells(rows, sheet):
    from openpyxl.utils.cell import get_column_letter

    for row_number, row in enumerate(rows, 1):
        for column, value in enumerate(row, 1):
            if value is not None and value != "":
                coordinate = f"{get_column_letter(column)}{row_number}"
                yield str(value), {"sheet": sheet, "range": coordinate + ":" + coordinate}


def segments(extension, data):
    if extension == "docx":
        from docx import Document

        check_zip(data)
        document = Document(io.BytesIO(data))
        for index, paragraph in enumerate(document.paragraphs, 1):
            yield paragraph.text, {"paragraph": index}
        for index, table in enumerate(document.tables, 1):
            for row, item in enumerate(table.rows, 1):
                for col, cell in enumerate(item.cells, 1):
                    yield cell.text, {"table": index, "row": row, "column": col}
    elif extension == "pdf":
        from pypdf import PdfReader

        reader = PdfReader(io.BytesIO(data), strict=False)
        if reader.is_encrypted:
            raise PermissionError
        for index, page in enumerate(reader.pages, 1):
            if index > 500:
                raise OverflowError
            yield page.extract_text() or "", {"page": index}
    elif extension == "xlsx":
        from openpyxl import load_workbook

        check_zip(data)
        workbook = load_workbook(io.BytesIO(data), read_only=True, data_only=True, keep_links=False)
        try:
            for sheet in workbook.worksheets:
                if sheet.sheet_state == "visible":
                    yield from cells(sheet.iter_rows(values_only=True), sheet.title)
        finally:
            workbook.close()
    elif extension == "xls":
        import xlrd

        workbook = xlrd.open_workbook(file_contents=data, on_demand=True)
        try:
            for sheet in workbook.sheets():
                if sheet.visibility == 0:
                    yield from cells((sheet.row_values(i) for i in range(sheet.nrows)), sheet.name)
        finally:
            workbook.release_resources()
    elif extension in ("htm", "html"):
        parser = VisibleHTML()
        parser.feed(decode_text(data))
        yield "".join(parser.parts), {}
    elif extension == "rtf":
        from striprtf.striprtf import rtf_to_text

        yield rtf_to_text(decode_text(data), encoding="cp1251", errors="replace"), {}
    elif extension == "doc":
        yield office_doc(data), {}
    else:
        yield decode_text(data), {}


def extract_worker(extension, data):
    texts = []
    remaining = MAX_TEXT
    status = "ready"
    try:
        for text, location in segments(extension, data):
            text = text.replace("\x00", "").strip()
            if not text:
                continue
            if len(text) > remaining:
                status = "partial"
                text = text[:remaining]
            for start in range(0, len(text), CHUNK):
                texts.append({"text": text[start:start + CHUNK], "location": location})
            remaining -= len(text)
            if status == "partial" or len(texts) >= 3000:
                status = "partial"
                break
    except PermissionError:
        status = "encrypted"
    except (OverflowError, MemoryError, subprocess.TimeoutExpired):
        status = "partial" if texts else "limit"
    except Exception as exc:
        # Some Office libraries report password protection through parser-specific errors.
        status = "encrypted" if "encrypt" in str(exc).casefold() else "parse_error"
    if status == "ready" and not texts:
        status = "no_text"
    return {"status": status, "segments": texts if status in ("ready", "partial") else []}


def extract(extension, data):
    if extension not in FORMATS:
        return {"status": "unsupported", "segments": []}
    if len(data) > MAX_FILE_BYTES:
        return {"status": "too_large", "segments": []}
    try:
        result = subprocess.run(
            [sys.executable, "-X", "utf8", "-B", str(Path(__file__).resolve()), extension],
            input=data, capture_output=True, timeout=30, check=False,
        )
        if result.returncode == 0:
            return json.loads(result.stdout)
    except subprocess.TimeoutExpired:
        return {"status": "limit", "segments": []}
    return {"status": "parse_error", "segments": []}


def limit_worker():
    # openpyxl optionally imports NumPy. Keep BLAS startup inside the parser's memory limit.
    for variable in ("OPENBLAS_NUM_THREADS", "OMP_NUM_THREADS", "MKL_NUM_THREADS", "NUMEXPR_NUM_THREADS"):
        os.environ[variable] = "1"
    if sys.platform.startswith("linux"):
        import resource

        resource.setrlimit(resource.RLIMIT_AS, (400_000_000, 400_000_000))
        resource.setrlimit(resource.RLIMIT_CPU, (22, 23))


if __name__ == "__main__":
    limit_worker()
    if len(sys.argv) != 2 or sys.argv[1] not in FORMATS:
        sys.exit(2)
    original = sys.stdin.buffer.read(MAX_FILE_BYTES + 1)
    payload = (extract_worker(sys.argv[1], original) if len(original) <= MAX_FILE_BYTES
               else {"status": "too_large", "segments": []})
    sys.stdout.buffer.write(json.dumps(payload, ensure_ascii=False).encode("utf-8"))
