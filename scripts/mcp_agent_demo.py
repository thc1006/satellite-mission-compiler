#!/usr/bin/env python3
"""Scripted demo of the MCP tool surface admitting a mission plan (paper Section IV).

A fixed sequence of real MCP tool calls through the server's ``call_tool`` API: the
plan is denied for OMP-004, the deny message names the missing field, a prepared
corrected plan is loaded and allowed, then compiled and rendered. No agent decides
anything. Each step checks its tool's result, and the script exits 1 at the first
one that does not hold.

Run:
    PATH="$PWD/.venv/bin:$PATH" \\
    .venv/bin/python scripts/mcp_agent_demo.py
Requires: fastmcp installed and the opa CLI on PATH.
"""

from __future__ import annotations

import asyncio
import json
import sys
from pathlib import Path

from orbital_mission_compiler.mcp.server import build_server
from orbital_mission_compiler.provenance import emit, opa_version

BAD = "demo_gpu_no_fallback.yaml"
FIXED = "demo_gpu_fallback_fixed.yaml"
FALLBACK_MESSAGE = "must declare fallback_resource_class"

REPO = Path(__file__).resolve().parent.parent
# The two plans and the Rego pack the deny message comes from. The transcript in
# docs/experiments/2026-07-07-mcp-agent-demo.md is the paper's Section IV evidence,
# and its whole content is a policy decision about these files -- so a run against
# an edited plan or an edited policy is a different demonstration, and nothing in
# the output would have said so.
INPUTS = (
    REPO / "configs" / "mission_plans" / BAD,
    REPO / "configs" / "mission_plans" / FIXED,
    *sorted((REPO / "configs" / "policies").glob("*.rego")),
)


class StepFailed(Exception):
    """A tool result that the later steps depend on is not the expected one."""


def _expect(step: str, holds: bool, expected: str, got: str) -> None:
    if not holds:
        raise StepFailed(f"{step}: expected {expected}; got {got}")
    print(f"    ok: {expected}")


async def _call(server, name: str, args: dict) -> dict:
    result = await server.call_tool(name, args)
    return result.structured_content


def _policy_value(step: str, result: dict) -> dict:
    try:
        return json.loads(result["raw"])["result"][0]["expressions"][0]["value"]
    except (ValueError, KeyError, IndexError, TypeError):
        raise StepFailed(f"{step}: expected an OPA decision; got {result}") from None


async def _demo(server) -> None:
    step = f"[1] validate_plan({BAD})"
    print(f"{step}  -- schema check and policy verdict on the candidate plan")
    result = await _call(server, "validate_plan", {"path": BAD})
    print("   ", result)
    rule_ids = [v.get("rule_id") for v in result.get("violations") or []]
    _expect(
        step,
        result.get("policy_allowed") is False and "OMP-004" in rule_ids,
        "policy_allowed False with an OMP-004 violation",
        f"policy_allowed {result.get('policy_allowed')!r}, rule ids {rule_ids}",
    )
    print()

    step = f"[2] explain_policy({BAD})"
    print(f"{step}  -- the Rego decision and its deny messages")
    result = await _call(server, "explain_policy", {"path": BAD})
    value = _policy_value(step, result)
    deny = value.get("deny") or []
    print("    allow:", value.get("allow"))
    for d in deny:
        print("    DENY:", d)
    # `denied` is the tool's own verdict; it is None when the decision contradicts itself.
    _expect(
        step,
        result.get("denied") is True
        and value.get("allow") is False
        and any(FALLBACK_MESSAGE in d for d in deny),
        f'denied True, allow False and a deny that says "{FALLBACK_MESSAGE}"',
        f"denied {result.get('denied')!r}, allow {value.get('allow')!r}, deny {deny}",
    )
    print()

    print(f"[3] use the prepared corrected plan {FIXED} (no tool call)")
    print("    it was written in advance and declares fallback_resource_class on the GPU step")
    print()

    step = f"[4] explain_policy({FIXED})"
    print(f"{step}  -- re-check with the corrected plan")
    result = await _call(server, "explain_policy", {"path": FIXED})
    value = _policy_value(step, result)
    deny = value.get("deny", [])
    print("    allow:", value.get("allow"), "| deny:", deny)
    _expect(
        step,
        result.get("denied") is False and value.get("allow") is True and deny == [],
        "denied False, allow True and no deny",
        f"denied {result.get('denied')!r}, allow {value.get('allow')!r}, deny {deny}",
    )
    print()

    step = f"[5] compile_plan({FIXED})"
    print(f"{step}  -- compile to WorkflowIntent IR")
    result = await _call(server, "compile_plan", {"path": FIXED})
    print("   ", result)
    count = result.get("intent_count")
    _expect(
        step,
        result.get("status") == "ok" and isinstance(count, int) and count >= 1,
        "status ok with at least one intent",
        f"status {result.get('status')!r}, intent_count {count!r}",
    )
    print()

    step = f"[6] render_argo({FIXED})"
    print(f"{step}  -- render the Argo Workflow")
    result = await _call(server, "render_argo", {"path": FIXED})
    print("   ", result)
    manifests = result.get("manifests") or []
    _expect(
        step,
        result.get("status") == "ok" and len(manifests) >= 1,
        "status ok with at least one manifest",
        f"status {result.get('status')!r}, {len(manifests)} manifests",
    )
    print()


async def main() -> int:
    emit(
        Path(__file__),
        repo=REPO,
        inputs=INPUTS,
        environment=(("opa", opa_version()),),
        # A transcript of tool calls, not a measurement: the CPU it ran on has no
        # bearing on which plan the policy denies.
        include_host=False,
    )
    server = build_server()
    print("=== Scripted MCP client: admit a mission plan ===\n")
    try:
        await _demo(server)
    except StepFailed as exc:
        print(f"FAIL: {exc}")
        return 1
    print(
        "=== scripted demo passed: the MCP tools denied the plan for OMP-004, then allowed,"
        " compiled and rendered the prepared corrected plan ==="
    )
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
