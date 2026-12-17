# Reproducibility: DRA experiments (v0.5.0 captures, 2026-12 rerun)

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

The manifest numbers are those at v0.5.0. v0.6.0 removed the
`00-kueue-configuration-patch.yaml` in each directory, because it replaced the whole
Kueue configuration; `scripts/kueue_device_class_mappings.py` adds the mappings
instead (step 2 below).

## Reproduce

1. Install dra-driver-cpu:
   `bash manifests/k8s/kueue/dra-unified/install-dra-driver-cpu.sh`
   (auto-detects a relocated kubelet `--root-dir`). At v0.5.0 the script pinned no
   chart version and applied the kubelet-root-dir fix below; the captures used v0.2.0.
   From v0.6.0 it installs chart 0.3.1.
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
  the kubelet does not watch. At v0.5.0 the install script applied a documented
  local workaround (repoint the `plugin-registry` hostPath). Upstream fix tracked at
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
at 5117f60). After 5117f60 the changes to `src/` were the CLI help, a warning's
wording, comments, and the removal of unused code: three private definitions in
`compiler.py` and the `exclusive_kinds` argument that `attribute_stale` ignored.
Each run in the table below printed RESULT: PASS.
`docs/experiments/results/README.md` lists every transcript, the commit it ran on,
and the runs that did not pass.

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

A rerun at tag v0.6.0 (10.5281/zenodo.25323680) records a different harness or
inputs checksum from the latest filed transcript for six of the 22 experiments that `scripts/run_experiments.py`
registers:

- `offline-checks` (E1/E2): inputs. The version bump changed `pyproject.toml` and
  `uv.lock`, and the `Makefile` and `scripts/render_demo_samples.sh` changed. The
  suite has 1341 tests where the transcript's had 1300: 38 came with E17
  (`tests/test_merged_mapping_harness.py`), 3 with the argument check in
  `scripts/kueue_demo_apply.sh` and 1 checks the Argo example against `render-argo`;
  the CCSDS test has 5 cases where it had 4, and a duplicate and a test of an
  archived document were removed. That makes 1338 passed, 3 skipped, where the
  transcript has 1297 passed, 3 skipped.
- `kueue-demo` (E15): harness and inputs. A comment in
  `scripts/validate_kueue_demo.sh` changed, and `scripts/kueue_demo_apply.sh` now
  refuses arguments.
- `dra-unified` (E8): inputs. Comments in
  `manifests/k8s/kueue/dra-unified/01-namespace-and-queue.yaml` and
  `05-firstavailable-job-kueue.yaml` changed.
- `kueue-merged-mapping` (E17): inputs. The same comment in `05` changed.
- `dra-quota-cascade` (E7): inputs. A comment in
  `manifests/k8s/kueue/dra-paper-test/02-resourceclaimtemplate.yaml` changed.
- `ablation` (E4): harness. `scripts/ablation_study.py` prints a different hint
  when OPA is missing.

The other 16 match their latest transcripts.

Two results differ from the v0.5.0 captures. On Kueue v0.21.1 the `firstAvailable`
Job is still not admitted while `gpu.nvidia.com` and `dra.cpu` map to separate Kueue
resources, but with reason `DRAResourcesUnresolved` (was `Inadmissible`), and the
message names the alternative that maps to `dra.cpu` instead of saying
"FirstAvailable device selection is not supported". With both mapped to one Kueue
resource, the same Job is admitted and charged once, and its Pod falls back to
`dra.cpu` when the GPU is held; three runs of
`scripts/explore_kueue_merged_mapping.sh` show it
(`docs/experiments/results/kueue-merged-mapping/run-2026-12-17-…`).

The kubelet-root-dir note above applies to dra-driver-cpu 0.2.0. Chart 0.3.1 takes
the directory as the value `kubeletRootDir`, which `install-dra-driver-cpu.sh` sets
from v0.6.0. That was not exercised here: the drivers on this host were installed with
Helm directly, with `reservedCPUs` 18-19 and no `kubeletRootDir`, not through the
script, and the kubelet uses the default `/var/lib/kubelet`.
