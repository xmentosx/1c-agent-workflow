"""Optional syntaxcheck client. Accept only complete single-file responses."""
import asyncio
import csv
import json
import re
from urllib.parse import urlsplit


from projection import delta, parse, projected, require, sha


def syntax_findings(text, path):
    # The internal BslSyntaxChecker returns a compact table (one file per call).
    # Fail partial on schema drift, including a truncated diagnostic table.
    require("status: complete" in text and "failed_files: 0" in text and
            "type: done" in text and "total_files: 1" in text)
    count = int(re.search(r"total_diagnostics: (\d+)", text)[1])
    if not count:
        return []
    head = re.search(r"diagnostics\[(\d+)\]\{code,message,severity,start_line,start_column,end_line,end_column\}:\r?\n", text)
    require(head and int(head[1]) == count)
    result = []
    lines = text[head.end():].splitlines()
    require(len(lines) >= count)
    for line in lines[:count]:
        fields = next(csv.reader([line.strip()]))
        require(len(fields) == 7 and fields[3].isdigit())
        rule, message, severity = fields[:3]
        if severity not in ("Critical", "Blocker", "Error", "Major", "Warning") and rule != "SemicolonPresence":
            continue
        result.append(dict(path=path, line=int(fields[3]), tool="syntaxcheck", rule=rule,
                           message=message[:260], syntax=rule == "ParseError"))
    return result


async def syntax_compare(endpoint, files):
    if not endpoint:
        return None
    import httpx
    target = urlsplit(endpoint)
    require(not target.username and not target.password and not target.fragment and not target.query)
    require(target.scheme == "https" or (target.scheme == "http" and target.hostname in ("127.0.0.1", "::1")))
    headers = {"Accept": "application/json, text/event-stream"}
    async with httpx.AsyncClient(trust_env=False, follow_redirects=False, timeout=8) as client:
        async def rpc(method, params, number=None):
            data = dict(jsonrpc="2.0", method=method, params=params)
            if number is not None:
                data["id"] = number
            async with client.stream("POST", endpoint, headers=headers, json=data) as response:
                response.raise_for_status()
                if method == "initialize" and "mcp-session-id" in response.headers:
                    headers["Mcp-Session-Id"] = response.headers["mcp-session-id"]
                if number is None:
                    return
                raw = bytearray()
                async for b in response.aiter_bytes():
                    raw.extend(b)
                    require(len(raw) < 1024**2)
                    if "text/event-stream" in response.headers.get("content-type", ""):
                        for line in bytes(raw).splitlines(keepends=True):
                            if line.startswith(b"data:") and line.endswith(b"\n"):
                                obj = json.loads(line[5:])
                                if obj.get("id") == number:
                                    return obj["result"]
                obj = json.loads(raw)
                require(obj["id"] == number)
                return obj["result"]

        init = await rpc("initialize", dict(protocolVersion="2025-06-18", capabilities={},
                         clientInfo=dict(name="ITL-EDT", version="1")), 1)
        headers["MCP-Protocol-Version"] = init["protocolVersion"]
        await rpc("notifications/initialized", {})
        results = []
        number = 1
        for field in ("before", "after"):
            items = []
            for item in files:
                number += 1
                reply = await rpc("tools/call", dict(name="syntaxcheck", arguments={"code": item[field]}), number)
                require(not reply.get("isError") and len(reply["content"]) == 1)
                items.extend(syntax_findings(reply["content"][0]["text"], item["path"]))
            results.append(items)
        return results


async def review(engine, principal, payload, request_id, endpoint):
    require(re.fullmatch("[a-f0-9]{32}", request_id))
    data = parse(payload)
    paths = {item["path"] for item in data["files"]}
    pair = [projected(data, side) for side in ("before", "after")]
    task = engine.submit(principal, pair)
    edt, syntax = await asyncio.gather(
        asyncio.wait_for(asyncio.wrap_future(task), engine.timeout + 1),
        asyncio.wait_for(syntax_compare(endpoint, data["files"]), min(20, engine.timeout)),
        return_exceptions=True)
    findings = []
    coverage = {}
    for tool, result in (("edt", edt), ("syntaxcheck", syntax)):
        coverage[tool] = isinstance(result, list) and len(result) == 2
        if coverage[tool]:
            before, after = result
            findings.extend(d for d in delta(before, after) if d["path"] in paths)
    # Require independent new syntax errors at the same location. Context,
    # member resolution and severity alone never block a load.
    confirmed = set()
    for tool in coverage:
        locations = {(i["path"], i["line"]) for i in findings if i["tool"] == tool and i["syntax"] and i["line"] > 0}
        confirmed = locations if tool == "edt" else confirmed & locations
    for item in findings:
        item["confirmed"] = item["syntax"] and (item["path"], item["line"]) in confirmed
    findings.sort(key=lambda i: (not i["confirmed"], not i["syntax"], i["path"], i["line"]))
    return dict(status="observed" if all(coverage.values()) and not data["incomplete"] else "partial",
                protocol=1, requestId=request_id, digest=sha(payload), nativeVerified=False,
                coverage=coverage, incompleteContext=data["incomplete"], count=len(findings), findings=findings[:24])
