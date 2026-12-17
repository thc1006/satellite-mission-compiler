# Reproducibility: DRA experiments (v0.5.0)

Binds the DRA experiments in the IEEE SMC-IT/SCC 2026 paper and its extended arXiv
version to the exact artifacts, versions, and commit that produced them, so a reader
can check them out and re-run.

## Version / commit matrix

| Component | Version | Notes |
|---|---|---|
| This repo | tag **v0.5.0** | schema/policy/IR/renderer + the `dra-unified` set |
| Kubernetes | **v1.36.1** (kubeadm) | host `thc1006-D630MT` (Intel i5-7400, Quadro K2200) |
| containerd | 2.2.1 | NRI enabled (required by dra-driver-cpu) |
| Kueue | **v0.18.3** | upgraded from v0.17.3; `KueueDRAIntegration` Beta/default-on |
| NVIDIA DRA driver | publishes `gpu.nvidia.com` DeviceClass | K2200 as the DRA-allocatable GPU |
| kubernetes-sigs/dra-driver-cpu | **v0.2.0** | publishes `dra.cpu` DeviceClass; see kubelet-root-dir note |
| Argo Workflows | v4.0.1 | static lint |
| OPA | v1.15.1 | policy evaluation |

Captured environment: `manifests/k8s/kueue/dra-unified/results-v0.18.3-20260716/00-env.txt`.

## Paper claim -> artifact -> captured output

| Paper claim | Manifests | Captured output (`results-v0.18.3-20260716/`) |
|---|---|---|
| GPU admission cascade (`exactly` gpu.nvidia.com) | `dra-paper-test/00-03` | `04-vE-gpu-cascade.txt` |
| Unified CPU quota cascade (`exactly` dra.cpu) | `dra-unified/00,01,03` | `01-check1-exactly-cpu.txt` |
| Scheduler-level `firstAvailable` fallback (2 plain Pods) | `dra-unified/02,04` | `02-check2-firstavailable-fallback.txt` |
| Boundary: Kueue does not admit the `firstAvailable` Job | `dra-unified/05` | `03-check3-firstavailable-under-kueue.txt` |
| Compiler `--dra-fallback` output is Kueue-admitted | rendered from `configs/mission_plans/sample_gpu_cpu_fallback.yaml` | `05-phaseA-compiler-output-admitted.txt` |

## Reproduce

1. Install dra-driver-cpu with the kubelet-root-dir fix:
   `bash manifests/k8s/kueue/dra-unified/install-dra-driver-cpu.sh`
   (auto-detects a relocated kubelet `--root-dir`).
2. Add `deviceClassMappings` for both `gpu.nvidia.com` and `dra.cpu` to the Kueue
   Configuration and restart the controller, as in step 1 of
   `dra-unified/README.md`. The captures were taken on Kueue v0.18.3; installing that
   release over a newer Kueue is a downgrade, so note the version you ran on instead.
3. Apply `01-namespace-and-queue` + `02-resourceclaimtemplates`, then run `03`
   (CPU cascade), `04` (firstAvailable Pods), and `05` (firstAvailable under Kueue)
   one at a time; compare against the captured outputs above.
4. Render the compiler path:
   `python -m orbital_mission_compiler.cli render-kueue --input
   configs/mission_plans/sample_gpu_cpu_fallback.yaml --output-dir /tmp/out
   --namespace dra-unified --queue dra-unified-lq --dra-fallback`
   -> at **v0.5.0**, one `*-kueue.yaml` per intent holding the `firstAvailable`
   RCT, the `exactly` GPU RCT and the Job, which references the `exactly` claim
   and never `firstAvailable`. That is what this table's commit produces; from
   v0.6.0 on, the scheduler-route claim is written separately as
   `*-scheduler-fallback.yaml`, because nothing in the Kueue bundle referenced
   it. The Job's claim reference is the same either way.

## Honest notes

- **dra-driver-cpu kubelet-root-dir**: the v0.2.0 Helm chart hardcodes
  `/var/lib/kubelet`; on a relocated `--root-dir` the registrar socket lands where
  the kubelet does not watch. The install script applies a documented local
  workaround (repoint the `plugin-registry` hostPath). Upstream fix tracked at
  kubernetes-sigs/dra-driver-cpu#231 (open as of 2026-07).
