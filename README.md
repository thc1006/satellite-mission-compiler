# Satellite Mission Compiler

A ground-side, cloud-native mission plan compiler for satellite operations. Validates structured mission plans, applies OPA/Rego policy guardrails, and renders admission-ready Argo Workflow and Kueue Job artifacts before anything reaches an onboard orchestrator.

[![CI](https://github.com/thc1006/satellite-mission-compiler/actions/workflows/ci.yml/badge.svg)](https://github.com/thc1006/satellite-mission-compiler/actions/workflows/ci.yml)
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.19389694.svg)](https://doi.org/10.5281/zenodo.19389694)
![Python](https://img.shields.io/badge/python-%3E%3D3.12-blue)
[![License: EUPL-1.2](https://img.shields.io/badge/license-EUPL--1.2-blue)](LICENSE)

---

## Why this exists

The [ORCHIDE](https://orchide-project.eu/) project (EU Horizon, ending May 2026) builds an onboard platform for satellite edge computing. Its D3.1 architecture document scopes the on-satellite orchestrator to the "Deferred Phase" -- it executes mission plans but does not itself generate, validate, or compile them.

This project fills that gap on the open-source side: it provides a ground-side toolchain that produces validated, policy-checked, admission-ready workflow artifacts from structured satellite mission plans -- an open-source complement to the consortium's own (closed-source) ground SDK and simulator, which publish no mission-plan schema or policy layer.

## What it does

- Parses and validates mission plans aligned with ORCHIDE KubeCon EU 2026 slide 9 format
- Enforces 10 OPA/Rego policy guardrails (priority, resource class, visibility, landscape type)
- Compiles mission plans through a typed IR (WorkflowIntent) with resource hints
- Renders Argo Workflow DAGs (sequential and parallel execution modes)
- Renders Kueue-compatible Jobs with GPU/FPGA admission metadata
- Exposes 6 MCP tools for AI agent integration (validate, compile, render, explain, diff, timeline conflicts)
- Defines 21 Pydantic interface contracts for simulation, packaging, and platform services

## What it is not

This is not a flight-ready onboard satellite runtime. It does not implement radiation hardening, full HA, OTA update guarantees, or real storage/monitoring integrations. It complements onboard platforms such as ORCHIDE rather than replacing them.

## Quick start

```bash
git clone https://github.com/thc1006/satellite-mission-compiler.git
cd satellite-mission-compiler
uv sync --locked --extra dev --extra mcp
. .venv/bin/activate  # the smoke scripts run python3 from PATH
make test        # run the test suite
make eval        # run golden translation checks
make opa-smoke   # OPA policy evaluation (requires opa CLI)
make argo-smoke  # Argo manifest lint (requires argo CLI)
```

Python 3.12 or newer. `uv sync` installs the versions in `uv.lock`;
`pip install -e ".[dev]"` in a virtual environment also works, with only the
direct dependencies pinned. The policy, CLI and lint tests also need the `opa`
and `argo` CLIs on `PATH`, at the versions in [docs/07](docs/07_installation_matrix.md).

## Live cluster validation (optional)

For end-to-end validation against a real cluster:

```bash
bash scripts/install_argo.sh
bash scripts/install_kueue.sh
bash scripts/kueue_demo_apply.sh
make k8s-smoke
```

`k8s-smoke` uses a dedicated Argo runtime service account (`orbital-workflow-runner`) and checks Kueue admission via workload labels bound to the submitted Job UID.
`NAMESPACE` override requires equivalent runtime RBAC (including `orbital-workflow-runner` ServiceAccount + RoleBinding for `workflowtaskresults`) applied in that same namespace.

Useful runtime overrides:

```bash
NAMESPACE=orbital-demo \
QUEUE=orbital-demo-local \
ARGO_SERVICE_ACCOUNT=orbital-workflow-runner \
ARGO_TIMEOUT_SECONDS=120 \
KUEUE_ADMISSION_TIMEOUT_SECONDS=60 \
KUEUE_COMPLETION_TIMEOUT_SECONDS=120 \
make k8s-smoke
```

Note: live-cluster checks are environment-coupled and can fail on shared or CPU-constrained single-node clusters even when compiler logic is correct.

## Architecture

```
Mission Plan YAML
  --> Schema Validation (Pydantic)
  --> Policy Guard (OPA/Rego)
  --> Workflow Intent IR
  --> Argo Workflow YAML    (sequential or parallel DAG)
  --> Kueue Job YAML        (optional admission mapping)
  --> MCP Tools             (optional, for AI agents)
```

This repo produces rendered YAML artifacts. It does not deploy to or control a live cluster. See [docs/04_architecture.md](docs/04_architecture.md) for the full source-to-ORCHIDE-slide mapping.

### Fail-closed admission gate

The policy layer runs on **every** plan before any artifact is produced. The CLI `compile` / `render-argo` / `render-kueue` commands and the MCP `compile_plan` / `render_argo` tools are **fail-closed by default**: a plan that violates a policy rule yields no artifact and a non-zero exit (CLI) or a `{"status": "denied", ...}` result (MCP), with the typed violations (`rule`/`rule_id`/`severity`/`provenance`/`path`/`message`) surfaced for triage.

`render-argo --argo-lint` additionally runs the official `argo lint` over the rendered manifests and publishes them only if it passes; a rejected render leaves the output directory unchanged. It is opt-in, so the Argo CLI stays optional.


Two interchangeable policy engines back the gate, selected with `--policy-engine`:

- **`opa`** (default for the CLI artifact commands) executes the versioned, independently-auditable Rego bundle — the same policy-as-code artifact an external reviewer runs with `opa eval`, honouring `--bundle` / `--decision`. It **fails closed** if `opa` is unavailable or returns no decision (a distinct non-zero exit); it never silently downgrades.
- **`baseline`** is the proven-equivalent in-process mirror (no subprocess), used for offline/CI use and as the library default. The two engines are asserted to produce identical typed violations on well-formed inputs and identical accept/reject decisions on all inputs.

The four stages remain independent modules callable in isolation (schema, policy, IR, renderer); an explicit `--unsafe-skip-policy` flag (CLI) / `unsafe_skip_policy=True` argument (MCP, honoured only when the server sets `ORBITAL_MCP_ALLOW_POLICY_BYPASS=1`, since the calling agent is untrusted) bypasses the gate for development and forfeits the pre-uplink guarantee. The standalone `policy` subcommand and `opa_smoke.sh` also gate on the decision (non-zero exit on any deny), so they are usable in CI.

On denial the compiler writes **no** new artifact; a file that already exists at the output path is left untouched (it is not deleted, to avoid destroying a prior valid artifact). Consumers should key on the exit code / `denied` status, not on file existence alone.

### Opt-in render flags

All of these are off by default, so the default render is unchanged by them.

| Flag | Command | What it does |
|---|---|---|
| `--priority-class` | `render-kueue` | Labels the Job `kueue.x-k8s.io/priority-class` (mission priority → ORCHIDE tier → class name), which is the field Kueue resolves into the `spec.priority` it sorts a ClusterQueue on. The named class must already exist, so pair it with `--emit-priority-classes` and apply those first. A Job that names a missing class is created, but Kueue creates no Workload for it and it stays suspended. On Kueue v0.21.1 `scripts/validate_kueue_missing_priority_class.sh` checks that the Workload appears within 2 s of the class being created, by the API server's one-second timestamps; earlier releases could take up to about 17 minutes ([v0.21.1 release notes](https://github.com/kubernetes-sigs/kueue/releases/tag/v0.21.1)). |
| `--emit-priority-classes` | `render-kueue` | Also writes `workload-priority-classes.yaml`, the four cluster-scoped `WorkloadPriorityClass` objects, one per ORCHIDE tier. |
| `--priority-class-prefix` | `render-kueue` | Prefix for both the class names and the Job label, defaulting to `orbital-`. The objects are cluster-scoped, so an installation sharing a cluster with another copy sets its own here rather than overwriting the other's classes. |
| `--dra-fallback` | `render-argo` | Wires the accelerator-fallback step to a DRA `firstAvailable` ResourceClaimTemplate through `podSpecPatch`, and emits the template alongside the Workflow as one multi-doc file. This is scheduler-level GPU→CPU fallback; the default remains the runtime environment-variable switch. Kueue does not admit a `firstAvailable` request whose alternatives map to different logical resources, as the GPU and CPU legs do, and the CPU leg needs a cluster running dra-driver-cpu; see `docs/07_installation_matrix.md`. |
| `--argo-resource-claims` | `render-argo` | With `--dra-fallback`, declares the step's claim in the template's own `resourceClaims` field instead of `podSpecPatch`. Needs Argo Workflows v4.1.0 or later, for the controller, the CRD and the `argo` CLI that lints it: v4.0.x has no such field, and `argo lint` v4.0.1 rejects it as unknown. |
| `--dra-cpu-device-class`, `--dra-cpu-capacity-key` | `render-argo`, `render-kueue` | With `--dra-fallback`, the DeviceClass and the capacity key of the claim's CPU leg. The defaults, `dra.cpu` and `dra.cpu/cpu`, are dra-driver-cpu 0.3.x's; for 0.4.0 pass `cpu.kubernetes.io` and `cpu`. See `docs/07_installation_matrix.md`. |

`--priority-class` makes a plan's priority visible to Kueue's queue sorting. Whether an
onboard executor acts on that priority is out of scope here, and preemption and cohort
borrowing, which read the same field, are not exercised by this repository's live checks.

### Output directory flags

`render-argo` and `render-kueue` publish into `--output-dir` under a lock, so two renders into one directory publish one at a time. `--help` on either command gives the details.

| Flag | Command | What it does |
|---|---|---|
| `--prune` | both | Deletes files an earlier render wrote and this one did not. Without it they are listed under `stale` and kept. Only files with this tool's labels are touched. |
| `--prune-global` | `render-kueue` | With `--prune`, also removes a stale `WorkloadPriorityClass` file written under this `--priority-class-prefix`. Without it that file is listed and kept. |
| `--lock-timeout` | both | Seconds to wait for the lock; default 150. A timeout exits 2. |
| `--lock-dir` | both | Absolute directory for the lock file; default `/tmp`. A directory other users can write to is refused unless it has the sticky bit. |
| `--lock-key` | both | Names the lock instead of the output path, for writers that mount one volume at different paths. |
| `--staging-dir` | both | Absolute directory to assemble the render in, on the same filesystem as the output; default beside the output directory. |
| `--service-account` | `render-argo` | Sets `spec.serviceAccountName` on the Workflow. |

`render-kueue` defaults to `--queue orbital-demo-local` and `--namespace orbital-demo`. `inspect` prints the workflow intents without running the policy gate, so it shows intents for a plan that `compile` would deny.

## Project structure

```
src/orbital_mission_compiler/   Core: schemas, compiler, policy, CLI, MCP
configs/mission_plans/          Sample YAML mission plans
configs/policies/               OPA/Rego policy rules
contracts/                      Interface contracts (simulation, packaging, platform services)
evals/golden/                   Golden translation test fixtures
tests/                          Unit and integration test suite
scripts/                        Smoke tests, install helpers, demo scripts
.claude/                        Agent configs, hooks, skills, commands
docs/                           Architecture and research documents
```

## ORCHIDE alignment

This project is grounded in the KubeCon EU 2026 presentation "Bringing Cloud-Native PaaS to Space" and ORCHIDE deliverables D2.2/D3.1. [docs/14_traceability_matrix.md](docs/14_traceability_matrix.md) maps each schema field, enum value, policy rule and resource-hint key to an ORCHIDE slide or document section, or marks it author-imposed. See [docs/00_transcript_grounding.md](docs/00_transcript_grounding.md) and [docs/13_market_positioning.md](docs/13_market_positioning.md).

| This project (ground-side) | ORCHIDE (onboard) |
|---|---|
| Mission plan schema validation | Receives plan via IF SO_MIS_DP |
| OPA/Rego policy guardrails | No policy-as-code |
| Argo Workflow + Kueue rendering | Custom Translation Layer (embedded) |
| MCP agent interface | No agent interface |

## Development

All changes follow test-first development. See [AGENTS.md](AGENTS.md) for TDD rules, [docs/06_execution_plan.md](docs/06_execution_plan.md) for the phased roadmap, and [CHANGELOG.md](CHANGELOG.md) for version history.

```bash
make verify      # File structure + syntax check
make test        # Unit tests
make eval        # Golden translation evals
make lint        # Ruff linter
```

## Citation

If you use this project in academic work, please cite:

```bibtex
@software{satellite_mission_compiler,
  title     = {Satellite Mission Compiler},
  doi       = {10.5281/zenodo.19389694},
  url       = {https://github.com/thc1006/satellite-mission-compiler},
  publisher = {Zenodo},
  year      = {2026}
}
```

## License

Licensed under the [European Union Public Licence v1.2 (EUPL-1.2)](LICENSE).
