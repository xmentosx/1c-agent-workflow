"""Loopback-only MCP. The reverse proxy and its trust boundary are operator-owned."""
import argparse
import asyncio
import hashlib
import hmac
import logging
import os
from pathlib import Path
from typing import Any

import uvicorn
from mcp.server.fastmcp import Context, FastMCP

from engine import Engine, Session
from projection import MAX_BYTES, require, sha
from review import review


def application(engine, tokens, syntax_url=None):
    require(tokens and all(len(t) >= 32 and t.isascii() and not any(c.isspace() for c in t) for t in tokens))
    allowed = [hashlib.sha256(b"Bearer " + t.encode("ascii")).digest() for t in tokens]
    mcp = FastMCP("ITL validation", host="127.0.0.1", json_response=True,
                  stateless_http=True, log_level="ERROR")

    @mcp.tool()
    async def validate_bsl(package: str, request_id: str, ctx: Context) -> dict[str, Any]:
        """Compare two saved revisions. Returns advisory findings, never platform acceptance."""
        try:
            principal = ctx.request_context.request.scope["itl_principal"]
            return await review(engine, principal, package, request_id, syntax_url)
        except Exception:
            return dict(status="unavailable", requestId=request_id[:32],
                        digest=sha(package), protocol=1, nativeVerified=False)

    app = mcp.streamable_http_app()

    async def gate(scope, receive, send):
        if scope["type"] == "http":
            headers = dict(scope["headers"])
            token = hashlib.sha256(headers.get(b"authorization", b"")).digest()
            length = headers.get(b"content-length", b"")
            status = None
            if not any(hmac.compare_digest(token, known) for known in allowed):
                status = 403
            elif scope["method"] != "POST":
                status = 405
            elif not length.isdigit() or len(length) > 9 or int(length) > 2 * MAX_BYTES:
                status = 413
            if status:
                await send(dict(type="http.response.start", status=status, headers=[]))
                await send(dict(type="http.response.body", body=b""))
                return
            scope["itl_principal"] = token.hex()
        await app(scope, receive, send)

    return gate


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cli", type=Path, required=True)
    parser.add_argument("--template", type=Path, required=True)
    parser.add_argument("--private-root", type=Path, required=True)
    parser.add_argument("--port", type=int, default=18761)
    parser.add_argument("--syntax-url")
    parser.add_argument("--projects", type=int, default=12)
    parser.add_argument("--lifetime", type=int, default=300)
    args = parser.parse_args()
    tokens = os.environ.pop("ITL_EDT_KEYS", "").split(",")
    require(args.cli.is_file() and args.private_root.is_dir() and
            (args.template / "Configuration.xml").is_file())
    # No key or module data in CLI arguments, child environment or access logs.
    logging.getLogger("httpx").setLevel(logging.WARNING)
    engine = Engine(lambda: Session(args.cli.resolve(), args.template.resolve(), args.private_root.resolve()),
                    projects=args.projects, lifetime=args.lifetime)
    try:
        app = application(engine, tokens, args.syntax_url)
        uvicorn.run(app, host="127.0.0.1", port=args.port, access_log=False,
                    log_level="error", proxy_headers=False, limit_concurrency=20)
    finally:
        engine.close()


if __name__ == "__main__":
    main()
