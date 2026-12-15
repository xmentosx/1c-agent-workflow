"""Observe the first parent and independent role requests of a disposable Codex CLI.

The Responses server supplies the delegation, never a tool search or provider call.
Only counts leave the fixture. The real model experiment is a separate measurement.
"""

import argparse
import hashlib
import http.server
import json
import os
from pathlib import Path
import secrets
import shutil
import subprocess
import tempfile
import threading
import tomllib

TOOL = Path(__file__).resolve().parents[1]
ROOT = TOOL.parents[1]
PIN = json.loads((TOOL / "candidate-lock.json").read_text())["dependencies"]["itlCodeMode"]
RENDER = r"""
$ErrorActionPreference='Stop'
$root=$env:ITL_PROBE_ROOT
$lib='.agents/skills/1c-workflow/scripts/lib'
. "$lib/../agent-1c.ps1" -ProjectRoot $root -Action help *> $null
. Import-ItlProductProject
. "$lib/agent-1c.code-mode.ps1"
$pin=(Get-Content tools/itl-code-mode/candidate-lock.json -Raw|ConvertFrom-Json).dependencies
$artifact=Install-ItlCodeModeArtifact $pin (Resolve-Path tools/itl-code-mode/build/itl-code-mode.exe).Path
$content=Read-Utf8Text (Join-Path $root 'input.json')
$req=New-ItlCodeModePreparedRequest $artifact codex $content
$null=Write-ItlClientMcpEndpointSet @($req) -PreserveUserChanges
"""


def environment(home, project):
    keys = "WINDIR SYSTEMROOT PATH PATHEXT COMSPEC SYSTEMDRIVE NUMBER_OF_PROCESSORS PROCESSOR_ARCHITECTURE PROGRAMFILES PROGRAMFILES(X86)"
    env = {k: v for k, v in os.environ.items() if k.upper() in keys.split()}
    for key in ("HOME", "USERPROFILE", "CODEX_HOME", "TEMP", "TMP", "APPDATA", "LOCALAPPDATA"):
        env[key] = str(home)
    env.update(
        ITL_PROBE_ROOT=str(project), NO_PROXY="127.0.0.1,localhost",
        HTTP_PROXY="http://127.0.0.1:1", HTTPS_PROXY="http://127.0.0.1:1",
        OTEL_SDK_DISABLED="true", CODEX_DISABLE_UPDATE_CHECK="1",
    )
    return env


def prepare(project, env, names):
    # Model a parent with a mixed grant. The responder never calls a provider.
    target = "component/scope" + secrets.token_hex(4)
    catalog = dict(
        format=1, targets=[dict(kind="component", id=target.split("/")[1])],
        categories={}, methods=[], providers={"fixture": dict(
            transport="http", endpoint="http://127.0.0.1:1", domain="fixture"
        )},
    )
    for name in names:
        catalog["categories"][name] = dict(purpose="Locate " + name, route="Verify " + name)
        catalog["methods"].append(dict(
            category=name, name="find", provider="fixture", target=target, tool="find",
            description="Read fixture", effect="read", input=dict(type="object"),
            policy="required" if name == names[0] else "off",
        ))
    catalog["methods"].append(dict(
        category=names[0], name="save", provider="fixture", target=target, tool="save",
        description="Write fixture", effect="write", input=dict(type="object"), policy="auto",
    ))
    (project / "input.json").write_text(json.dumps(catalog), encoding="utf-8")
    subprocess.run(["pwsh", "-NoProfile", "-Command", RENDER], cwd=ROOT, env=env, check=True, timeout=60)
    path = project / ".codex/config.toml"
    first = path.read_bytes()
    # The second host must recognize the first host's exact owned block.
    # In particular, "arch-reviewer" and "architect" sort differently by culture.
    subprocess.run(
        ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", RENDER],
        cwd=ROOT, env=env, check=True, timeout=60,
    )
    assert path.read_bytes() == first, "Codex role config changed across PowerShell hosts"
    config = tomllib.loads(first.decode("utf-8-sig"))
    assert set(config["agents"]) == set(PIN["codexRoleHashes"])
    assert set(config["mcp_servers"]) == {"itl"}
    assert "--read-only" not in config["mcp_servers"]["itl"]["args"]
    card = config["developer_instructions"]
    assert "This session has read-only ITL methods." not in card
    for role, link in config["agents"].items():
        src = project / ".codex/agents" / (role[3:] + ".toml")
        original = tomllib.loads(src.read_text(encoding="utf-8-sig"))
        projected = tomllib.loads((project / ".codex" / link["config_file"]).read_text(encoding="utf-8-sig"))
        original["developer_instructions"] += card + "\n"
        assert projected == original, role
    return target, card


