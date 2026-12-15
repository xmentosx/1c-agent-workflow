"""Exercise the real scoped stdio endpoint against a disposable loopback store."""

import hashlib
import http.server
import json
import os
import re
import subprocess
import tempfile
import threading
import uuid
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

from stdio_support import Client

HERE = Path(__file__).resolve().parents[1]
BUILD = HERE / "build"
FIXTURE = Path(__file__).with_name("memory-fixture.ps1")


def checksum(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


class Store(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def send(self, data, status=200):
        raw = data if isinstance(data, bytes) else json.dumps(data).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(raw)

    def serve(self):
        path = urlsplit(self.path)
        route = path.path.removeprefix("/api/v1/")
        body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.server.seen.append((self.command, route))
        records = self.server.records
        if route == "users/me":
            return self.send({"id": "ordinary-user", "is_superuser": False})
        if route == "datasets":
            return self.send(self.server.datasets)
        if route == "datasets/status":
            return self.send({})
        if route in ("remember", "update"):
            part = re.search(
                rb'name="data"; filename="([^"]*)"\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n(.*?)\r\n--itl_',
                body,
                re.DOTALL,
            )
            assert part
            if route == "remember":
                key = str(uuid.uuid4())
                dataset = re.search(rb'name="datasetId"\r\n\r\n([^\r]*)\r\n', body)[1].decode()
            else:
                params = parse_qs(path.query)
                key, dataset = params["data_id"][0], params["dataset_id"][0]
                assert key in records and dataset == records[key][0]
            records[key] = (dataset, part[1].decode().removesuffix(".txt"), part[2])
            return self.send(
                {"items": [{"id": key}]} if route == "remember" else {"status": "incremental"}
            )
        if route == "recall":
            allowed = json.loads(body)["dataset_ids"]
            return self.send(
                [
                    {"dataset_id": d, "metadata": {"data_id": key}}
                    for key, (d, _, _) in records.items()
                    if d in allowed
                ]
            )
        if route == "forget":
            args = json.loads(body)
            assert records[args["dataId"]][0] == args["datasetId"]
            del records[args["dataId"]]
            return self.send({})
        if route.startswith("datasets/") and route.endswith("/raw"):
            _, d, _, key, _ = route.split("/")
            if key in records and records[key][0] == d:
                return self.send(records[key][2])
            return self.send(b"", 404)
        if route.startswith("datasets/") and route.endswith("/data"):
            return self.send(
                [
                    {"id": key, "name": name}
                    for key, (d, name, _) in records.items()
                    if route.split("/")[1] == d
                ]
            )
        return self.send({}, 404)

    do_GET = do_POST = do_PATCH = serve


def prepare(path, srv):
    env = os.environ.copy()
    env["VIBECODING1C_MCP_LOCAL_HOME"] = str(path / "private")
    env["TOOL_COGNEE"] = "auto"
    init = [
        "pwsh",
        "-NoProfile",
        "-File",
        FIXTURE,
        "-Directory",
        path,
        "-Port",
        str(srv.server_port),
    ]
    ep = json.loads(subprocess.check_output(init, env=env))
    args = ep["args"]
    binding = json.loads(Path(args[7]).read_text(encoding="utf-8-sig"))
    srv.datasets = [
        {"name": x["label"], "id": x["datasetId"], "ownerId": x["ownerId"]}
        for x in binding["provider"]["datasets"]
    ]
    local = {
        "family": "cognee",
        "server": ep["name"],
        "command": ep["command"],
        "args": args,
        "sha256": checksum(ep["command"]),
        "pins": {args[5]: checksum(args[5])},
        "startupTimeoutSeconds": ep["startupTimeoutSeconds"],
        "toolTimeoutSeconds": ep["toolTimeoutSeconds"],
    }
    standalone = Client([ep["command"], *args], env, path)
    try:
        tools = standalone.request("tools/list", {})["tools"]
    finally:
        standalone.close()
    assert {t["name"] for t in tools} == {"memory_status", "recall", "remember", "retire_note"}
    grants = {
        t["name"]: {"effect": "read" if t["name"] in ("memory_status", "recall") else "write"}
        for t in tools
    }
    manifest = {
        "format": 1,
        "targets": [{"kind": "shared", "id": "sample"}],
        "providers": {
            "memory": {"transport": "stdio", "endpoint": ep["name"], "domain": "private"}
        },
        "local": {"memory": local},
        "bindings": [
            {
                "family": "cognee",
                "target": "shared/sample",
                "provider": "memory",
                "grants": grants,
                "tools": tools,
                "checkpoint": True,
            }
        ],
    }
    assert binding["provider"]["url"] == f"http://127.0.0.1:{srv.server_port}/"
    assert Path(binding["projectRoot"]).resolve().is_relative_to(path.resolve())
    return manifest, env, init


def exercise(path, srv):
    manifest, env, init = prepare(path, srv)
    snapshot = path / "scope.json"
    snapshot.write_text(json.dumps(manifest), encoding="utf-8")
    sha = json.loads((BUILD / "local-build.json").read_text())["sha256"].lower()
    exe = BUILD / "itl-code-mode.exe"
    assert sha == checksum(exe)
    # Exercise explicit local discovery against the same owner without a
    # startup lookup, checkpoint or store write. Never launch an IB here.
    expected = manifest["bindings"][0].pop("tools")
    selection = path / "memory-selection.json"
    selection.write_text(json.dumps(manifest), encoding="utf-8")
    prepared = subprocess.check_output(
        [exe, "--binary-sha256", sha, "--catalog", selection, "--sha256",
         checksum(selection), "--discover", "--local-schemas"],
        cwd=path, env=env, timeout=60,
    )
    recovered = json.loads(prepared)["bindings"][0]["Tools"]
    assert {t["name"]: t["inputSchema"] for t in recovered} == {
        t["name"]: t["inputSchema"] for t in expected
    }
    manifest["bindings"][0]["tools"] = expected
    snapshot.write_bytes(prepared)
    client = Client(
        [exe, "--binary-sha256", sha, "--catalog", snapshot, "--sha256", checksum(snapshot)],
        env,
        path,
        allow_memory_fixture=True,
    )
    try:
        assert "memory —" in client.init["instructions"]
        assert not srv.seen, "status or search performed unnecessary backend work"
        status = client.execute("return itl.memory.status({})")
        assert status["bindingState"] == "current", list(status)
        progress = client.execute_write(
            'return itl.memory.checkpoint({checkpoint:{goal:"fixture",nextStep:"read"}})'
        )
        assert progress["goal"] == "fixture" and progress["nextStep"] == "read"
        saved = client.execute_write(
            'return itl.memory.remember({data:"Record one confirmed decision",dataset_name:"project",note_id:"trial"})'
        )
        assert len(srv.records) == 1, saved
        key = next(iter(srv.records))
        read = client.execute('return itl.memory.status({dataset_name:"project",note_id:"trial"})')
        assert read["dataId"] == key and read["note"]["fact"] == "Record one confirmed decision"
        first = client.execute(
            'return itl.memory.recall({query:"decision",datasets:["project"]})', incomplete=True
        )
        assert first["coverage"] == "partial" and first["coverageIssues"] == [
            {"reason": "note_inapplicable", "count": 1}
        ]
        assert not first["cards"], "unverified candidate leaked into recall"
        promoted = client.execute_write(
            'return itl.memory.remember({data:"Record one confirmed decision",dataset_name:"project",note_id:"trial",status:"verified",evidence:[{source:"test",reference:"loopback"}],data_id:'
            + json.dumps(key)
            + "})"
        )
        assert len(srv.records) == 1 and promoted.get("dataId") == key, promoted
        hits = client.execute('return itl.memory.recall({query:"decision",datasets:["project"]})')
        assert "Record one confirmed decision" in json.dumps(hits["cards"]), hits
        changed = client.execute_write(
            'return itl.memory.remember({data:"Corrected decision",status:"verified",evidence:[{source:"test",reference:"corrected fixture"}],dataset_name:"project",note_id:"trial",data_id:'
            + json.dumps(key)
            + "})"
        )
        assert len(srv.records) == 1 and b"Corrected decision" in srv.records[key][2], changed
        retired = client.execute_write(
            'return itl.memory.retire({dataset_name:"project",note_id:"trial",data_id:'
            + json.dumps(key)
            + "})"
        )
        assert retired["state"] == "retired" and not srv.records, retired
        subprocess.run([*init, "-Rotate"], env=env, check=True)
        client.execute_write(
            'return itl.memory.remember({data:"Stale context",dataset_name:"project",note_id:"old"})',
            incomplete=True,
        )
        assert not srv.records
        assert client.last["outcomes"][0].get("contextChanged"), client.last
        fresh = client.execute("return itl.memory.status({local_only:true})")
        assert fresh["bindingState"] == "current"
        assert len(client.confirmations) == 6
        assert srv.seen.count(("POST", "recall")) == 2
        print(
            "Scoped frontend passed: status, recall, save, update, retire, stale write and recovery"
        )
    finally:
        client.close()
    manifest["memoryAtStart"] = True
    snapshot.write_text(json.dumps(manifest), encoding="utf-8")
    n = len(srv.seen)
    auto = Client(
        [exe, "--binary-sha256", sha, "--catalog", snapshot, "--sha256", checksum(snapshot)],
        env,
        path,
    )
    try:
        assert "Scoped memory status delivered once" in auto.init["instructions"], auto.init[
            "instructions"
        ][:470]
        assert len(srv.seen) > n
        count = len(srv.seen)
        assert auto.execute("return 1") == 1
        assert auto.execute("return 2") == 2 and len(srv.seen) == count
        print("Automatic session status delivered once without repeating recall")
    finally:
        auto.close()
    disabled = Client(
        [exe, "--binary-sha256", sha, "--catalog", snapshot, "--sha256", checksum(snapshot)],
        {**env, "TOOL_COGNEE": "off"},
        path,
    )
    try:
        instructions = disabled.init.get("instructions", "")
        assert "memory —" not in instructions and "itl.memory.status" not in instructions, instructions
        disabled.execute("return itl.memory.status({})", incomplete=True)
        assert len(srv.seen) == count and not srv.records
        print("Disabled memory suppresses even a previously prepared auto-start request")
    finally:
        disabled.close()


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    with (
        tempfile.TemporaryDirectory(prefix="Memory проверка ", dir=BUILD) as temp,
        http.server.ThreadingHTTPServer(("127.0.0.1", 0), Store) as srv,
    ):
        srv.records, srv.seen = {}, []
        thread = threading.Thread(target=srv.serve_forever, daemon=True)
        thread.start()
        try:
            exercise(Path(temp), srv)
        finally:
            srv.shutdown()
            thread.join(5)
