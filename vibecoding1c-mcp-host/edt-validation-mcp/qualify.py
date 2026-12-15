"""Opt-in loopback canary with a real EDT and synthetic requests only."""
import argparse
import asyncio
import json
import secrets
import socket
import statistics
import tempfile
import time
import uuid
from pathlib import Path

import httpx
import uvicorn

from engine import Engine, Session
from projection import sha
from server import application


def example(template, args, suffix):
    path = "CommonModules/ITLСерверныйОбщийМодуль/Ext/Module.bsl"
    dep = "CommonModules/ОбновлениеИнформационнойБазы"
    source = (template / path).read_text("utf-8-sig")
    value = 'ОбновлениеИнформационнойБазы.ВыполнитьОбновлениеИнформационнойБазы()'
    new = source.replace('"ITL"', value) + '\n// Проба ' + str(suffix) + '\n'
    names = ", ".join(f"Знач Параметр{i}" for i in range(args))
    stub = f"Функция ВыполнитьОбновлениеИнформационнойБазы({names}) Экспорт\nВозврат 1;\nКонецФункции\n"
    ctx = {p: (template / p).read_text("utf-8-sig") for p in (dep + ".xml", path.split("/Ext")[0] + ".xml")}
    ctx[dep + "/Ext/Module.bsl"] = stub
    return json.dumps(dict(incomplete=False, version="8.3.27", files=[dict(path=path, before=source, after=new)],
                           context=ctx), ensure_ascii=False)


async def main(cli, template, parent, rounds):
    keys = [secrets.token_urlsafe(34) for _ in range(2)]
    sessions = []

    def factory():
        assert not any(w.alive() for w in sessions)
        sessions.append(Session(cli, template, parent))
        return sessions[-1]

    engine = Engine(factory, projects=12, lifetime=300, timeout=100)
    sock = socket.socket()
    sock.bind(("127.0.0.1", 0))
    url = f"http://127.0.0.1:{sock.getsockname()[1]}/mcp"
    config = uvicorn.Config(application(engine, keys), log_level="error", access_log=False)
    server = uvicorn.Server(config)
    service = asyncio.create_task(server.serve(sockets=[sock]))
    timings = []

    async def client(number, batches):
        headers = {"Authorization": "Bearer " + keys[number % 2],
                   "Accept": "application/json, text/event-stream"}
        async with httpx.AsyncClient(trust_env=False, headers=headers, timeout=108) as http:
            async def rpc(method, params, i):
                data = dict(jsonrpc="2.0", method=method, params=params)
                if i:
                    data["id"] = i
                reply = await http.post(url, json=data)
                reply.raise_for_status()
                if i:
                    assert reply.json()["id"] == i
                    return reply.json()["result"]

            info = await rpc("initialize", dict(protocolVersion="2025-06-18", capabilities={},
                                                clientInfo=dict(name="ITL-test", version="1")), 1)
            http.headers["MCP-Protocol-Version"] = info["protocolVersion"]
            await rpc("notifications/initialized", {}, 0)
            for i, batch in enumerate(batches):
                count = (batch + number // 2) % 2
                package = example(template, count, batch // 2)
                rid = uuid.uuid4().hex
                start = time.monotonic()
                reply = await rpc("tools/call", dict(name="validate_bsl", arguments=dict(
                    package=package, request_id=rid)), i + 2)
                r = reply["structuredContent"]
                assert r["requestId"] == rid and r["digest"] == sha(package) and not r["nativeVerified"]
                assert r["coverage"] == {"edt": True, "syntaxcheck": False}, r["status"]
                found = any("Недостаточ" in d["message"] for d in r["findings"])
                assert found == bool(count) and (count or r["count"] == 0)
                timings.append(time.monotonic() - start)
                print("client", number, "batch", batch, "seconds", round(timings[-1], 3), flush=True)

    try:
        while not server.started:
            if service.done():
                await service
                raise RuntimeError("Server startup failed")
            await asyncio.sleep(.05)
        async with httpx.AsyncClient(trust_env=False) as http:
            assert (await http.post(url, json={})).status_code == 403
        await asyncio.gather(*(client(i, range(rounds)) for i in range(4)))
        # Simulate an owned CLI exit between requests. A previously cached check
        # must establish a new session before it can return any observation.
        last = sessions[-1]
        last.process.stdin.write(b"exit\n")
        last.process.stdin.close()
        last.process.wait(timeout=45)
        await client(0, [rounds - 1])
        assert sessions[-1] is not last
        print("passed", len(timings), "sessions", len(sessions),
              "median", round(statistics.median(timings), 3), "max", round(max(timings), 3))
    finally:
        server.should_exit = True
        await service
        sock.close()
        engine.close()
        assert all(not w.home.exists() and not w.alive() for w in sessions)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--template", type=Path, required=True)
    parser.add_argument("--private-root", type=Path, required=True)
    parser.add_argument("--rounds", type=int, default=8)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(dir=args.private_root.resolve(), prefix="canary-") as directory:
        asyncio.run(main(args.cli.resolve(), args.template.resolve(), Path(directory), args.rounds))
