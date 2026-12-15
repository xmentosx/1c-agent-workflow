"""Probe Codex client admission without accounts or a live model.

Use the Codex executable from Desktop resources or the standalone CLI.
The local model fixture requests one operation. All prompts are declined.
Only the synthetic note provider may receive an operation.
"""

import argparse
import hashlib
import http.server
import json
import secrets
import subprocess
import tempfile
import threading
from pathlib import Path

from codex_startup import environment

exe = Path(__file__).resolve().parents[1] / "build/itl-code-mode.exe"


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def trial(binary, policy, method, scope):
    with tempfile.TemporaryDirectory(dir=exe.parent, prefix="Клиент ") as tmp:
        project = Path(tmp) / "demo"
        project.mkdir()
        home = Path(tmp) / "profile"
        home.mkdir()
        env = environment(home, project)
        subprocess.run(["git", "init", "-q"], cwd=project, env=env, check=True)
        marker = "TEST" + secrets.token_hex(4)
        calls = []
        events = []
        approvals = []
        errors = []
        inputs = []

        class Capture(http.server.BaseHTTPRequestHandler):
            def log_message(self, *a):
                pass

            def do_POST(self):
                if self.headers.get("authorization"):
                    self.send_error(403)
                    return
                body = json.loads(self.rfile.read(int(self.headers["content-length"])))
                if self.path == "/fixture":
                    calls.append(body["operation"])
                    raw = json.dumps(
                        {"id": body["id"], "value": {"marker": marker}}
                    ).encode()
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                    self.send_header("Content-Length", str(len(raw)))
                    self.end_headers()
                    self.wfile.write(raw)
                    return
                if self.path != "/v1/responses":
                    self.send_error(404)
                    return
                text = json.dumps(body, ensure_ascii=False)
                if not inputs:
                    if "mcp__itl" not in text:
                        errors.append("missing namespace")
                    item = {
                        "type": "function_call",
                        "namespace": "mcp__itl",
                        "name": method,
                        "call_id": "call_1",
                        "arguments": json.dumps(
                            {
                                "code": 'return await itl.component("sample").notes.'
                                + ("save" if scope == "write" else "find")
                                + "({})"
                            }
                        ),
                        "id": "fc_1",
                        "status": "completed",
                    }
                else:
                    item = {
                        "id": "msg_2",
                        "type": "message",
                        "role": "assistant",
                        "status": "completed",
                        "content": [
                            {"type": "output_text", "text": "OK", "annotations": []}
                        ],
                    }
                    for el in body["input"]:
                        if el.get(
                            "type"
                        ) == "function_call_output" and marker not in str(el):
                            errors.append("missing fixture marker")
                inputs.append(
                    {
                        "read": marker in text,
                        "denied": "execute accepts reads only" in text,
                        "size": len(text),
                    }
                )
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                tag = "resp_local_" + str(len(inputs))
                for e in [
                    {
                        "type": "response.created",
                        "response": {"id": tag, "status": "in_progress", "output": []},
                    },
                    {
                        "type": "response.output_item.done",
                        "output_index": 0,
                        "item": item,
                    },
                    {
                        "type": "response.completed",
                        "response": {
                            "id": tag,
                            "status": "completed",
                            "output": [item],
                            "usage": {
                                "input_tokens": 42,
                                "output_tokens": 1,
                                "total_tokens": 43,
                            },
                        },
                    },
                ]:
                    self.wfile.write(
                        (
                            "event: " + e["type"] + "\ndata: " + json.dumps(e) + "\n\n"
                        ).encode()
                    )
                    self.wfile.flush()

        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Capture) as srv:
            threading.Thread(target=srv.serve_forever, daemon=True).start()
            catalog = project / "test.json"
            read = {
                "category": "notes",
                "name": "find",
                "provider": "fixture",
                "target": "component/sample",
                "tool": "find",
                "description": "Read test note",
                "effect": "read",
                "input": {"type": "object"},
                "policy": "required",
            }
            catalog.write_text(
                json.dumps(
                    {
                        "format": 1,
                        "selected": "sample",
                        "targets": [{"kind": "component", "id": "sample"}],
                        "providers": {
                            "fixture": {
                                "transport": "http",
                                "endpoint": f"http://127.0.0.1:{srv.server_port}/fixture",
                                "domain": "lab",
                            }
                        },
                        "categories": {
                            "notes": {"purpose": "Notes", "route": "Read fixture"}
                        },
                        "methods": [
                            read,
                            dict(
                                read,
                                name="save",
                                tool="save",
                                description="Write test note",
                                effect="write",
                                policy="auto",
                            ),
                        ],
                    }
                )
            )
            args = [
                "--catalog",
                str(catalog),
                "--sha256",
                sha(catalog),
                "--binary-sha256",
                sha(exe),
            ]
            if scope == "only":
                args += ["--read-only"]
            cfg = f"""model_provider="fixture"
model="gpt-5.4"
check_for_update_on_startup=false
[analytics]
enabled=false
[features]
apps=false
plugins=false
multi_agent=false
code_mode=false
[windows]
sandbox="unelevated"
[model_providers.fixture]
name="fixture"
base_url="http://127.0.0.1:{srv.server_port}/v1"
wire_api="responses"
requires_openai_auth=false
request_max_retries=0
stream_max_retries=0
[projects.{json.dumps(str(project))}]
trust_level="trusted"
"""
            (home / "config.toml").write_text(cfg, encoding="utf-8")
            (project / ".codex").mkdir()
            (project / ".codex/config.toml").write_text(
                "[mcp_servers.itl]\ncommand="
                + json.dumps(str(exe))
                + "\nargs="
                + json.dumps(args)
                + "\nrequired=true\n"
                + (
                    'default_tools_approval_mode="writes"\n'
                    if policy != "default"
                    else ""
                ),
                encoding="utf-8",
            )
            p = subprocess.Popen(
                [binary, "app-server", "--listen", "stdio://"],
                cwd=project,
                env=env,
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
            )
            timer = threading.Timer(55, p.kill)
            timer.start()

            def send(o):
                p.stdin.write((json.dumps(o) + "\n").encode())
                p.stdin.flush()

            def wait(i):
                while True:
                    data = p.stdout.readline()
                    if not data:
                        raise RuntimeError("client closed")
                    msg = json.loads(data)
                    if msg.get("method") and "id" in msg:
                        approvals.append(msg["method"])
                        send(
                            {
                                "id": msg["id"],
                                "result": {
                                    "action": "decline",
                                    "content": None,
                                    "_meta": None,
                                },
                            }
                        )
                    elif i and msg.get("id") == i:
                        if msg.get("error"):
                            raise RuntimeError(str(msg["error"])[:180])
                        return msg["result"]
                    elif msg.get("method") == "item/completed":
                        item = msg["params"]["item"]
                        events.append([item.get("type"), item.get("status")])
                    elif msg.get("method") == "error":
                        errors.append(str(msg["params"])[:135])
                    elif msg.get("method") == "turn/completed":
                        return

            def rpc(i, m, params):
                send({"id": i, "method": m, "params": params})
                return wait(i)

            try:
                rpc(
                    1,
                    "initialize",
                    {
                        "clientInfo": {"name": "itl-qualification", "version": "0.1.0"},
                        "capabilities": {"experimentalApi": True},
                    },
                )
                send({"method": "initialized"})
                tid = rpc(
                    2,
                    "thread/start",
                    {
                        "cwd": str(project),
                        "ephemeral": True,
                        "sandbox": "read-only",
                        "approvalPolicy": "never"
                        if policy == "never"
                        else "on-request",
                    },
                )["thread"]["id"]
                rpc(
                    3,
                    "turn/start",
                    {
                        "threadId": tid,
                        "input": [
                            {
                                "type": "text",
                                "text": "Inspect the isolated test note fixture.",
                                "text_elements": [],
                            }
                        ],
                    },
                )
                wait(0)
            finally:
                p.stdin.close()
                try:
                    p.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    p.kill()
                    p.wait()
                    raise
                finally:
                    timer.cancel()
                    srv.shutdown()
            assert len(inputs) == 2 and "missing namespace" not in errors, (
                scope,
                events,
            )
            if scope == "write":
                assert not calls and not inputs[1]["read"], (calls, events)
                if method == "execute":
                    assert not approvals and inputs[1]["denied"], events
                    assert ["mcpToolCall", "completed"] in events, events
                elif policy != "never":
                    assert approvals == ["mcpServer/elicitation/request"], approvals
                else:
                    assert not approvals and ["mcpToolCall", "failed"] in events, events
            else:
                assert (
                    not errors
                    and calls == ["find"]
                    and not approvals
                    and inputs[1]["read"]
                ), (calls, approvals, events)
            print(
                policy,
                method,
                scope,
                "first_request_chars",
                inputs[0]["size"],
                "prompts",
                len(approvals),
                "sent",
                calls,
                flush=True,
            )


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    parser = argparse.ArgumentParser()
    parser.add_argument("codex", type=Path)
    binary = parser.parse_args().codex.resolve(strict=True)
    pin = json.loads((exe.parents[1] / "candidate-lock.json").read_text())[
        "dependencies"
    ]["itlCodeMode"]
    assert sha(exe) == pin["sha256"]
    for policy in ("default", "writes", "never"):
        trial(binary, policy, "execute", "mixed")
    trial(binary, "never", "execute", "only")
    trial(binary, "default", "execute", "write")
    trial(binary, "default", "execute_write", "write")
    trial(binary, "never", "execute_write", "write")
