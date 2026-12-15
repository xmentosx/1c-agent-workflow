"""Real Mantis MCP and write journal with the repository's in-memory API, no external traffic."""

import asyncio
import base64
import hashlib
import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path
from unittest.mock import patch

import uvicorn

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(ROOT / "vibecoding1c-mcp-host" / "mantis-ticket-mcp"))
import server
from test_index import FakeApi, ticket
from test_server import FakeClientWithCommentImage


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def dispatch(exe, snapshot, approved, payload, expected_hash):
    assert sha(exe) == expected_hash
    cmd = [
        str(exe),
        "--catalog",
        str(snapshot),
        "--sha256",
        sha(snapshot),
        "--binary-sha256",
        expected_hash,
    ]
    with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        timer = threading.Timer(45, proc.kill)
        timer.start()
        confirmations = []

        def send(obj):
            proc.stdin.write((json.dumps(dict(jsonrpc="2.0", **obj)) + "\n").encode())
            proc.stdin.flush()

        def request(id, method, params):
            send({"id": id, "method": method, "params": params})
            while True:
                data = proc.stdout.readline()
                if not data:
                    raise RuntimeError("local gateway exited before replying")
                obj = json.loads(data)
                if obj.get("method") == "elicitation/create":
                    assert payload["operation_id"] in obj["params"]["message"]
                    assert "loopback-only" in obj["params"]["message"]
                    confirmations.append(True)
                    result = (
                        {"action": "accept", "content": {"approved": True}}
                        if approved
                        else {"action": "decline"}
                    )
                    send({"id": obj["id"], "result": result})
                elif obj.get("id") == id:
                    assert "error" not in obj, obj.get("error")
                    return obj["result"]

        try:
            request(
                1,
                "initialize",
                {
                    "protocolVersion": "2025-11-25",
                    "clientInfo": {"name": "loopback", "version": "1"},
                    "capabilities": {"elicitation": {"form": {}}},
                },
            )
            send({"method": "notifications/initialized", "params": {}})
            code = (
                "const read = await itl.mantis.read_ticket({url_or_id:'1',include_attachments:false});"
                "const write=await itl.mantis.execute_write(" + json.dumps(payload) + ");"
                "return {read:!!read,status:write.status}"
            )
            reply = request(2, "tools/call", {"name": "execute_write", "arguments": {"code": code}})[
                "structuredContent"
            ]
            assert len(confirmations) == 1, reply
            assert reply["outcomes"][0]["status"] == "returned", reply
            assert reply["outcomes"][1]["nativeOperationId"] == payload["operation_id"]
            for number, expose in enumerate((False, True), 3):
                images = (
                    "const t=await itl.mantis.read_ticket({url_or_id:'2',image_ocr:false},{returnImages:"
                    + json.dumps(expose)
                    + "});return {inline:JSON.stringify(t).includes('content_base64')}"
                )
                result = request(
                    number, "tools/call", {"name": "execute", "arguments": {"code": images}}
                )
                report = result["structuredContent"]
                assert not report["incomplete"] and report["result"]["inline"] is False
                blocks = [b for b in result["content"] if b["type"] == "image"]
                assert report["outcomes"][0]["availableImages"] == 2
                if expose:
                    assert (
                        len(blocks) == 2
                        and base64.b64decode(blocks[-1]["data"]) == b"comment-image-bytes"
                    )
                else:
                    assert not blocks
            return reply
        finally:
            proc.stdin.close()
            try:
                proc.wait(timeout=10)
            finally:
                timer.cancel()


