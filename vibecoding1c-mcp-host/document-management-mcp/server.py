"""Read-only HTTP MCP with configured client admission and an owner-local scheduler."""
from __future__ import annotations

import asyncio
import hmac
import logging
import os
from contextlib import asynccontextmanager

from fastmcp import FastMCP
from fastmcp.exceptions import ToolError
from fastmcp.server.dependencies import get_http_headers
from fastmcp.tools.tool import ToolResult
from mcp.types import TextContent

from do_service import Service, load_config

ANNOTATIONS = {"readOnlyHint": True, "destructiveHint": False}
LOG = logging.getLogger("document-management-mcp")


def create_mcp(service, token, sync_interval=300, background=True):
    async def run(method, idle, active):
        while True:
            try:
                working = await asyncio.to_thread(method)
            except Exception:
                LOG.error("Scheduled operation %s failed; verify the component state.", method.__name__)
                working = False
            await asyncio.sleep(active if working else idle)

    @asynccontextmanager
    async def lifespan(_server):
        jobs = []
        if background:
            jobs = [
                asyncio.create_task(run(service.synchronize, sync_interval, sync_interval)),
                asyncio.create_task(run(service.extract_batch, 2, 0.1)),
                asyncio.create_task(run(service.embed_batch, 10, 0.2)),
            ]
        try:
            yield {}
        finally:
            for job in jobs:
                job.cancel()
            await asyncio.gather(*jobs, return_exceptions=True)

    mcp = FastMCP("itl-document-management-mcp", stateless_http=True, lifespan=lifespan)
    read_slots = asyncio.Semaphore(3)

    async def invoke(method, **arguments):
        if token is not None:
            header = get_http_headers().get("authorization", "")
            if not hmac.compare_digest(header.encode("utf-8"), f"Bearer {token}".encode("utf-8")):
                raise ToolError("Access denied.") from None
        try:
            async with read_slots:
                data = await asyncio.to_thread(method, **arguments)
        except ValueError as exc:
            code = str(exc)
            if code not in ("invalid_navigation_link", "invalid_cursor", "invalid_search_query",
                            "invalid_search_parameters"):
                code = "operation_failed"
            raise ToolError(code) from None
        except Exception:
            raise ToolError("operation_failed") from None
        return ToolResult(content=[TextContent(type="text", text="Result is in structuredContent.")],
                          structured_content=data)

    @mcp.tool(annotations=ANNOTATIONS)
    def health():
        """Transport probe. Contains no source, corpus or index information."""
        return {"ok": True}

    @mcp.tool(annotations=ANNOTATIONS)
    async def search_documents(query: str, mode: str = "meaning", limit: int = 10, offset: int = 0):
        """Search internal documents and attached files. Modes: meaning or exact. Quote a literal phrase. Follow next_offset for more matches."""
        return await invoke(service.search, query=query, mode=mode, limit=limit, offset=offset)

    @mcp.tool(annotations=ANNOTATIONS)
    async def read_document(navigation_link: str, file_id: str | None = None, cursor: str | None = None):
        """Read a live card by its 1C navigation link. Select a file_id to read text, then follow next_cursor."""
        return await invoke(service.read, navigation_link=navigation_link, file_id=file_id, cursor=cursor)

    @mcp.tool(annotations=ANNOTATIONS)
    async def document_index_status():
        """Show synchronization freshness, extraction and semantic coverage."""
        return await invoke(service.status)

    return mcp


def main():
    config = load_config(os.environ.get("DOCUMENT_MANAGEMENT_CONFIG", "/config/settings.json"))
    service = Service.from_config(config, os.environ.get("DOCUMENT_MANAGEMENT_INDEX", "/data/index.sqlite3"))
    create_mcp(service, config["client_token"], config["sync_interval_seconds"]).run(
        transport="http", host="0.0.0.0", port=8000, uvicorn_config={"access_log": False})


if __name__ == "__main__":
    main()
