"""Bounded JSON-RPC driver for synthetic client fixtures only."""

import json
import subprocess
import threading


class Client:
    def __init__(self, cmd, env, cwd, *, allow_memory_fixture=False, budget=90):
        self.allow_memory_fixture = allow_memory_fixture
        self.p = subprocess.Popen(
            cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env, cwd=cwd
        )
        self.i = 0
        self.timer = threading.Timer(budget, self.p.kill)
        self.timer.start()
        self.confirmations = []
        self.init = self.request(
            "initialize",
            {
                "protocolVersion": "2025-11-25",
                "capabilities": {"elicitation": {"form": {}}},
                "clientInfo": {"name": "local", "version": "1"},
            },
        )
        self.send({"method": "notifications/initialized", "params": {}})

    def send(self, obj):
        self.p.stdin.write(
            (json.dumps(dict(jsonrpc="2.0", **obj), ensure_ascii=False) + "\n").encode()
        )
        self.p.stdin.flush()

    def request(self, method, params):
        self.i += 1
        self.send({"id": self.i, "method": method, "params": params})
        while True:
            data = self.p.stdout.readline()
            if not data:
                raise RuntimeError("local server closed")
            obj = json.loads(data.decode("utf-8-sig"))
            if obj.get("method") == "elicitation/create":
                if not self.allow_memory_fixture or "memory." not in obj["params"]["message"]:
                    raise RuntimeError(
                        "Unexpected action requested from read-only qualification session"
                    )
                self.confirmations.append(obj["id"])
                self.send(
                    {"id": obj["id"], "result": {"action": "accept", "content": {"approved": True}}}
                )
            elif obj.get("id") == self.i:
                assert "error" not in obj, obj.get("error")
                return obj["result"]

    def close(self):
        self.p.stdin.close()
        self.p.wait(timeout=100)
        self.timer.cancel()

    def execute(self, code, incomplete=False):
        return self._program("execute", code, incomplete)

    def execute_write(self, code, incomplete=False):
        return self._program("execute_write", code, incomplete)

    def _program(self, tool, code, incomplete):
        result = self.request("tools/call", {"name": tool, "arguments": {"code": code}})[
            "structuredContent"
        ]
        assert result["incomplete"] == incomplete, (result.get("outcomes"), result.get("error"))
        self.last = result
        return result.get("result")
