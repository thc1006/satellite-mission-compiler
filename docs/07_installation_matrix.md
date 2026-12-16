# 07_installation_matrix

## Verified external dependencies included in the scaffold

| Dependency | Package / project name | Official source | Version used in scaffold | Install command / method | Platform limits | Conflict notes |
|---|---|---|---|---|---|---|
| Argo Workflows | `argo-workflows` | https://argo-workflows.readthedocs.io/en/latest/installation/ ; https://github.com/argoproj/argo-workflows/releases/tag/v4.1.7 | **v4.1.7** | `bash scripts/install_argo.sh` (`kubectl apply --server-side -n argo -f https://github.com/argoproj/argo-workflows/releases/download/v4.1.7/install.yaml`, then waits for `workflow-controller`) | Kubernetes required | Server-side apply is required: the largest full CRDs are about 1.2 MB, over the 262144-byte annotation a client-side apply writes. Argo's own CI at v4.1.7 tests Kubernetes v1.34.9 to v1.36.2 (`hack/k8s-versions.sh`); the kind workflow uses 1.37.0 and the dev host 1.38 |
| Argo CLI | `argo` | https://argo-workflows.readthedocs.io/en/latest/cli/argo_lint/ ; https://github.com/argoproj/argo-workflows/releases | **v4.1.7** | download `argo-linux-amd64.gz` from release assets (verify against `argo-workflows-cli-checksums.txt`) and move to PATH | Linux/macOS | optional locally, not required by the compiler core; CI installs this pin, checksum-verified, and the Argo smoke runs `argo lint --offline` with `REQUIRE_ARGO_LINT=1` so a missing CLI fails the build instead of skipping the lint. `render-argo --argo-lint` uses it as a fail-closed gate; whichever version `--argo-bin` resolves to is the lint semantics applied |
| dra-driver-cpu | `dra-driver-cpu` | https://github.com/kubernetes-sigs/dra-driver-cpu/releases/tag/v0.3.1 | **v0.3.1** (chart `oci://registry.k8s.io/dra-driver-cpu/charts/dra-driver-cpu:0.3.1`, digest `sha256:4bd9830401fb50df1e7be11574a64532469ce4788712bf1583127aae1f94027d`) | `bash manifests/k8s/kueue/dra-unified/install-dra-driver-cpu.sh` (`helm upgrade --install --reset-then-reuse-values`, sets the chart's `kubeletRootDir` to the kubelet's `--root-dir`) | Kubernetes 1.36+ (1.34 with the `DRAConsumableCapacity` gate, for the default grouped mode); containerd 2.0+ with NRI and CDI; kubelet CPUManager policy **none** | Required only by `--dra-fallback`, whose CPU leg claims the `dra.cpu` device class. Without this driver a cluster has no such class and the claim never allocates. The leg requests `dra.cpu/cpu` capacity, which only the default `grouped` mode publishes; with `cpuDeviceMode: individual` it matches no device. The driver replaces kubelet CPUManager and is mutually exclusive with the `static` policy. |
| Kueue | `kueue` | https://kueue.sigs.k8s.io/docs/installation/ ; https://github.com/kubernetes-sigs/kueue/releases/tag/v0.21.1 | **v0.21.1** | `bash scripts/install_kueue.sh` (`kubectl apply --server-side -f https://github.com/kubernetes-sigs/kueue/releases/download/v0.21.1/manifests.yaml`, then waits for the Deployment), then `python3 scripts/kueue_device_class_mappings.py --apply --map dra.gpu.nvidia.com=gpu.nvidia.com --map dra.cpu=dra.cpu` for the DRA examples | Kubernetes 1.35+ recommended by the Kueue docs | Kueue queueing is provided as demo manifests; Argo↔Kueue integration remains project glue. The release manifests carry `kueue-manager-config`, so an upgrade resets it to the release default, or stops on a field conflict if the mapping script wrote it last; rerun the script after an upgrade |
| kind | `kind` | https://kind.sigs.k8s.io/ ; https://github.com/kubernetes-sigs/kind/releases/tag/v0.33.0 | **v0.33.0** (`kind-linux-amd64`, sha256 `aee6151561422756b764a4ae28e7f44cda5af5a9eead3cc9985112b1de8d8e0d`) | downloaded and checksum-verified by `.github/workflows/kind.yml` | Docker | CI only; CLAUDE.md forbids kind on the dev host, which runs its own kubeadm cluster |
| kind node image | `kindest/node` | https://github.com/kubernetes-sigs/kind/releases/tag/v0.33.0 | **v1.37.0** (`sha256:a1ed56cfb0e7b93589bdf97c8cd566405a265939e3620fc4f5de89adff580ae5`, the digest the kind v0.33.0 notes give) | `kind create cluster --image kindest/node:v1.37.0@sha256:...` | kind | kind publishes no 1.38 image; the dev host runs 1.38 |
| dra-example-driver | `dra-example-driver` | https://github.com/kubernetes-sigs/dra-example-driver/releases/tag/v0.5.0 | **v0.5.0** (chart `oci://registry.k8s.io/dra-example-driver/charts/dra-example-driver:0.5.0`, digest `sha256:5f91e55ba97d985b12567c5cba90b15da8f23f507ac11f2ae20f75cd90d7f417`) | two Helm releases in `.github/workflows/kind.yml`: `deviceProfile=gpu, driverName=gpu.nvidia.com, kubeletPlugin.numDevices=1` and `deviceProfile=cpu, driverName=dra.cpu, kubeletPlugin.cpu.numaNodes=1` | kind CI only | Fake devices. The chart names the DeviceClass after `driverName`, and the cpu profile publishes capacity `<driverName>/cpu`, so the repo's claims resolve unchanged; nothing below the DeviceClass (attributes, CDI edits, real devices) matches the NVIDIA driver or dra-driver-cpu |
| OPA | `opa` / `openpolicyagent/opa` | https://openpolicyagent.org/docs ; https://github.com/open-policy-agent/opa/releases | **1.15.1** | binary or container; CLI example uses `opa eval --stdin-input --data ...` | none for local CI; cluster optional | CI verifies downloaded binary integrity via official `.sha256` sidecar file |
| PyYAML | `PyYAML` | https://pypi.org/project/PyYAML/6.0.4/ | **6.0.4** | `pip install PyYAML==6.0.4` | Python >=3.10 | 6.0.4 matches merged keys by string identity, so stock `safe_load` resolves `<<: [*a, *b]` differently for one-character and longer keys; the compiler's loader resolves merges itself, first source first |
| Pydantic | `pydantic` | https://docs.pydantic.dev/latest/ ; https://github.com/pydantic/pydantic/releases | **2.14.4** | `pip install pydantic==2.14.4` | Python >=3.12 (project pin) | 2.12.5 has no Python 3.15 wheel for pydantic-core |
| Hera | `hera-workflows` | https://pypi.org/project/hera-workflows/ | **6.0.0** | `pip install hera-workflows==6.0.0` | Python only | **Removed from default deps** — was unused; re-add when Hera-based rendering is implemented |
| Ruff | `ruff` | https://docs.astral.sh/ruff/ ; https://github.com/astral-sh/ruff/releases | **0.17.6** | `pip install ruff==0.17.6` | Python toolchain | none known here |
| pytest | `pytest` | https://docs.pytest.org/en/stable/announce/release-9.2.0.html | **9.2.0** | `pip install pytest==9.2.0` | Python toolchain | plugin compatibility may vary |
| pytest-cov | `pytest-cov` | https://pypi.org/project/pytest-cov/7.1.0/ | **7.1.0** | `pip install pytest-cov==7.1.0` | Python toolchain | CI runs it with `COVERAGE_CORE=sysmon` and `--cov-fail-under=70`; since 7.0 it does not measure subprocesses, so code reached only through `python -m orbital_mission_compiler.cli` is not counted |
| pytest-xdist | `pytest-xdist` | https://pypi.org/project/pytest-xdist/3.9.0/ ; https://github.com/pytest-dev/pytest-xdist/releases | **3.9.0** | `pip install pytest-xdist==3.9.0` | Python >=3.10 | runs the suite in parallel (`-n 4`); first release to declare Python 3.14 and 3.15; dev dependency only |
| uv | `uv` | https://docs.astral.sh/uv/ ; https://github.com/astral-sh/uv/releases | **0.13.10** used to write `uv.lock` | `curl -LsSf https://astral.sh/uv/install.sh \| sh` | Linux/macOS/Windows | `uv sync --locked --extra dev --extra mcp` installs the locked set; `pyproject.toml` makes it resolve only files at least 7 days old. `pip install -e ".[dev]"` still works without the lock |
| FastMCP (optional) | `fastmcp` | https://gofastmcp.com/getting-started/installation | **4.2.7** | `pip install fastmcp==4.2.7` | Python >=3.11 | optional extra; not required for core compiler |
| mypy | `mypy` | https://mypy.readthedocs.io/ ; https://github.com/python/mypy/releases | **2.4.1** | `pip install mypy==2.4.1` | Python toolchain | static type checker; dev dependency only |
| types-PyYAML | `types-PyYAML` | https://pypi.org/project/types-PyYAML/ | **6.0.12.20250915** | `pip install types-PyYAML==6.0.12.20250915` | Python toolchain | type stubs for PyYAML; dev dependency only |
| build | `build` | https://build.pypa.io/ ; https://pypi.org/project/build/1.6.1/ | **1.6.1** | `pip install build==1.6.1` | Python toolchain | PyPA build frontend; dev dependency only, used by the packaging test |
| OTel Collector (optional) | `opentelemetry-collector` | https://opentelemetry.io/docs/collector/install/kubernetes/ ; https://github.com/open-telemetry/opentelemetry-collector/releases | **v0.149.0** | `kubectl apply -f https://raw.githubusercontent.com/open-telemetry/opentelemetry-collector/v0.149.0/examples/k8s/otel-config.yaml` | Kubernetes required | optional, not validated end-to-end here |
| kubeconform | `kubeconform` | https://github.com/yannh/kubeconform/releases | **v0.8.0** | download `kubeconform-linux-amd64.tar.gz` from release assets (verify against `CHECKSUMS`) | Linux/macOS | CI only. Checks rendered output and `manifests/k8s` against Kubernetes 1.37.3 schemas (no 1.38 schemas are published yet) and, for Kueue and Argo objects, CRDs-catalog at commit `d2e317b7e8745be8edec578f8fab731be1a4a345` |
| actionlint | `actionlint` | https://github.com/rhysd/actionlint/releases | **1.7.12** | download `actionlint_1.7.12_linux_amd64.tar.gz` (verify against `actionlint_1.7.12_checksums.txt`) | Linux/macOS | CI only. Rejects the `$/` self-repository `uses:` syntax, so local actions stay `./` |
| zizmor | `zizmor` | https://docs.zizmor.sh/ ; https://pypi.org/project/zizmor/1.33.1/ | **1.33.1** | `uvx zizmor@1.33.1 --offline .github` | Python toolchain | CI only. Findings are annotations and do not fail the build |


