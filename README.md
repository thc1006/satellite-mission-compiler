# Satellite Mission Compiler

[![CI](https://github.com/thc1006/satellite-mission-compiler/actions/workflows/ci.yml/badge.svg)](https://github.com/thc1006/satellite-mission-compiler/actions/workflows/ci.yml)
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.19389694.svg)](https://doi.org/10.5281/zenodo.19389694)
[![License: EUPL-1.2](https://img.shields.io/badge/license-EUPL--1.2-blue)](LICENSE)
![Python](https://img.shields.io/badge/python-%3E%3D3.12-blue)

The compiler reads a satellite mission plan written in YAML, checks it against a
schema and a set of Rego policy rules, and writes Argo Workflow and Kueue Job
manifests for Kubernetes. It is ground-side tooling, meant to run before a plan is
sent to an onboard platform such as ORCHIDE.

## Status and scope

This is research software, written for a paper at IEEE SMC-IT/SCC 2026 (see
[Citing](#citing)). The plan format is modelled on the plan ORCHIDE showed at KubeCon
EU 2026; [docs/14](docs/14_traceability_matrix.md) traces each field and rule to an
ORCHIDE source or marks it as the authors' own. ORCHIDE's own Workflow Manager
translates a plan to Argo on board ([docs/00](docs/00_transcript_grounding.md)); this
compiler does the checking and rendering on the ground. The current results come from
one Kubernetes node running Kubernetes v1.38.0, Kueue v0.21.1, Argo Workflows v4.1.7,
the NVIDIA DRA driver (chart 0.5.1, one GPU), dra-driver-cpu 0.3.1 and OPA 1.23.3. The
test suite passes on Python 3.12 through 3.15.

What it does not do:

- It writes manifests. It does not apply them or connect to a cluster.
- In the Argo Workflow a GPU step requests no device by default. It carries its
  resource class and fallback class as environment variables, which only the step's
  own program could read, and a preferred node affinity taken from the plan, which the
  scheduler scores. With `--dra-fallback` the step gets a DRA claim that takes a GPU
  if one is free and a CPU otherwise; GPU to CPU is the only fallback rendered as a
  device request.
- The Kueue Job and the Argo Workflow are separate outputs. The Job runs one step of
  a service so that Kueue can admit it; applying both runs that step twice.
- Only acquisition events produce workflows. Download events are skipped.
- An FPGA step requests the extended resource `xilinx.com/fpga` in the Kueue Job and
  no device in the Argo Workflow. No cluster used here has an FPGA, so FPGA Jobs have
  been checked for Kueue admission only.
- The types in `contracts/` (simulation, packaging, storage, monitoring,
  communication, security) are Pydantic models only. Nothing in this repository
  implements them.
- It is not flight software.

## How it works

```mermaid
flowchart LR
  accTitle: Compiler pipeline
  accDescr: A mission plan passes a schema check and a policy check, becomes workflow intents, and is rendered to Argo Workflow YAML and Kueue Job YAML.
  plan[Mission plan YAML] --> schema[Schema check<br/>Pydantic]
  schema --> policy[Policy check<br/>Rego]
  policy --> ir[Workflow intents]
  ir --> argo[Argo Workflow YAML]
  ir --> kueue[Kueue Job YAML]
  policy -. denied .-> stop[No output, exit 1]
```

1. The plan is loaded and checked against Pydantic models in
   `src/orbital_mission_compiler/schemas.py`. Unknown fields, duplicate keys and
   malformed values are refused.
2. The policy in `src/orbital_mission_compiler/policies/mission_plan.rego` decides
   whether the plan may be compiled: ten numbered rules and one structural check. The
   CLI runs it with `opa`; `--policy-engine baseline` runs an in-process copy of the
   same rules. A denied plan produces no files.
3. Each service of each acquisition event becomes a `WorkflowIntent`.
4. `render-argo` writes one Argo Workflow per intent, a DAG that runs the steps in
   sequence or in parallel.
5. `render-kueue` writes one Kueue Job per intent. The Job runs the intent's GPU step,
   else its FPGA step, else its first step, and a GPU step comes with a DRA
   ResourceClaimTemplate for one GPU.
6. An MCP server offers six tools over the same code: `validate_plan`,
   `compile_plan`, `render_argo`, `explain_policy`, `diff_plans` and
   `check_timeline_conflicts`.

[docs/04_architecture.md](docs/04_architecture.md) describes each stage, and
[docs/cli.md](docs/cli.md) the policy gate and the render flags that need more than
the one line `--help` gives them.

## Install

The compiler needs Python 3.12 or newer. `compile`, `render-argo` and `render-kueue`
need the `opa` binary on `PATH`, at the version in
[docs/07](docs/07_installation_matrix.md), unless given `--policy-engine baseline`;
without it they exit 2. `policy` always needs `opa`, and `inspect` needs no `opa`.
The test suite needs `opa`; without `argo` the lint tests are skipped.

```bash
git clone https://github.com/thc1006/satellite-mission-compiler.git
cd satellite-mission-compiler
uv sync --locked --extra dev --extra mcp
. .venv/bin/activate
```

`uv sync` installs the versions in `uv.lock`. `pip install -e ".[dev]"` in a virtual
environment also works, with only the direct dependencies pinned.

## Quickstart

Render a sample plan into Argo Workflow YAML:

```console
$ python -m orbital_mission_compiler.cli render-argo \
    --input configs/mission_plans/sample_gpu_cpu_fallback.yaml --output-dir out/argo
{
  "status": "ok",
  "files": [
    "out/argo/mission-beta-wildfire-detection-2026-04-16t09-15-00z.yaml"
  ]
}
```

A plan whose GPU step declares no fallback is denied by rule 4. Nothing is written,
the command exits 1, and the reason goes to stderr (shortened here; the full line
also carries `messages` and a `hint`):

```console
$ python -m orbital_mission_compiler.cli render-argo \
    --input configs/mission_plans/demo_gpu_no_fallback.yaml --output-dir out/denied
{"status": "denied", "error": "policy denied the mission plan (1 violation(s)): accelerator step \"detect-ships\" (resource_class \"gpu\") must declare fallback_resource_class", "violations": [{"message": "accelerator step \"detect-ships\" (resource_class \"gpu\") must declare fallback_resource_class", "path": "/events/0/services/0/steps/1", "provenance": "A", "rule": 4, "rule_id": "OMP-004", "severity": "T2"}], ...}
```

`render-kueue` takes the same input and writes Kueue Jobs; `--help` on any
subcommand lists its flags.

## Reproducing the results

Checks that need no cluster:

```bash
make test        # unit tests
make eval        # golden checks of the workflow intents
make opa-smoke   # opa eval on one sample plan (needs opa)
make argo-smoke  # render that plan and argo lint it (needs opa; skips the lint
                 # when argo is missing)
```

Experiments on a cluster run through `scripts/run_experiments.py` (`python
scripts/run_experiments.py --list` names them). Each run records the commit, the
harness checksum and the versions it read from the cluster, and the runner refuses
to file a transcript that lacks them. For the runs since December 2026 the pass
conditions were written before the runs, except for E4 (the timing benchmarks and
the ablation), which records numbers and has none; they are filed with the
transcripts in [docs/experiments/results/](docs/experiments/results/README.md); its
index says which transcript supports which result and which conditions were
committed before their run. [docs/17_reproducibility.md](docs/17_reproducibility.md)
maps the paper's claims to experiments.

The conference paper cites v0.4.2
([10.5281/zenodo.21228150](https://doi.org/10.5281/zenodo.21228150)). v0.5.0, which
added the DRA fallback, has a tag but no GitHub release or Zenodo record. v0.6.0
([10.5281/zenodo.25323680](https://doi.org/10.5281/zenodo.25323680)) is the first
release with the fail-closed CLI and the experiments described here;
[CHANGELOG.md](CHANGELOG.md) lists what changed.

## Citing

The paper is H.-C. Tsai and C.-T. Chung, "Ground-Side Mission Plan Compilation with
Policy-as-Code Guardrails for Cloud-Native Satellite Platforms", IEEE SMC-IT/SCC 2026,
to appear. [CITATION.cff](CITATION.cff) holds it, and GitHub's "Cite this repository"
gives it. To cite the software, use the concept DOI
[10.5281/zenodo.19389694](https://doi.org/10.5281/zenodo.19389694), which resolves to
the latest release, or the version DOI of the release you used.

```bibtex
@software{satellite_mission_compiler,
  author    = {Tsai, Hsiu-Chi and Chung, Chia-Tung},
  title     = {Satellite Mission Compiler},
  doi       = {10.5281/zenodo.19389694},
  url       = {https://github.com/thc1006/satellite-mission-compiler},
  publisher = {Zenodo},
  year      = {2026}
}
```

## Documentation

- [docs/cli.md](docs/cli.md): the policy gate, render flags, output-directory flags
  and live-cluster validation
- [docs/04_architecture.md](docs/04_architecture.md): the pipeline stage by stage
- [docs/07_installation_matrix.md](docs/07_installation_matrix.md): pinned and tested
  versions
- [docs/14_traceability_matrix.md](docs/14_traceability_matrix.md): where each schema
  field and policy rule comes from, ORCHIDE material or the authors
- [docs/15_threat_model.md](docs/15_threat_model.md): threats and residual risks
- [docs/10_agents_and_mcp.md](docs/10_agents_and_mcp.md): the MCP server
- [docs/local-dev-troubleshooting.md](docs/local-dev-troubleshooting.md): the
  development cluster and known issues

## Contributing

Changes are made test-first; [AGENTS.md](AGENTS.md) has the rules. Before a pull
request, run `make verify`, `make test`, `make eval` and `make lint`.

## License

[European Union Public Licence v1.2 (EUPL-1.2)](LICENSE).
