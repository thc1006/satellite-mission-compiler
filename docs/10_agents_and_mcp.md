# 10_agents_and_mcp

## Why MCP is included
The user explicitly asked for agentic workflow support. This repo therefore includes:
- an optional FastMCP-based server,
- Claude-oriented subagent briefs under `.claude/agents/`,
- command snippets under `.claude/commands/`.

## Intended usage
- `validate_plan(path)` — reports both schema validity and policy admissibility, so a denied plan is visible before anything is compiled
- `compile_plan(path)` — compile plan and summarize generated intents
- `render_argo(path)` — render Argo Workflow manifests
- `explain_policy(path)` — evaluate OPA policy against a plan
- `diff_plans(a, b)` — structural diff between two plans
- `check_timeline_conflicts(path)` — overlapping acquisition windows

`compile_plan` and `render_argo` are fail-closed: a policy-denied plan produces no artifact and returns the typed violations. The directory the server reads plans from is `ORBITAL_MCP_PLAN_ROOT` (the checkout layout is only its default).

## Running the server
Install the `mcp` extra and start the server with `python -m orbital_mission_compiler.mcp.server`. It reads these environment variables:

| Variable | Default | Effect |
|---|---|---|
| `ORBITAL_MCP_POLICY_ENGINE` | `baseline` | Engine for `validate_plan`, `compile_plan` and `render_argo`: `baseline` (in-process) or `opa` (same verdicts as the CLI, needs the `opa` binary). Any other value makes those tools return `policy_engine_unavailable`. Read at startup. `explain_policy` always runs OPA. |
| `ORBITAL_MCP_ALLOW_POLICY_BYPASS` | unset | `1` lets `compile_plan` and `render_argo` honour `unsafe_skip_policy=True`. For development servers only. |
| `ORBITAL_MCP_PLAN_ROOT` | `configs/mission_plans` in the checkout | Directory the tools may read plans from. |
| `MCP_TRANSPORT` | `stdio` | Passed to FastMCP's `run(transport=...)`. `docs/15_threat_model.md` assumes stdio. |

## Positioning among space MCP servers
As of April 2026, 15+ space-related MCP servers exist (Orbit-MCP, IO Aerospace, NASA API, STK, Copernicus, etc.), but all focus on data reading (orbit calculations, imagery access). This project's MCP server is the only one that performs workflow production — compiling mission plans into deployable K8s artifacts with policy validation. See docs/13_market_positioning.md for the full landscape.

## Why this improves reliability
Long-running development often fails because context drifts. MCP + subagent files help keep:
- transcript grounding,
- architecture decisions,
- validation sequences,
- and tooling constraints
available to coding agents as explicit artifacts.
