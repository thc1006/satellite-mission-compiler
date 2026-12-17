# Satellite Mission Compiler

[![CI](https://github.com/thc1006/satellite-mission-compiler/actions/workflows/ci.yml/badge.svg)](https://github.com/thc1006/satellite-mission-compiler/actions/workflows/ci.yml)
[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.19389694.svg)](https://doi.org/10.5281/zenodo.19389694)
[![License: EUPL-1.2](https://img.shields.io/badge/license-EUPL--1.2-blue)](LICENSE)
![Python](https://img.shields.io/badge/python-%3E%3D3.12-blue)

The compiler reads a satellite mission plan written in YAML, checks it against a
schema and a set of Rego policy rules, and writes Argo Workflow and Kueue Job
manifests for Kubernetes. It is ground-side tooling: it runs before a plan is sent to
an onboard platform such as ORCHIDE, and it has no onboard part.

## Status and scope

This is research software. It accompanies a paper at IEEE SMC-IT/SCC 2026 (see
[Citing](#citing)). The current results come from one Kubernetes node running
Kubernetes v1.38.0, Kueue v0.21.1, Argo Workflows v4.1.7, the NVIDIA DRA driver
(chart 0.5.1, one GPU), dra-driver-cpu 0.3.1 and OPA 1.23.3. The test suite passes on
Python 3.12 through 3.15.

What it does not do:

- It writes manifests. It does not apply them or connect to a cluster.
- By default a GPU step requests no device. The Argo Workflow carries the step's
  resource class and fallback class as environment variables and a preferred node
  affinity, and nothing in the cluster acts on them. With `--dra-fallback` the step
  gets a DRA claim that takes a GPU if one is free and a CPU otherwise; that is the
  only fallback the renderer turns into a device request.
- The Kueue Job and the Argo Workflow are separate outputs. The Job runs one step of
  a service so that Kueue can admit it; applying both runs that step twice.
- Only acquisition events produce workflows. Download events are skipped.
- An FPGA step requests the extended resource `xilinx.com/fpga`. No cluster used here
  has an FPGA, so FPGA Jobs have been checked for Kueue admission only.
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
  schema --> policy[Policy check<br/>Rego, 10 rules]
  policy --> ir[Workflow intents]
  ir --> argo[Argo Workflow YAML]
  ir --> kueue[Kueue Job YAML<br/>DRA claim templates]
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
5. `render-kueue` writes one Kueue Job per intent, with a DRA ResourceClaimTemplate
   for a GPU step.
6. An MCP server offers six tools over the same code: `validate_plan`,
   `compile_plan`, `render_argo`, `explain_policy`, `diff_plans` and
   `check_timeline_conflicts`.

[docs/04_architecture.md](docs/04_architecture.md) describes each stage, and
[docs/cli.md](docs/cli.md) the policy gate and every render flag.

## Install

The compiler needs Python 3.12 or newer. The CLI commands also need the `opa` binary
on `PATH`, at the version in [docs/07](docs/07_installation_matrix.md); without it
they exit 2 unless given `--policy-engine baseline`.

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
the command exits 1, and the reason goes to stderr:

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
make opa-smoke   # the Rego policy on every sample plan (needs opa)
make argo-smoke  # argo lint on every rendered plan (needs argo)
```

Experiments on a cluster run through `scripts/run_experiments.py`
(`python scripts/run_experiments.py --list` names them). Each run records the commit,
the harness checksum and the versions it read from the cluster, and the runner
refuses to file a transcript that lacks them. For the runs since December 2026 the
pass conditions were written before the runs and are filed with the transcripts in
[docs/experiments/results/](docs/experiments/results/README.md); its index says which
transcript supports which result and which conditions were committed before their
run. [docs/17_reproducibility.md](docs/17_reproducibility.md) maps the paper's claims
to experiments.

The conference paper cites v0.4.2
([10.5281/zenodo.21228150](https://doi.org/10.5281/zenodo.21228150)). The DRA
fallback, the fail-closed CLI and the current experiments came later; see
[CHANGELOG.md](CHANGELOG.md).

## Citing

[CITATION.cff](CITATION.cff) holds the citation, and GitHub's "Cite this repository"
gives the paper from it. To cite the software, use the concept DOI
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
