"""scripts/mcp_agent_demo.py on the real MCP server, and with each tool result it checks broken.

The broken results wrap the real server: one tool's answer for one plan is edited and
the rest pass through, so each case fails exactly one check.
"""

import copy
import json
import runpy
from pathlib import Path
from types import SimpleNamespace

import pytest

try:
    from orbital_mission_compiler.mcp import server as mcp_server

    FASTMCP_AVAILABLE = mcp_server.FastMCP is not None
except ImportError:
    FASTMCP_AVAILABLE = False

from orbital_mission_compiler.policy import opa_available

pytestmark = [
    pytest.mark.skipif(not FASTMCP_AVAILABLE, reason="fastmcp not installed"),
    pytest.mark.skipif(not opa_available(), reason="OPA CLI not installed"),
]

SCRIPT = Path(__file__).resolve().parent.parent / "scripts" / "mcp_agent_demo.py"
BAD = "demo_gpu_no_fallback.yaml"
FIXED = "demo_gpu_fallback_fixed.yaml"
PASSED = "=== scripted demo passed: "


def _run(monkeypatch, capsys, tool=None, plan=None, edit=None) -> tuple[object, str]:
    """Run the script as __main__; edit(result) replaces the result of tool on plan."""
    real_build = mcp_server.build_server

    class Server:
        def __init__(self):
            self.real = real_build()

        async def call_tool(self, name, args):
            content = (await self.real.call_tool(name, args)).structured_content
            if (name, args["path"]) == (tool, plan):
                content = edit(copy.deepcopy(content))
            return SimpleNamespace(structured_content=content)

    monkeypatch.setattr(mcp_server, "build_server", Server)
    with pytest.raises(SystemExit) as exited:
        runpy.run_path(str(SCRIPT), run_name="__main__")
    return exited.value.code, capsys.readouterr().out


def _decision(**fields):
    """An edit that sets fields in the OPA decision explain_policy returned."""

    def edit(result):
        doc = json.loads(result["raw"])
        doc["result"][0]["expressions"][0]["value"].update(fields)
        result["raw"] = json.dumps(doc)
        return result

    return edit


UNDECIDABLE = {"status": "error", "reason": "policy_engine_unavailable", "error": "no opa"}


def test_the_real_tools_pass_every_check(monkeypatch, capsys):
    code, out = _run(monkeypatch, capsys)
    assert code == 0, out
    assert [line for line in out.splitlines() if line.startswith("    ok: ")] == [
        "    ok: policy_allowed False with an OMP-004 violation",
        '    ok: denied True, allow False and a deny that says "must declare fallback_resource_class"',
        "    ok: denied False, allow True and no deny",
        "    ok: status ok with at least one intent",
        "    ok: status ok with at least one manifest",
    ]
    assert "FAIL" not in out
    assert out.splitlines()[-1].startswith(PASSED)
    # The runner's environment marker for mcp-agent-demo.
    assert any(line.startswith("  opa            : ") for line in out.splitlines())


@pytest.mark.parametrize(
    ("tool", "plan", "edit", "step", "got"),
    [
        ("validate_plan", BAD, lambda r: {**r, "policy_allowed": True}, 1,
         "policy_allowed True, rule ids ['OMP-004']"),
        ("validate_plan", BAD,
         lambda r: {**r, "violations": [{**v, "rule_id": "OMP-001"} for v in r["violations"]]}, 1,
         "policy_allowed False, rule ids ['OMP-001']"),
        ("validate_plan", BAD, lambda r: UNDECIDABLE, 1, "policy_allowed None, rule ids []"),
        ("explain_policy", BAD, _decision(allow=True), 2,
         "denied True, allow True, deny ['accelerator step"),
        ("explain_policy", BAD, _decision(deny=["priority must be an integer"]), 2,
         "denied True, allow False, deny ['priority must be an integer']"),
        ("explain_policy", BAD, lambda r: {**r, "denied": None, "error": "disagrees"}, 2,
         "denied None, allow False, deny ['accelerator step"),
        ("explain_policy", BAD, lambda r: UNDECIDABLE, 2, "{'status': 'error'"),
        ("explain_policy", FIXED, _decision(allow=False), 4, "denied False, allow False, deny []"),
        ("explain_policy", FIXED, _decision(deny=["x"]), 4, "denied False, allow True, deny ['x']"),
        # A pack whose violations disagree with allow and deny: the tool says denied None.
        ("explain_policy", FIXED, lambda r: {**r, "denied": None, "error": "disagrees"}, 4,
         "denied None, allow True, deny []"),
        ("compile_plan", FIXED, lambda r: {**r, "status": "denied"}, 5,
         "status 'denied', intent_count 1"),
        ("compile_plan", FIXED, lambda r: {**r, "intent_count": 0}, 5,
         "status 'ok', intent_count 0"),
        ("render_argo", FIXED, lambda r: {**r, "status": "denied"}, 6, "status 'denied', 1 manifests"),
        ("render_argo", FIXED, lambda r: {**r, "manifests": []}, 6, "status 'ok', 0 manifests"),
    ],
)
def test_a_result_that_does_not_hold_stops_the_demo(monkeypatch, capsys, tool, plan, edit, step, got):
    code, out = _run(monkeypatch, capsys, tool, plan, edit)
    assert code == 1, out
    (fail,) = [line for line in out.splitlines() if line.startswith("FAIL: ")]
    assert fail.startswith(f"FAIL: [{step}] {tool}({plan}): expected "), fail
    assert f"; got {got}" in fail, fail
    assert PASSED not in out
