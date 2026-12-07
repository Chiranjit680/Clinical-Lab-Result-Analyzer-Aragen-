"""MCP client used by the agent. Connects to the separately deployed MCP tool
service (analyzerMcpService) over streamable HTTP once at FastAPI startup and
keeps one session open for the app's lifetime — every agent tool call goes
through this client.

The tool service is its own container, so it may still be starting when the
analyzer boots, and it may restart underneath a running analyzer. Startup
therefore retries until MCP_CONNECT_TIMEOUT, and a call that fails at the
transport level reconnects once and is retried. Tool-level errors (the server
answered, the tool raised) are never retried.
"""

import asyncio
import contextlib
import json
import logging
import os
import time
from typing import Any, Dict, Optional

import httpx
from mcp import ClientSession
from mcp.client.streamable_http import streamable_http_client
from mcp.shared.exceptions import McpError

logger = logging.getLogger("agent.mcp_client")

DEFAULT_URL = "http://127.0.0.1:8001/mcp"


def _root_cause(exc: BaseException) -> str:
    """anyio wraps transport failures in ExceptionGroups ("unhandled errors in
    a TaskGroup"), which says nothing useful in a log line. Report the first
    leaf instead, e.g. ConnectError: All connection attempts failed."""
    while isinstance(exc, BaseExceptionGroup) and exc.exceptions:
        exc = exc.exceptions[0]
    return f"{type(exc).__name__}: {exc}"


class MCPToolError(RuntimeError):
    """The server ran the tool and reported a failure. Not a connectivity problem."""


class MCPToolClient:
    def __init__(self, url: Optional[str] = None) -> None:
        self.url = url or os.environ.get("MCP_SERVER_URL", DEFAULT_URL)
        self._stack: Optional[contextlib.AsyncExitStack] = None
        self.session: Optional[ClientSession] = None
        self._started = False
        self._reconnect_lock = asyncio.Lock()

    async def _connect(self) -> None:
        stack = contextlib.AsyncExitStack()
        try:
            # Tool calls make LLM requests with retries and a fallback provider,
            # and translate_to_english makes several in sequence, so one call
            # can legitimately take minutes (200s+ observed on a Gemini
            # fallback). The read timeout has to cover that or slow-but-healthy
            # calls are cut off; the stdio transport this replaced had none.
            http = await stack.enter_async_context(
                httpx.AsyncClient(
                    timeout=httpx.Timeout(
                        float(os.environ.get("MCP_HTTP_TIMEOUT", "30")),
                        read=float(os.environ.get("MCP_READ_TIMEOUT", "600")),
                    ),
                    follow_redirects=True,
                )
            )
            read, write, _ = await stack.enter_async_context(streamable_http_client(self.url, http_client=http))
            session = await stack.enter_async_context(ClientSession(read, write))
            await session.initialize()
        except BaseException:
            await stack.aclose()
            raise
        self._stack, self.session = stack, session

    async def _disconnect(self) -> None:
        stack, self._stack, self.session = self._stack, None, None
        if stack is not None:
            with contextlib.suppress(Exception):
                await stack.aclose()

    async def start(self) -> None:
        deadline = time.monotonic() + float(os.environ.get("MCP_CONNECT_TIMEOUT", "60"))
        delay = 0.5
        while True:
            try:
                await self._connect()
                self._started = True
                logger.info("connected to MCP tool service at %s", self.url)
                return
            except Exception as exc:
                if time.monotonic() + delay > deadline:
                    raise RuntimeError(
                        f"could not reach the MCP tool service at {self.url} "
                        f"(is analyzerMcpService running? set MCP_SERVER_URL): {_root_cause(exc)}"
                    ) from exc
                logger.info("MCP tool service not ready at %s (%s); retrying in %.1fs", self.url, _root_cause(exc), delay)
                await asyncio.sleep(delay)
                delay = min(delay * 2, 5.0)

    async def stop(self) -> None:
        self._started = False
        await self._disconnect()

    async def _reconnect(self, broken: Optional[ClientSession]) -> None:
        async with self._reconnect_lock:
            # Concurrent calls that failed on the same broken session reconnect
            # once between them, not once each.
            if self.session is not broken and self.session is not None:
                return
            await self._disconnect()
            await self._connect()
            logger.info("reconnected to MCP tool service at %s", self.url)

    async def call_tool(self, name: str, arguments: Dict[str, Any]) -> Dict[str, Any]:
        if not self._started:
            raise RuntimeError("MCP client not started")

        session = self.session
        try:
            if session is None:
                raise ConnectionError("no MCP session")
            result = await session.call_tool(name, arguments)
        except McpError:
            # A JSON-RPC error response: the server is reachable and said no
            # (unknown tool, bad arguments). Reconnecting would not change that.
            raise
        except Exception as exc:
            logger.warning("MCP call '%s' failed (%s); reconnecting once", name, _root_cause(exc))
            await self._reconnect(session)
            result = await self.session.call_tool(name, arguments)

        if result.isError:
            text = "".join(
                getattr(block, "text", "") for block in result.content if getattr(block, "type", None) == "text"
            )
            raise MCPToolError(f"MCP tool '{name}' failed: {text or 'unknown error'}")

        structured = getattr(result, "structuredContent", None)
        if structured is not None:
            return structured

        for block in result.content:
            if getattr(block, "type", None) == "text":
                try:
                    return json.loads(block.text)
                except json.JSONDecodeError:
                    return {"text": block.text}
        return {}
