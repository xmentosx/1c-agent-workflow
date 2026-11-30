"""Read-only inventory of execution-guard records for one exact resource set.

Records stay diagnostic. The inventory only names holders and proves whether
the recorded supervisor process is still the one that wrote the record; the
caller owns classification and any process stop.
"""

from __future__ import annotations

import contextlib
import json
import re
import sys
import time
from pathlib import Path

from .common import WorkError
from .execution_guard import (HOLDER_STATES, PROTOCOL, TERMINAL_STATES, _process_matches,
                              canonical_resources, holder_index_path)


def read_holder(path, wanted, shared):
    try:
        record = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(record, dict) or record.get("protocol") != PROTOCOL:
        return None
    resources = record.get("resources")
    if (not isinstance(resources, list) or record.get("state") in TERMINAL_STATES or
            not wanted.intersection(resources)):
        return None
    holder_state = record.get("holderState")
    return {
        "path": str(path),
        "executionId": str(record.get("executionId") or ""),
        "operation": str(record.get("operation") or ""),
        "state": str(record.get("state") or ""),
        "pid": record.get("pid") if isinstance(record.get("pid"), int) else 0,
        "alive": _process_matches(record.get("pid"), record.get("supervisor")),
        "resources": sorted(str(item) for item in resources),
        "touchesShared": bool(shared.intersection(resources)),
        "projectRoot": str(record.get("projectRoot") or ""),
        "holderState": holder_state if holder_state in HOLDER_STATES else "",
        "startedAt": str(record.get("startedAt") or ""),
        "heartbeatAt": str(record.get("heartbeatAt") or ""),
    }


def inventory(root, bases, shared_bases=None, *, legacy_fallback=True,
              legacy_budget=None):
    keys = canonical_resources(bases)
    wanted = set(keys)
    shared = set(canonical_resources(shared_bases)) if shared_bases else set()
    directory = Path(root) / "executions"

    # An indexed execution can hold several requested bases. Read its record
    # once, verify the original process, and prune obsolete directory entries.
    indexed = {}
    for resource in keys:
        index = holder_index_path(root, resource, "").parent
        for marker in index.glob("*.json"):
            execution_id = marker.stem
            if re.fullmatch(r"[0-9a-f]{32}", execution_id) is None:
                continue
            if execution_id not in indexed:
                indexed[execution_id] = read_holder(directory / marker.name, wanted, shared)
            holder = indexed[execution_id]
            if holder is not None and (not holder["alive"] or holder["executionId"] != execution_id):
                with contextlib.suppress(OSError):
                    marker.unlink(missing_ok=True)
    holders = [holder for execution_id, holder in indexed.items()
               if holder and holder["alive"] and holder["executionId"] == execution_id]

    # A pre-index supervisor still owns the very same OS handle. Only a
    # confirmed conflict with no identifiable holder needs this old path.
    legacy_scanned = False
    legacy_complete = False
    if not holders and legacy_fallback:
        legacy_scanned = True
        deadline = None if legacy_budget is None else time.monotonic() + legacy_budget
        for path in directory.glob("*.json"):
            if deadline is not None and time.monotonic() >= deadline:
                break
            holder = read_holder(path, wanted, shared)
            if holder is not None:
                holders.append(holder)
        else:
            legacy_complete = True

    return {"schemaVersion": 1, "protocol": PROTOCOL, "resources": keys,
            "holders": holders, "legacyScanned": legacy_scanned,
            "legacyComplete": legacy_complete}


def main():
    line = sys.stdin.readline()
    if line.startswith(chr(0xFEFF)):
        line = line[1:]
    try:
        request = json.loads(line)
        if request.get("schemaVersion") != 1 or not request.get("root"):
            raise WorkError("EXECUTION_GUARD_HOLDER_REQUEST_INVALID")
        result = inventory(request["root"], request.get("bases"), request.get("sharedBases"),
                           legacy_fallback=request.get("legacyFallback", True),
                           legacy_budget=request.get("legacyBudgetSeconds"))
    except (WorkError, ValueError, TypeError, AttributeError) as error:
        sys.stdout.write(json.dumps({"error": str(error)}, ensure_ascii=True) + "\n")
        return 1
    sys.stdout.write(json.dumps(result, ensure_ascii=True, separators=(",", ":")) + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
