"""Version-bound references to text already returned by search or direct reading."""
from __future__ import annotations

import base64
import hashlib
import json

FORMATS = frozenset(("docx", "pdf"))
LOCATIONS = ({"paragraph"}, {"table", "row", "column"}, {"page"})


def digest(text):
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def reference(card, file, revision, segment):
    payload = [card, file, revision, segment["location"], digest(segment["text"])]
    return base64.urlsafe_b64encode(json.dumps(payload, separators=(",", ":")).encode()).decode().rstrip("=")


def parse(reference, card, file):
    if not reference or len(reference) > 1024:
        raise ValueError("invalid_fragment")
    try:
        payload = json.loads(base64.b64decode(reference + "=" * (-len(reference) % 4),
                                             altchars=b"-_", validate=True))
    except (ValueError, UnicodeError):
        raise ValueError("invalid_fragment") from None
    if not isinstance(payload, list) or len(payload) != 5 or payload[:2] != [card, file]:
        raise ValueError("invalid_fragment")
    _, _, revision, location, checksum = payload
    if (not isinstance(revision, str) or not isinstance(location, dict) or location.keys() not in LOCATIONS
            or any(type(value) is not int or value < 1 for value in location.values())
            or not isinstance(checksum, str) or len(checksum) != 64):
        raise ValueError("invalid_fragment")
    return revision, location, checksum


def normalized(text):
    return " ".join(text.casefold().split())
