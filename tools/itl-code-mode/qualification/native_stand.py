"""Opt-in qualification against the disposable ITL gate stand. Never opens a business IB."""

import argparse
import hashlib
import json
import os
import tempfile
import time
import tomllib
from pathlib import Path

from stdio_support import Client

ROOT = Path(__file__).resolve().parents[3]
BUILD = Path(__file__).resolve().parents[1] / "build"
SERVER_ROOT = Path(".agent-1c/mcp/ondemand")
METHODS = {
    "roctup": ("execute_query", "get_metadata"),
    "vanessa-ui": ("get_environment_data", "get_window_list_testclient"),
}


def checksum(path):
    with Path(path).open("rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def read(path):
    return Path(path).read_text(encoding="utf-8-sig")


def load(path):
    return json.loads(read(path))


def inside_stand(path):
    if not path.resolve().is_relative_to((ROOT / "build/agent-artifacts").resolve()):
        raise ValueError("use a dedicated source-qualification stand inside build/agent-artifacts")


def selection(project, second):
    inside_stand(project)
    inside_stand(second)
    info = load(project / ".agent-1c/project.json")
    assert info["productProject"]["projectId"] == "itl-gate-qualification"
    assert info.get("sourceUsesRepository") is False
    assert info["auxiliaryContours"]["second"]["baseMode"] == "attached-readonly"
    cfg = load(ROOT / "tests/fixtures/gate-stand/manifest.json")
    assert cfg["kind"] == "itl-gate-stand-fixture"
    from xml.etree import ElementTree

    identifier = lambda p: ElementTree.parse(p).getroot().find("{*}Configuration").get("uuid")
    expected = identifier(
        ROOT / "tests/fixtures/gate-stand" / cfg["configurationPath"] / "Configuration.xml"
    )
    assert expected and identifier(project / "src/cf/Configuration.xml") == expected
    # Match the exact setup action's file target, without printing connection lines.
    hints = [
        v
        for v in read(project / ".dev.env").splitlines()
        if v.startswith("ITL_AUX_SECOND_INFOBASE_PATH=")
    ]
    assert (
        len(hints) == 1 and Path(hints[0].split("=", 1)[1].strip('"')).resolve() == second.resolve()
    )
    primary = Path(load(project / ".agent-1c/dev-branches/gateway.json")["devBranchInfoBasePath"])
    inside_stand(primary)
    assert (
        primary.resolve().is_relative_to(project.resolve())
        and primary.resolve() != second.resolve()
    )
    targets = {"primary": primary, "second": second}
    for path in targets.values():
        assert (path / "1Cv8.1CD").is_file()
    servers = tomllib.loads(read(project / ".codex/config.toml"))["mcp_servers"]
    lock = load(project / ".agent-1c/dependency-lock.json")["dependencies"]
    assert (
        lock["itlOndemandMcp"]["sha256"]
        == load(ROOT / "templates/dependency-lock.json")["dependencies"]["itlOndemandMcp"]["sha256"]
    )
    result = {
        "format": 1,
        "targets": [
            {"kind": "component", "id": "sample"},
            {"kind": "component", "id": "extension"},
            {"kind": "environment", "id": "primary", "components": ["sample", "extension"]},
            {"kind": "environment", "id": "second", "components": ["sample"]},
        ],
        "providers": {},
        "local": {},
        "bindings": [],
    }
    for scope in targets:
        for family, names in METHODS.items():
            id = (
                ("itl-roctup-data" if family == "roctup" else "itl-vanessa-ui")
                if scope == "primary"
                else "itl-" + family + "-aux-second"
            )
            ep = servers[id]
            assert ep.get("enabled", True) and ep["args"] == [
                "--project-root",
                str(project),
                "--server",
                id,
            ]
            path = project / SERVER_ROOT / "launch" / (id + ".json")
            launch = load(path)
            assert launch["family"] == family and launch["server"] == id
            assert checksum(ep["command"]) == lock["itlOndemandRelay"]["sha256"]
            assert (
                checksum(launch["facadePath"])
                == launch["facadeSha256"]
                == lock["itlOndemandMcp"]["sha256"]
            )
            args = launch["args"]
            assert args[4] == str(project) and args[2] == family
            assert Path(args[8]).name == ("agent-1c.ps1" if scope == "primary" else "second.ps1")
            pins = {str(p): checksum(p) for p in (path, launch["facadePath"], args[6], args[8])}
            tools = load(args[6])["tools"]
            result["providers"][id] = {"transport": "stdio", "endpoint": id, "domain": "test"}
            result["local"][id] = {
                "family": family,
                "server": id,
                "command": ep["command"],
                "sha256": checksum(ep["command"]),
                "args": ep["args"],
                "pins": pins,
                "startupTimeoutSeconds": ep["startup_timeout_sec"],
                "toolTimeoutSeconds": ep["tool_timeout_sec"],
            }
            result["bindings"].append(
                {
                    "family": family,
                    "provider": id,
                    "target": "environment/" + scope,
                    "grants": {name: {"effect": "read"} for name in names},
                    "tools": [
                        {k: m[k] for k in ("name", "description", "inputSchema")} for m in tools
                    ],
                }
            )
    return result, targets


def active(project, targets):
    result = {}
    for path in (project / SERVER_ROOT).rglob("*.json"):
        if path.parent.name not in METHODS or not path.stem.isalnum():
            continue
        r = load(path)
        key = (path.parent.name, r.get("auxiliaryContour") or "primary")
        assert Path(r["infoBasePath"]).resolve() == targets[key[1]].resolve()
        result[key] = (path.stem, r["status"], bool(r.get("testClientPid")))
    return result


def cancel_secondary(client, project, targets):
    operation = 'return (await itl.environment("%s").data.execute_query({query:"ВЫБРАТЬ %d КАК Проверка",limit:1})).success'
    assert client.execute(operation % ("primary", 9102))
    before = active(project, targets)
    assert list(before) == [("roctup", "primary")]
    log = project / SERVER_ROOT / "roctup/relay-itl-roctup-aux-second.jsonl"
    original = len(read(log).splitlines()) if log.exists() else 0
    client.i += 1
    client.send(
        {
            "id": client.i,
            "method": "tools/call",
            "params": {"name": "execute", "arguments": {"code": operation % ("second", 2223)}},
        }
    )
    end = time.monotonic() + 15
    while time.monotonic() < end:
        if log.exists() and any(
            json.loads(line)["event"] == "facade-started"
            for line in read(log).splitlines()[original:]
        ):
            break
        time.sleep(0.15)
    else:
        raise RuntimeError("no second owner started")
    time.sleep(1)
    client.send(
        {
            "method": "notifications/cancelled",
            "params": {"requestId": client.i, "reason": "qualification cancellation"},
        }
    )
    while True:
        response = json.loads(client.p.stdout.readline().decode("utf-8-sig"))
        if response.get("id") == client.i:
            break
    assert "error" in response or response["result"]["structuredContent"]["incomplete"]
    assert client.execute(operation % ("primary", 9103))
    assert active(project, targets)[("roctup", "primary")] == before[("roctup", "primary")]
    assert client.execute(operation % ("second", 2224))


def exercise(case, client, project, targets):
    assert not active(project, targets), "expected an idle dedicated project"
    search = client.request(
        "tools/call", {"name": "search", "arguments": {"query": "execute_query"}}
    )
    assert search["structuredContent"]["total"] == 2
    assert not active(project, targets)
    if case == "cancel":
        cancel_secondary(client, project, targets)
        return
    if case == "both":
        calls = [
            'p.data.execute_query({query:"ВЫБРАТЬ 1841 КАК Число",limit:1})',
            "p.ui.get_environment_data()",
            "s.ui.get_environment_data()",
        ]
    else:
        calls = [
            'p.data.execute_query({query:"ВЫБРАТЬ 1874 КАК Число",limit:1})',
            's.data.execute_query({query:"ВЫБРАТЬ 2498 КАК Число",limit:1})',
            "p.ui.get_window_list_testclient({})",
        ]
    code = (
        'const p=itl.environment("primary"),s=itl.environment("second");'
        "const items=await Promise.allSettled([" + ",".join(calls) + "]);"
        "return items.map(v=>({status:v.status,type:typeof v.value,ok:v.value?.success,"
        'match:JSON.stringify(v.value||"").match(/1841|1874|2498/)?.[0],'
        'hasVersion:JSON.stringify(v.value||"").includes("8.3.27"),'
        'error:typeof v.value==="string"&&/Ошибка|error/i.test(v.value)}))'
    )
    rows = client.execute(code)
    assert len(rows) == 3 and all(r["status"] == "fulfilled" and not r["error"] for r in rows), rows
    assert all(o["status"] == "returned" for o in client.last["outcomes"])
    sessions = active(project, targets)
    assert all(s[1] == "running" for s in sessions.values())
    if case == "both":
        assert rows[0]["match"] == "1841" and all(r["hasVersion"] for r in rows[1:])
        assert ("vanessa-ui", "primary") in sessions and ("vanessa-ui", "second") in sessions
    else:
        assert [r["match"] for r in rows[:2]] == ["1874", "2498"]
        assert ("roctup", "primary") in sessions and ("roctup", "second") in sessions
        assert sessions[("vanessa-ui", "primary")][2]


def checked_owner_snapshot(project, path, expected):
    """Keep the original stand checks and compare the real launch contracts."""
    inside_stand(path)
    assert path.resolve().parent == (project / ".agent-1c/mcp/code-mode").resolve()
    assert path.name == checksum(path) + ".json"
    raw = path.read_bytes()
    manifest = json.loads(raw)
    assert hashlib.sha256(raw).hexdigest() == path.stem
    assert not manifest.get("sources") and not manifest.get("methods")
    assert manifest["providers"].keys() == manifest["local"].keys() == expected["local"].keys()
    assert len(manifest["bindings"]) == len(expected["bindings"])
    for row in expected["bindings"]:
        name = row["provider"]
        provider = manifest["providers"][name]
        assert provider == {"transport": "stdio", "endpoint": name, "domain": name}
        for key, value in expected["local"][name].items():
            assert manifest["local"][name][key] == value, (name, key)
        binding = next(x for x in manifest["bindings"] if x["Provider"] == name)
        assert binding["Family"] == row["family"] and binding["Target"] == row["target"]
        for method in row["grants"]:
            assert binding["Grants"][method]["Effect"] == "read"
    return raw


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("case", choices=["both", "test-client", "cancel"])
    parser.add_argument("project", type=Path)
    parser.add_argument("second", type=Path)
    parser.add_argument("--owner-snapshot", type=Path)
    opts = parser.parse_args()
    manifest, targets = selection(opts.project, opts.second)
    exe = BUILD / "itl-code-mode.exe"
    sha = load(BUILD / "local-build.json")["sha256"].lower()
    assert sha == checksum(exe)
    with tempfile.TemporaryDirectory(dir=BUILD, prefix="Стенд 1С ") as folder:
        snapshot = Path(folder) / "stand.json"
        if opts.owner_snapshot:
            snapshot.write_bytes(checked_owner_snapshot(opts.project, opts.owner_snapshot, manifest))
        else:
            snapshot.write_text(json.dumps(manifest), encoding="utf-8")
        client = Client(
            [
                exe,
                "--binary-sha256",
                sha,
                "--catalog",
                snapshot,
                "--sha256",
                checksum(snapshot),
                "--read-only",
            ],
            os.environ.copy(),
            opts.project,
            budget=11500,
        )
        try:
            exercise(opts.case, client, opts.project, targets)
        finally:
            client.close()
        end = time.monotonic() + 40
        while active(opts.project, targets) and time.monotonic() < end:
            time.sleep(0.2)
        assert not active(opts.project, targets)
        print(f"{opts.case}: exact targets and cleanup verified")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    main()
