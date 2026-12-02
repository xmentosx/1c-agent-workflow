"""Read the configured 1C:Document Management publication."""
from __future__ import annotations

import base64
import binascii
import unicodedata
import uuid
import xml.etree.ElementTree as ET
from dataclasses import dataclass
from urllib.error import HTTPError, URLError
from urllib.parse import parse_qs, unquote, urlsplit
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

from defusedxml.ElementTree import fromstring
from defusedxml.common import DefusedXmlException

NAMESPACE = "http://www.1c.ru/dm"
SOAP = "http://schemas.xmlsoap.org/soap/envelope/"
XSI = "http://www.w3.org/2001/XMLSchema-instance"
DOCUMENT = "DMInternalDocument"
FOLDER = "DMInternalDocumentFolder"
FILE = "DMFile"
ZERO_ID = str(uuid.UUID(int=0))


class SourceError(Exception):
    """Contains a safe, content-free reason suitable for status and logs."""


class SourceDenied(SourceError):
    pass


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def tag(name):
    return f"{{{NAMESPACE}}}{name}"


def attr_type(node):
    return node.get(f"{{{XSI}}}type", "").split(":")[-1]


def field(node, name):
    return node.findtext(tag(name), default="") if node is not None else ""


def object_id(node):
    raw = field(node, "id")
    try:
        cleaned = str(uuid.UUID(raw))
    except ValueError:
        raise SourceError("invalid_object_reference") from None
    return cleaned


def optional_id(node):
    if node is None or not field(node, "id"):
        return None
    key = object_id(node)
    return None if key == ZERO_ID else key


def add(node, name, value=None):
    child = ET.SubElement(node, tag(name))
    if value is not None:
        child.text = str(value)
    return child


def add_ref(node, name, key, kind):
    ref = add(node, name)
    add(ref, "id", key)
    add(ref, "type", kind)


def columns(node, names):
    for name in names:
        add(node, "columnSet", name)


def origin_parts(parts):
    return (parts.scheme.lower(), parts.hostname,
            parts.port or (443 if parts.scheme == "https" else 80))


def link_id(raw, publication):
    """Map a 1C navigation link to its UUID without making a network request."""
    if len(raw) > 2048:
        raise ValueError("invalid_navigation_link")
    try:
        link = urlsplit(raw)
        pub = urlsplit(publication)
        path = unquote(link.path)
        if link.scheme or link.netloc:
            if (not link.scheme or origin_parts(link) != origin_parts(pub)
                    or link.username or link.password):
                raise ValueError
            prefix = unquote(pub.path).rstrip("/") + "/"
            if not path.startswith(prefix):
                raise ValueError
            path = path[len(prefix):]
            if path.startswith(("ru_RU/", "en_US/")):
                path = path.split("/", 1)[1]
        if path != "e1cib/data/Справочник.ВнутренниеДокументы" or link.fragment:
            raise ValueError
        params = parse_qs(link.query, strict_parsing=True, max_num_fields=4)
        ref, = params["ref"]
        if len(ref) != 32:
            raise ValueError
        return str(uuid.UUID(ref[24:] + ref[20:24] + ref[16:20] + ref[:16]))
    except (ValueError, KeyError):
        raise ValueError("invalid_navigation_link") from None


@dataclass(frozen=True)
class Folder:
    name: str
    parent: str | None


@dataclass(frozen=True)
class Card:
    id: str
    name: str
    link: str
    folder: str | None
    deleted: bool = False


@dataclass(frozen=True)
class Attachment:
    id: str
    name: str
    extension: str
    version: str
    modified: str
    size: int

    @property
    def revision(self):
        return f"{self.version}|{self.modified}|{self.size}|{self.extension}|1"


