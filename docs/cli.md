# CLI reference

The command line is `python -m orbital_mission_compiler.cli`, with the subcommands
`compile`, `inspect`, `policy`, `render-argo` and `render-kueue`; `--help` on each gives
every flag. This page covers what `--help` cannot say in one line.

## Policy gate

The CLI `compile` / `render-argo` / `render-kueue` commands and the MCP `compile_plan` / `render_argo` tools are fail-closed by default: a plan that violates a policy rule yields no artifact and a non-zero exit (CLI) or a `{"status": "denied", ...}` result (MCP), with the typed violations (`rule`/`rule_id`/`severity`/`provenance`/`path`/`message`) surfaced for triage.

`render-argo --argo-lint` also runs the official `argo lint` over the rendered manifests and publishes them only if it passes; a rejected render leaves the output directory unchanged. It is opt-in, so the Argo CLI stays optional.


Two interchangeable policy engines back the gate, selected with `--policy-engine`:

- `opa`, the default for the CLI commands, runs the Rego bundle, the same files anyone can run with `opa eval`, and honours `--bundle` and `--decision`. If `opa` is missing or returns no decision the command exits 2; it does not fall back to the other engine.
- `baseline` is an in-process copy of the same rules (no subprocess) and the default of the Python library and the MCP server. Tests assert that the two engines give the same typed violations on well-formed input and the same accept or deny decision on the inputs the parity tests use.

The four stages remain independent modules callable in isolation (schema, policy, IR, renderer); an explicit `--unsafe-skip-policy` flag (CLI) / `unsafe_skip_policy=True` argument (MCP, honoured only when the server sets `ORBITAL_MCP_ALLOW_POLICY_BYPASS=1`, since the calling agent is untrusted) bypasses the gate for development and forfeits the pre-uplink guarantee. The standalone `policy` subcommand and `opa_smoke.sh` also gate on the decision (non-zero exit on any deny), so they are usable in CI.

On denial the compiler writes no new artifact; a file that already exists at the output path is left untouched (it is not deleted, to avoid destroying a prior valid artifact). Consumers should key on the exit code / `denied` status, not on file existence alone.


## Opt-in render flags

All of these are off by default, so the default render is unchanged by them.

| Flag | Command | What it does |
|---|---|---|
| `--priority-class` | `render-kueue` | Labels the Job `kueue.x-k8s.io/priority-class` (mission priority to ORCHIDE tier to class name), which is the field Kueue resolves into the `spec.priority` it sorts a ClusterQueue on. The named class must already exist, so pair it with `--emit-priority-classes` and apply those first. A Job that names a missing class is created, but Kueue creates no Workload for it and it stays suspended. On Kueue v0.21.1 `scripts/validate_kueue_missing_priority_class.sh` checks that the Workload appears within 2 s of the class being created, by the API server's one-second timestamps; earlier releases could take up to about 17 minutes ([v0.21.1 release notes](https://github.com/kubernetes-sigs/kueue/releases/tag/v0.21.1)). |
| `--emit-priority-classes` | `render-kueue` | Also writes `workload-priority-classes.yaml`, the four cluster-scoped `WorkloadPriorityClass` objects, one per ORCHIDE tier. |
| `--priority-class-prefix` | `render-kueue` | Prefix for both the class names and the Job label, defaulting to `orbital-`. The objects are cluster-scoped: an installation that shares a cluster with another copy sets its own prefix here and leaves the other's classes alone. |
| `--dra-fallback` | `render-argo` | Wires the accelerator-fallback step to a DRA `firstAvailable` ResourceClaimTemplate through `podSpecPatch`, and emits the template alongside the Workflow as one multi-doc file. This is scheduler-level GPU-to-CPU fallback; without the flag the step carries only environment variables and the plan's preferred node affinity. The CPU leg needs a cluster running dra-driver-cpu. When `gpu.nvidia.com` and `dra.cpu` are separate Kueue resources, as the Kueue install step in `docs/07_installation_matrix.md` maps them, Kueue does not admit a `firstAvailable` request with one alternative of each; with both mapped to one resource, Kueue v0.21.1 admits it and charges it once. See `docs/07_installation_matrix.md`. |
| `--dra-fallback` | `render-kueue` | Also writes the `firstAvailable` claim template for a GPU step with a CPU fallback, in its own `*-scheduler-fallback.yaml`, for a consumer outside Kueue; the Job keeps its `exactly` GPU claim. |
| `--argo-resource-claims` | `render-argo` | With `--dra-fallback`, declares the step's claim in the template's own `resourceClaims` field instead of `podSpecPatch`. Needs Argo Workflows v4.1.0 or later, for the controller, the CRD and the `argo` CLI that lints it: v4.0.x has no such field, and `argo lint` v4.0.1 rejects it as unknown. |
| `--dra-cpu-device-class`, `--dra-cpu-capacity-key` | `render-argo`, `render-kueue` | With `--dra-fallback`, the DeviceClass and the capacity key of the claim's CPU leg. The defaults, `dra.cpu` and `dra.cpu/cpu`, are dra-driver-cpu 0.3.x's; for 0.4.0 pass `cpu.kubernetes.io` and `cpu`. See `docs/07_installation_matrix.md`. |

`--priority-class` makes a plan's priority visible to Kueue's queue sorting. Whether an
onboard executor acts on that priority is out of scope here, and preemption and cohort
borrowing, which read the same field, are not exercised by this repository's live checks.


## Output directory flags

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

## Live cluster validation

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