def run():
    build = HERE / "build"
    exe = build / "itl-code-mode.exe"
    expected_hash = json.loads((build / "local-build.json").read_text())["sha256"].lower()
    with tempfile.TemporaryDirectory(prefix="Mantis проверка ", dir=build) as temp:
        path = Path(temp)
        env = {
            "MANTIS_BASE_URL": "https://mantis.test",
            "MANTIS_API_TOKEN": "fixture",
            "MANTIS_INDEX_ENABLED": "true",
            "MANTIS_WRITE_ENABLED": "true",
            "MANTIS_STATE_PATH": str(path / "state"),
            "MANTIS_ATTACHMENT_CACHE_PATH": str(path / "cache"),
        }
        api = FakeApi()
        # The indexed runtime resolves issue membership through the API. Its
        # downloader still uses the original client under a separate check.
        raw_client = FakeClientWithCommentImage()
        item = raw_client.get_issue(2)
        api.items[2] = ticket(2)
        api.items[2].update(attachments=item["attachments"], notes=item["notes"])
        api.files.update(raw_client.files)
        clean = {k: v for k, v in os.environ.items() if not k.startswith("MANTIS_")}
        with (
            patch.dict(os.environ, {**clean, **env}, clear=True),
            patch("mantis_runtime.Api", return_value=api),
            patch("server.MantisClient", return_value=raw_client),
            patch("mantis_index.Index.start"),
            socket.socket() as sock,
        ):
            mcp, service = server.create_mcp()
            service.client.index.refresh(1)
            # Indexed attachments require a verified private-project row.
            # Keep the denial control before admitting the fixture project.
            assert not service.client.index.state.indexes_attachments(1)
            assert all(
                "image" not in a
                for a in service.read_ticket("2", True, True, False)["ticket"]["attachments"]
            )
            service.client.index.state.put_project(api.project_list[0])
            assert service.client.index.state.indexes_attachments(1)
            tools = asyncio.run(mcp.get_tools())
            names = ["read_ticket", "execute_write"]
            descriptions = [
                {
                    "name": name,
                    "description": tools[name].description,
                    "inputSchema": tools[name].parameters,
                }
                for name in names
            ]
            sock.bind(("127.0.0.1", 0))
            url = f"http://127.0.0.1:{sock.getsockname()[1]}/mcp"
            srv = uvicorn.Server(
                uvicorn.Config(
                    mcp.http_app(path="/mcp", stateless_http=True),
                    log_level="error",
                    access_log=False,
                )
            )
            thread = threading.Thread(target=srv.run, kwargs={"sockets": [sock]}, daemon=True)
            thread.start()
            try:
                deadline = time.monotonic() + 10
                while not srv.started and thread.is_alive() and time.monotonic() < deadline:
                    time.sleep(0.025)
                assert srv.started
                snapshot = path / "test.json"
                snapshot.write_text(
                    json.dumps(
                        {
                            "format": 1,
                            "targets": [{"kind": "shared", "id": "test"}],
                            "sources": [
                                {
                                    "family": "mantis",
                                    "hostId": "fixture",
                                    "provider": "mantis",
                                    "target": "shared/test",
                                    "endpoint": {"id": "mantis", "hostId": "fixture", "url": url},
                                    "domain": "loopback",
                                    "tools": descriptions,
                                    "read": ["read_ticket"],
                                    "write": ["execute_write"],
                                }
                            ],
                        }
                    ),
                    encoding="utf-8",
                )
                payload = {
                    "operation_id": "gateway-loopback-001",
                    "steps": [
                        {
                            "action": "add_comment",
                            "issue_id": 1,
                            "fields": {"text": "loopback-only"},
                        }
                    ],
                }
                denied = dispatch(exe, snapshot, False, payload, expected_hash)
                assert denied["incomplete"] and denied["outcomes"][1]["status"] == "denied", denied
                assert not api.items[1]["notes"] and not api.sent
                success = dispatch(exe, snapshot, True, payload, expected_hash)
                assert not success["incomplete"] and success["result"]["status"] == "succeeded", (
                    success
                )
                assert len(api.items[1]["notes"]) == 1
                assert (
                    service.client.writer.status(payload["operation_id"])["status"] == "succeeded"
                )
                print("Mantis MCP loopback passed: declined=0, approved=1, owner journal=succeeded")
            finally:
                srv.should_exit = True
                thread.join(10)
                assert not thread.is_alive()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    run()