- **firstAvailable + Kueue boundary**: Kueue does not admit a `firstAvailable`
  request whose alternatives map to different logical resources in its
  `deviceClassMappings`, and the GPU and CPU alternatives here map to two. Kueue
  v0.17.3 and v0.18.3 (captured here) and v0.19.0 (source) admit no
  `firstAvailable` request at all; from v0.21.0 Kueue charges one whose
  alternatives ask for the same count and map to one logical resource
  ([Kueue DRA docs](https://kueue.sigs.k8s.io/docs/tasks/run/dra/)). The
  scheduler-level fallback (firstAvailable, plain Pod / Argo route) and Kueue quota
  (exactly) are therefore disjoint for this claim; the compiler renders the
  `exactly` claim for the Kueue route.

## Re-run on the rebuilt host (2026-12)

The checks above were repeated on a new host in December 2026, each through
`scripts/run_experiments.py` with a pass condition written before the run; the last
full set ran on 2026-12-17, on Kubernetes v1.38.0, at commit 14cccd9 (the E17 runs
at 5117f60). Tag v0.6.0 holds the same `src/`: after 5117f60 only the CLI help, a
warning's wording and comments changed there. A rerun of E1/E2 (`offline-checks`) at
the tag differs from the filed transcript in two ways: the version bump changes the
inputs checksum, since `pyproject.toml` and `uv.lock` are among the inputs, and the
38 tests added with E17 (`tests/test_merged_mapping_harness.py`) make it 1335
passed, 3 skipped where the transcript has 1297 passed, 3 skipped. Each run in the
table below printed RESULT: PASS. `docs/experiments/results/README.md` lists every
transcript, the commit it ran on, and the runs that did not pass.

| Component | Version |
|---|---|
| Kubernetes | v1.38.0 (kubeadm, one node, one NUMA node) |
| GPU | NVIDIA RTX PRO 2000 Blackwell, driver 595.112.07 |
| containerd | 2.4.3 |
| Kueue | v0.21.1 |
| NVIDIA DRA driver | chart 0.5.1 |
| kubernetes-sigs/dra-driver-cpu | chart 0.3.1 (`reservedCPUs` 18-19) |
| Argo Workflows | v4.1.7 |
| OPA | v1.23.3 |

| Check above | Transcript |
|---|---|
| GPU admission cascade | `manifests/k8s/kueue/dra-paper-test/results/run-2026-12-17-k8s-1.38.0-kueue-0.21.1.txt`, and with Jobs from `render-kueue`, `compiler-jobs-run-2026-12-17-…` in the same directory |
| Unified CPU quota cascade, scheduler-level fallback, `firstAvailable` under Kueue, compiler output admitted | `manifests/k8s/kueue/dra-unified/results/run-2026-12-17-k8s-1.38.0-kueue-0.21.1.txt` |

Two results differ from the captures above. On Kueue v0.21.1 the `firstAvailable`
Job is still not admitted while `gpu.nvidia.com` and `dra.cpu` map to separate Kueue
resources, but with reason `DRAResourcesUnresolved` (was `Inadmissible`), and the
message names the alternative that maps to `dra.cpu` instead of saying
"FirstAvailable device selection is not supported". With both mapped to one Kueue
resource, the same Job is admitted and charged once, and its Pod falls back to
`dra.cpu` when the GPU is held; three runs of
`scripts/explore_kueue_merged_mapping.sh` show it
(`docs/experiments/results/kueue-merged-mapping/run-2026-12-17-…`).

The kubelet-root-dir note above applies to dra-driver-cpu 0.2.0. Chart 0.3.1 takes
the directory as the value `kubeletRootDir`, which `install-dra-driver-cpu.sh` now
sets. That was not exercised here: the drivers on this host were installed with
Helm directly, with `reservedCPUs` 18-19 and no `kubeletRootDir`, not through the
script, and the kubelet uses the default `/var/lib/kubelet`.