def observe(exe, home, project, env, role, names, target, card):
    seen = {}
    ready = threading.Event()
    marker = "CHILD_" + secrets.token_hex(8)
    parent = "PARENT_" + secrets.token_hex(8)

    class Capture(http.server.BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_POST(self):
            if self.path != "/v1/responses" or self.headers.get("authorization"):
                self.send_error(400)
                return
            body = json.loads(self.rfile.read(int(self.headers["content-length"])))
            text = json.dumps(body, ensure_ascii=False)
            first = not seen
            child = marker in text and parent not in text
            seen.setdefault(child, dict(
                route="Locate " + names[0] in text and "Verify " + names[0] in text,
                component=target in text,
                withheld=names[1] in text,
                namespace="mcp__itl" in text,
                full_map=json.dumps(card, ensure_ascii=False)[1:-1] in text,
                file_only="Never call MCP, even if the host exposes it" in text,
            ))
            if first:
                args = dict(agent_type=role, message=marker, task_name="probe", fork_turns="none")
                item = dict(type="function_call", namespace="collaboration", name="spawn_agent",
                            id="fc_1", call_id="call_1", arguments=json.dumps(args), status="completed")
            else:
                if child:
                    ready.set()
                else:
                    ready.wait(8)
                item = dict(type="message", role="assistant", id="msg_" + secrets.token_hex(4),
                            content=[dict(type="output_text", text="OK", annotations=[])], status="completed")
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            tag = "resp_" + secrets.token_hex(6)
            for event in (
                dict(type="response.created", response=dict(id=tag, status="in_progress", output=[])),
                dict(type="response.output_item.done", output_index=0, item=item),
                dict(type="response.completed", response=dict(id=tag, status="completed", output=[item])),
            ):
                self.wfile.write(("event: " + event["type"] + "\ndata: " + json.dumps(event) + "\n\n").encode())
                self.wfile.flush()

    with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Capture) as server:
        config = f"""
model_provider="fixture"
model="gpt-6.3-astra"
check_for_update_on_startup=false
[features]
apps=false
plugins=false
multi_agent=true
multi_agent_v2=true
code_mode=false
[windows]
sandbox="unelevated"
[model_providers.fixture]
name="fixture"
base_url="http://127.0.0.1:{server.server_port}/v1"
wire_api="responses"
requires_openai_auth=false
request_max_retries=0
stream_max_retries=0
[projects.{json.dumps(str(project))}]
trust_level="trusted"
"""
        (home / "config.toml").write_text(config, encoding="utf-8")
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            subprocess.run(
                [exe, "exec", "--ephemeral", "--ignore-rules", "--sandbox", "read-only", "--json", parent],
                cwd=project, env=env, capture_output=True, timeout=60, check=True,
            )
        finally:
            server.shutdown()
            thread.join(5)
    assert ready.is_set() and set(seen) == {False, True}, (role, seen)
    for request in seen.values():
        assert request["route"] and request["component"] and request["full_map"], (role, seen)
        assert not request["withheld"], (role, seen)
    assert seen[False]["namespace"], (role, seen)
    if role == "1c-code-reviewer":
        assert seen[True]["file_only"], "file-only role lost its MCP prohibition"
    else:
        assert seen[True]["namespace"], role
    print(role, "map", seen[True]["full_map"], "namespace", seen[True]["namespace"], flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("compatibility", type=Path)
    parser.add_argument("cli", type=Path)
    opts = parser.parse_args()
    base = opts.compatibility.resolve()
    assert base.is_relative_to((ROOT / "build/agent-artifacts").resolve())
    inventory = json.loads((base / "delegation/codex.json").read_text(encoding="utf-8-sig"))
    assert inventory["commit"] == PIN["rulesCommit"]
    with tempfile.TemporaryDirectory(dir=base, prefix="роль тест ") as directory:
        project = Path(directory) / "project"
        home = Path(directory) / "home"
        home.mkdir()
        dest = project / ".codex/agents"
        dest.mkdir(parents=True)
        for role in inventory["roles"]:
            name = role["name"]
            assert name.startswith("1c-") and name[3:].replace("-", "").isalnum()
            src = base / "project-codex/.codex/agents" / (name[3:] + ".toml")
            assert hashlib.sha256(src.read_bytes()).hexdigest() == role["hash"]
            shutil.copyfile(src, dest / src.name)
        env = environment(home, project)
        subprocess.run(["git", "init", "-q"], env=env, cwd=project, check=True)
        names = ["probe" + secrets.token_hex(6) for _ in range(2)]
        target, card = prepare(project, env, names)
        for role in inventory["roles"]:
            observe(opts.cli.resolve(), home, project, env, role["name"], names, target, card)
        names.reverse()
        target, card = prepare(project, env, names)
        for role in ("1c-explorer", "1c-code-reviewer"):
            observe(opts.cli.resolve(), home, project, env, role, names, target, card)
        print("Project map and role instructions verified before and after the selection change.")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    main()