class DMService:
    def __init__(self, publication, username, password, timeout=15, list_limit=2000):
        self.publication = publication.rstrip("/")
        parsed = urlsplit(self.publication)
        if (parsed.scheme not in ("http", "https") or not parsed.hostname
                or parsed.username or parsed.password or parsed.query or parsed.fragment):
            raise ValueError("invalid_publication")
        if not username or not password or ":" in username:
            raise ValueError("invalid_source_credentials")
        self.authorization = "Basic " + base64.b64encode(f"{username}:{password}".encode()).decode("ascii")
        self.endpoint = self.publication + "/ws/dm.1cws"
        self.timeout = timeout
        self.list_limit = list_limit
        self.opener = build_opener(ProxyHandler({}), NoRedirect())

    def call(self, operation, build=None, max_bytes=8_000_000):
        envelope = ET.Element(f"{{{SOAP}}}Envelope", {"xmlns:d": NAMESPACE})
        body = ET.SubElement(envelope, f"{{{SOAP}}}Body")
        execute = add(body, "execute")
        request = add(execute, "request")
        request.set(f"{{{XSI}}}type", f"d:DM{operation}Request")
        if build is not None:
            build(request)
        outgoing = Request(self.endpoint, data=ET.tostring(envelope, encoding="utf-8"),
                           headers={"Authorization": self.authorization,
                                    "Content-Type": "text/xml; charset=utf-8",
                                    "SOAPAction": f'"{NAMESPACE}#DMService:execute"'})
        try:
            with self.opener.open(outgoing, timeout=self.timeout) as response:
                data = response.read(max_bytes + 1)
        except HTTPError as exc:
            with exc:
                if exc.code in (401, 403):
                    raise SourceError("source_authentication_failed") from None
                if exc.code != 500:
                    raise SourceError(f"source_http_{exc.code}") from None
                data = exc.read(max_bytes + 1)
        except (URLError, OSError):
            raise SourceError("source_unavailable") from None
        if len(data) > max_bytes:
            raise SourceError("source_response_limit")
        try:
            root = fromstring(data)
        except (ET.ParseError, DefusedXmlException):
            raise SourceError("invalid_source_xml") from None
        reply = root.find(f"{{{SOAP}}}Body/{tag('executeResponse')}/{tag('return')}")
        if reply is None:
            raise SourceError("unexpected_source_response")
        actual_type = attr_type(reply)
        if actual_type == "DMError":
            if "[НарушениеПравДоступа]" in field(reply, "description"):
                raise SourceDenied("access_denied")
            raise SourceError("source_dm_error")
        if actual_type != f"DM{operation}Response":
            raise SourceError("unexpected_source_response")
        return reply

    def version(self):
        return field(self.call("GetVersion"), "versionNumber")

    def list_objects(self, kind):
        limit = min(128, self.list_limit)
        while True:
            def build(request):
                add(request, "type", kind)
                add(add(request, "query"), "limit", limit)

            result = self.call("GetObjectList", build)
            truncated = field(result, "tooManyObjects")
            if truncated not in ("true", "1"):
                if truncated not in ("", "false", "0"):
                    raise SourceError("invalid_source_completion_flag")
                return result.findall(tag("items"))
            if limit == self.list_limit:
                raise SourceError(f"source_list_truncated_limit_{limit}")
            limit = min(limit * 2, self.list_limit)

    def document_ids(self):
        ids = {}
        for item in self.list_objects(DOCUMENT):
            obj = item.find(tag("object"))
            if obj is None or field(item, "isFolder") in ("true", "1"):
                raise SourceError("invalid_document_listing")
            ref = obj.find(tag("objectID"))
            key = object_id(ref)
            if field(ref, "type") != DOCUMENT or key in ids or key == ZERO_ID:
                raise SourceError("invalid_document_listing")
            ids[key] = field(obj, "name")
        return ids

    def folders(self):
        folders = {}
        for item in self.list_objects(FOLDER):
            obj = item.find(tag("object"))
            if obj is None:
                raise SourceError("invalid_folder_listing")
            key = object_id(obj.find(tag("objectID")))
            if key in folders or key == ZERO_ID:
                raise SourceError("invalid_folder_listing")
            folders[key] = Folder(field(obj, "name"), optional_id(item.find(tag("parentID"))))
        return folders

    def retrieve(self, keys, kind, requested, max_bytes=8_000_000):
        def build(request):
            for key in keys:
                add_ref(request, "objectIds", key, kind)
            columns(request, requested)

        reply = self.call("Retrieve", build, max_bytes)
        objects = {}
        for obj in reply.findall(tag("objects")):
            key = object_id(obj.find(tag("objectID")))
            if attr_type(obj) != kind or key not in keys or key in objects:
                raise SourceError("invalid_retrieved_object")
            objects[key] = obj
        return objects

    def cards(self, keys):
        objects = self.retrieve(keys, DOCUMENT, ("name", "title", "folder", "deletionMark"))
        cards = {}
        for key, obj in objects.items():
            ref = obj.find(tag("objectID"))
            folder = obj.find(tag("folder"))
            folder_ref = folder.find(tag("objectID")) if folder is not None else None
            link = field(ref, "navigationRef")
            try:
                if link_id(link, self.publication) != key:
                    raise ValueError
            except ValueError:
                raise SourceError("invalid_source_navigation_link") from None
            cards[key] = Card(key, field(obj, "title") or field(obj, "name"), link,
                              optional_id(folder_ref), field(obj, "deletionMark") in ("true", "1"))
        return cards

    def files(self, card):
        def build(request):
            owner = add(request, "owners")
            owner.set(f"{{{XSI}}}type", "d:DMInternalDocument")
            add(owner, "name", card.name)
            add_ref(owner, "objectID", card.id, DOCUMENT)
            columns(request, ("name", "extension", "size", "modificationDateUniversal",
                              "activeVersion", "deletionMark"))

        reply = self.call("GetFileListByOwner", build)
        files = {}
        for item in reply.findall(tag("files")):
            if field(item, "deletionMark") in ("true", "1"):
                continue
            key = object_id(item.find(tag("objectID")))
            active = item.find(tag("activeVersion"))
            active_ref = active.find(tag("objectID")) if active is not None else None
            try:
                size = int(field(item, "size"))
            except ValueError:
                raise SourceError("invalid_file_size") from None
            if key in files or key == ZERO_ID or size < 0:
                raise SourceError("invalid_file_listing")
            ext = unicodedata.normalize("NFC", field(item, "extension")).lower().lstrip(".")
            modified = field(item, "modificationDateUniversal")
            version = optional_id(active_ref) or ""
            if not version and not modified:
                raise SourceError("missing_file_revision")
            files[key] = Attachment(key, field(item, "name"), ext, version, modified, size)
        return files

    def download(self, expected, max_bytes):
        items = self.retrieve([expected.id], FILE,
                              ("binaryData", "size", "activeVersion", "modificationDateUniversal"),
                              max_bytes * 2 + 65536)
        item = items.get(expected.id)
        if item is None:
            raise SourceError("file_changed")
        active = item.find(tag("activeVersion"))
        active_ref = active.find(tag("objectID")) if active is not None else None
        if (optional_id(active_ref) or "") != expected.version or (
                field(item, "modificationDateUniversal") != expected.modified):
            raise SourceError("file_changed")
        raw = field(item, "binaryData")
        try:
            decoded = base64.b64decode("".join(raw.split()), validate=True)
        except binascii.Error:
            raise SourceError("invalid_file_body") from None
        if len(decoded) > max_bytes or len(decoded) != expected.size:
            raise SourceError("invalid_file_body")
        return decoded