### `--dra-fallback` is not a portable CPU fallback

The opt-in `--dra-fallback` render claims two device classes: `gpu.nvidia.com`
and `dra.cpu`. The CPU leg is not a plain CPU request, it is a DRA device class
published by **dra-driver-cpu**, so on a cluster without that driver the
scheduler has nothing to satisfy the CPU alternative with and the claim stays
pending. Its prerequisites are containerd with NRI, a kubelet CPUManager policy
of `none` (the driver replaces CPUManager and cannot coexist with `static`), and
the driver's own CPU accounting contract. The default render, without the flag,
keeps the portable runtime env-var path and needs none of this.

Kueue does not admit a `firstAvailable` request whose alternatives map to
different logical resources in its `deviceClassMappings`, as these two do, so
the claim serves the scheduler route (Argo, plain Pods). The Job that
`render-kueue --dra-fallback` writes uses an `exactly` GPU claim.

dra-driver-cpu 0.4.0 renames the driver from `dra.cpu` to `cpu.kubernetes.io`
([kubernetes-sigs/dra-driver-cpu#422][dra-cpu-422], merged 2026-12-14; v0.3.1
is the latest release on 2026-12-16). The DeviceClass becomes
`cpu.kubernetes.io` and the capacity request `dra.cpu/cpu: "1"` becomes
`cpu: "1"`. The compiler defaults to the 0.3.x names. To render for 0.4.0:

```bash
python -m orbital_mission_compiler.cli render-argo \
  --input <plan> --output-dir <dir> --dra-fallback \
  --dra-cpu-device-class cpu.kubernetes.io --dra-cpu-capacity-key cpu
```

`render-kueue --dra-fallback` takes the same two flags. Kueue's
`deviceClassMappings` entry for CPU claims (`--map dra.cpu=dra.cpu` above) has
to name `cpu.kubernetes.io` after the upgrade too. No claim survives the
driver upgrade, so the upstream notes ([docs/user/upgrade.md][dra-cpu-upgrade],
"Upgrade from 0.3.0 to 0.4.0") delete the workloads that use CPU claims first.
The 0.4.0 render has been checked only offline, with kubeconform against the
Kubernetes 1.37.3 schema; no cluster here runs 0.4.0.

[dra-cpu-422]: https://github.com/kubernetes-sigs/dra-driver-cpu/pull/422
[dra-cpu-upgrade]: https://github.com/kubernetes-sigs/dra-driver-cpu/blob/a862024cc25f9721ff09646942763210548c1ce2/docs/user/upgrade.md


## Dependencies discussed but not included in default scaffold
| Dependency | Reason not in default scaffold |
|---|---|
| OpenTelemetry Operator 0.148.0 | requires extra Kubernetes components such as cert-manager; documented as optional extension |
| FastAPI | useful for HTTP API, but CLI + MCP are enough for MVP |
| Ray | useful for distributed AI compute, but too large a dependency jump for compiler-first MVP |
| KServe | strong inference serving option, but this repo is not an inference-serving platform |
| Temporal / Flyte / Dagster | heavier or less transcript-aligned than the selected Kubernetes + Argo path |

## Upstream currency and forward compatibility

Validated stack last exercised 2026-08-02; upstream tags last checked 2026-07-30.
The two dates move independently, and the column headings below say which is which.

The "Version used in scaffold" column above is the **install pin** — what the
bootstrap scripts and CI fetch. Separately, the **validated** record is what the
host kubeadm cluster has actually been exercised against, which as of 2026-08-02
is K8s **v1.36.3**, Kueue **v0.19.0**, and Argo Workflows controller **v4.0.8**
linted by CLI **v4.0.1**. `scripts/validate_live_cluster.sh` was run end to end on
that stack, and now prints its own provenance and the versions it read from the
cluster, so this line is checkable against a transcript rather than taken on trust.

The Argo Workflows v4.1.7, Kueue v0.21.1 and dra-driver-cpu v0.3.1 pins, and the
scripts that install them, have not been run on the dev host: on its cluster
`install_kueue.sh` would reset `kueue-manager-config` to the release default.
`.github/workflows/kind.yml` runs `install_kueue.sh`, `install_argo.sh` and
`kueue_device_class_mappings.py` on a new kind cluster. No CI job runs
`install-dra-driver-cpu.sh`, because the kind job uses dra-example-driver for
`dra.cpu`.

The CLI version is worth stating separately: this host has two argo binaries, and
the validation run resolves the v4.0.1 one -- the same pin CI installs. An earlier
revision of this paragraph said the local CLI was v4.0.8, which is the other binary
on the box and not the one the run used.

Neither is bumped to the newest upstream tag on sight, because doing so would claim
a validation that has not been run; the validated line moves when a run moves it.
This section tracks the **current upstream** and the repo's **forward
compatibility**, so the two concerns stay separate.

| Concern | Validated against (scaffold) | Current upstream (2026-07-30) | Notes |
|---|---|---|---|
| Kubernetes | host kubeadm **v1.36.3** / K3s pin v1.34.5+k3s1 | latest stable **v1.36.3** (2026-07-23); supported minors **1.34–1.36**; **no v1.37 GA yet** (GA ~2026-08-26) — a `v1.37.0-beta.0` **pre-release** exists and is installable for early testing only (not for production, feature/API surface may still change) | sources: https://kubernetes.io/releases/ ; https://github.com/kubernetes/kubernetes/releases/tag/v1.37.0-beta.0 |
| Kueue | live cluster **v0.19.0** / scaffold pin v0.17.0 | **v0.19.0** (latest tag) | source: https://github.com/kubernetes-sigs/kueue/releases ; API `kueue.x-k8s.io/v1beta2` is served+storage across v0.17–v0.19 |
| Argo Workflows | live cluster **v4.0.8** (Helm chart 1.0.23; upgraded from v3.5.11) / CLI v4.0.1 | **v4.0.8** (2026-07-22) | CRD group `argoproj.io/v1alpha1`; end-to-end DRA (pod-level `resourceClaims` via `podSpecPatch`, used by `render-argo --dra-fallback`) needs Argo **>= v4.0**; v3.5.x prunes the DRA fields and drops the claim. source: https://github.com/argoproj/argo-workflows/releases |

### Emitted API versions (still current on the latest stable stack)

The compiler's rendered manifests use only GA / current API versions, so the
output is forward-compatible with the supported Kubernetes minors above without
a code change:

| Manifest | Emitted `apiVersion` | Stability |
|---|---|---|
| Argo Workflow | `argoproj.io/v1alpha1` | current Argo Workflows CRD version (v4.x) |
| DRA ResourceClaimTemplate / ResourceClaim | `resource.k8s.io/v1` | **GA** since Kubernetes v1.34; current through v1.36 |
| Kueue WorkloadPriorityClass | `kueue.x-k8s.io/v1beta2` | served + storage in Kueue v0.17–v0.19 |
| Kueue-managed Job | `batch/v1` | stable |

### Kubernetes v1.37 DRA landscape (forward-compat, not an install target)

v1.37 has no GA yet (only the `v1.37.0-beta.0` pre-release above), so it is
documented here only as a forward-looking compatibility target, verified from
the release's enhancement tracking
(https://github.com/kubernetes/sig-release/tree/master/releases/release-1.37 and
the linked KEPs in kubernetes/enhancements, checked 2026-07-30):

| KEP | Feature | v1.37 stage | Relevance to this repo |
|---|---|---|---|
| 5004 | DRA extended resources | **Stable (GA)** | no change; the compiler does not depend on it |
| 5729 | DRA ResourceClaim support for workloads | **Beta** | no change; not used by the emitted claims |
| 5075 | DRA consumable capacity | **Beta** (Stable targeted v1.38) | used: the `--dra-fallback` CPU leg requests `dra.cpu/cpu: 1`; below v1.36 the gate is off by default and the API server drops the field |
| 4816 | DRA prioritized list (`firstAvailable`) | **Stable** (as of v1.36) | already used by the opt-in `--dra-fallback` renderer |
| 6080 | DRA derived attributes | **Alpha** (feasibility) | future work; would enrich device selection, no manifest change today |
| 5963 | DRA device compatibility groups | **Alpha** (feasibility) | future work; an additional scheduling predicate, independent of quota math |
| 5517 | DRA node-allocatable | **Alpha** | intentionally **not** adopted — DRA CPU adds to PodSpec but does not drive QoS/cgroup, so the baseline CPU path is kept |

**Kueue DRA quota caveat:** Kueue charges a `firstAvailable` request only when
every alternative asks for the same count and maps to one logical resource (on by
default since v0.21.0; v0.19.0 admits none). The `--dra-fallback` claim's
alternatives map to two, so it is a **scheduler-level** fallback, while the
unified quota path uses `exactly` claims of each device class. See
`manifests/k8s/kueue/dra-unified/README.md`.

## GPU note
This scaffold does **not** force-install CUDA or PyTorch. GPU support is modeled as a **resource class**, optional scheduling preference, and optional execution path, because:
- the transcript mentions heterogeneous accelerators configurable per application,
- but exact onboard accelerator interfaces are not public here,
- and CUDA / driver / kernel compatibility must be validated per target node.

Use CPU-first development, then layer GPU execution into specific workflow steps after node-level validation.
