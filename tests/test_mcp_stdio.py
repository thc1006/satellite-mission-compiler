"""The MCP server as a client starts it: `python -m ... mcp.server` over stdio.

The other MCP tests call `build_server()` in process, so `main()` and the stdio
transport ran only by hand.
"""

import asyncio
import os
import sys
from pathlib import Path

import pytest

fastmcp = pytest.importorskip("fastmcp")
from fastmcp.client.transports import StdioTransport  # noqa: E402

from orbital_mission_compiler.mcp import server as server_module  # noqa: E402
from orbital_mission_compiler.mcp.server import build_server  # noqa: E402

_SRC = Path(__file__).resolve().parent.parent / "src"


def _over_stdio(tmp_path, engine: str):
    async def session():
        transport = StdioTransport(
            command=sys.executable,
            args=["-m", "orbital_mission_compiler.mcp.server"],
            # The SDK passes the server only a minimal environment.
            env={"PYTHONPATH": str(_SRC), "ORBITAL_MCP_POLICY_ENGINE": engine,
                 "PATH": os.environ.get("PATH", "")},
            cwd=str(tmp_path),
        )
        async with fastmcp.Client(transport) as client:
            tools = sorted(t.name for t in await client.list_tools())
            ok = await client.call_tool("validate_plan", {"path": "sample_gpu_cpu_fallback.yaml"})
            denied = await client.call_tool("validate_plan", {"path": "demo_gpu_no_fallback.yaml"})
            return tools, ok.structured_content, denied.structured_content

    return asyncio.run(session())


@pytest.mark.parametrize("engine", ["baseline", "opa"])
def test_main_serves_every_tool_over_stdio(tmp_path, engine):
    tools, ok, denied = _over_stdio(tmp_path, engine)

    in_process = sorted(t.name for t in asyncio.run(build_server().list_tools()))
    assert tools == in_process
    assert ok["policy_allowed"] is True and not ok["violations"], ok
    assert denied["policy_allowed"] is False and denied["violations"], denied


def test_main_starts_without_the_banner(monkeypatch):
    runs = []

    class Server:
        def run(self, **kwargs):
            runs.append(kwargs)

    monkeypatch.setattr(server_module, "build_server", Server)
    monkeypatch.delenv("MCP_TRANSPORT", raising=False)
    server_module.main()
    assert runs == [{"transport": "stdio", "show_banner": False}]
