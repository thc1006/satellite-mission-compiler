# Unified GPU + CPU DRA (reference set)

Post-submission R&D for arXiv v2, first tagged in v0.5.0. **Not** part of the frozen
camera-ready (v0.4.2, DOI 21228150). Extends the §V-E single-class GPU cascade
(`../dra-paper-test/`) to a **unified GPU + CPU** Dynamic Resource Allocation setup,
and demonstrates a **scheduler-level GPU→CPU fallback** that replaces the paper's
§V-D runtime env-var switch.

**Verified environment (2026-07-09):** host kubeadm cluster `thc1006-d630mt`
(Intel i5-7400, 4 cores, 1 NUMA node), K8s v1.36.1, Kueue v0.17.3, NVIDIA DRA
driver + **Quadro K2200**, `kubernetes-sigs/dra-driver-cpu` **v0.2.0** (alpha).
Rerun on 2026-12-17 on K8s v1.38.0, Kueue v0.21.1, NVIDIA DRA driver chart 0.5.1,
dra-driver-cpu chart 0.3.1 and an RTX PRO 2000 Blackwell:
`results/run-2026-12-17-k8s-1.38.0-kueue-0.21.1.txt` (PASS 5).

## Two mechanisms, one boundary

DRA gives two ways to express "prefer GPU, else CPU"; they live on opposite sides
of one hard boundary that this set makes explicit.

| | `exactly` claim | `firstAvailable` claim |
|---|---|---|
| Expresses | one specific device class | prefer-A-else-B, scheduler chooses |
| Kueue quota-counted? | **Yes** | Only if every alternative asks for the same count and maps to one logical resource ([Kueue DRA docs](https://kueue.sigs.k8s.io/docs/tasks/run/dra/)); **no** for GPU-or-CPU |
| Here | `single-cpu`, `single-gpu` → admission cascade (demo 1) | `accel-first-available` → scheduler fallback (demo 2) |

So "unified quota" means **each device class is independently quota-countable**
(`dra.gpu.nvidia.com` + `dra.cpu`, via the `deviceClassMappings` of section 1),
not that a single fallback claim is counted. The fallback claim is a scheduler construct.

## Run it as one experiment

`scripts/validate_dra_unified.sh` runs demos 1-3 and the compiler integration
below, each with a pass condition, under run-specific names it deletes on exit.
Before it starts it checks the two DeviceClasses, Kueue's
`deviceClassMappings`, that no GPU claim is allocated and that `opa` is on PATH;
it changes no cluster configuration. `python3 scripts/run_experiments.py --only dra-unified` files its
transcript under `results/`.

`scripts/validate_dra_drivers.sh` (`--only dra-drivers`) checks what the drivers
give a container: `nvidia-smi` in a `gpu.nvidia.com` claim lists the allocated
GPU, and the `dra.cpu` arm of the compiler's fallback template and `single-cpu`
each pin one CPU that the GPU Pod's CPU set no longer has. `nvidia-smi` shows that
the GPU is visible, not that it computes, so a third check runs NVIDIA's vectorAdd
sample (`nvcr.io/nvidia/k8s/cuda-sample:vectoradd-cuda12.5.0-ubuntu22.04`, pinned
by digest) in a `gpu.nvidia.com` claim. It passes when the Pod Succeeded, its log
has `Test PASSED` and no error, and the claim was allocated the device check 1
found in the ResourceSlice. No Kueue is involved.

`scripts/explore_kueue_merged_mapping.sh` submits demo 3's Job after mapping
`gpu.nvidia.com` and `dra.cpu` to one logical resource, once with the GPU free
and once with it held, and records the admission, the charge and the device the
Pod gets. It rewrites `kueue-manager-config` and restarts the controller, so it
runs only by name: `KUEUE_BACKUP_DIR=<empty dir> python3
scripts/run_experiments.py --only kueue-merged-mapping`. It backs up the
ConfigMap and the Deployment there first, restores both on exit, and fails
unless the live ConfigMap data and Deployment spec equal the backups and every
controller Pod is from the original ReplicaSet, Ready, with one holding the
leader lease. It changes nothing if the controller's image cannot be pulled
first, since each controller rollout pulls it again, or if the controller's log
does not hold its "Configuration loaded" entry with the live ConfigMap's
mappings. Kueue writes that entry once at start at log level 1 or higher, and
kubelet can rotate it away from a long-running controller; restarting the
controller logs it again. After the restore, a controller container that is not
the one running before the change is judged by that entry, which must show the
backup's deviceClassMappings.

## 0. Prerequisites: install dra-driver-cpu

The script pulls the dra-driver-cpu v0.3.1 chart by digest, checks the archive's
sha256 (`CHART_SHA256`) and installs or upgrades it from the file with
`helm upgrade --install`. It sets the chart's `kubeletRootDir` to the kubelet's
`--root-dir`, read from kubeadm's flags; with a different value the driver never
registers ("context deadline exceeded"). A rerun keeps the values the release was
installed with, such as `driverConfig.reservedCPUs`. Extra arguments go to `helm upgrade`:

```bash
bash install-dra-driver-cpu.sh --set driverConfig.reservedCPUs=18-19
# or: KUBELET_ROOT_DIR=/custom/path bash install-dra-driver-cpu.sh
```

Also required: Kubernetes 1.36 or newer (1.34 with the `DRAConsumableCapacity`
gate); containerd ≥ 2.0 with NRI and CDI
enabled; kubelet CPUManager policy `none` (dra-driver-cpu is incompatible with
the `static` policy).

## 1. Apply the Kueue configuration + queue

`kueue_device_class_mappings.py` adds both mappings to the live
`kueue-manager-config` and keeps the rest of the configuration. It restarts the
controller only when it changed the ConfigMap, and refuses a DeviceClass that is
already mapped to another name.

```bash
python3 ../../../../scripts/kueue_device_class_mappings.py --apply \
  --map dra.gpu.nvidia.com=gpu.nvidia.com --map dra.cpu=dra.cpu
# feature gates on the deployment args (NOT the ConfigMap), by version:
#   Kueue v0.17.x (the verified environment above):
#     --feature-gates=DRAExtendedResources=true,DynamicResourceAllocation=true
#   Kueue v0.18: no gate for claim quota (KueueDRAIntegration is on by default);
#     KueueDRAIntegrationExtendedResource=true only for DRA-backed extended resources
#   Kueue v0.19 and later: no gate argument
#
# The gates were renamed in v0.18 to avoid colliding with the upstream Kubernetes
# ones. v0.18 turns KueueDRAIntegration on by default and v0.19 also the
# extended-resource gate, so v0.19 needs none: verified on this cluster,
# whose controller runs with only --config and --zap-log-level while
# dra.gpu.nvidia.com and dra.cpu are tracked in ClusterQueue status. Use the line
# matching the Kueue you are running, not the one above the results you are
# reading -- the captured results in results-v0.18.3-20260716/ were produced on
# v0.18.3, later than the v0.17.3 environment this README's header records.
kubectl apply -f 01-namespace-and-queue.yaml
kubectl apply -f 02-resourceclaimtemplates.yaml
```

Run the demos **one at a time** (this node has exactly one GPU and one grouped
CPU device, so concurrent demos contend).

## 2. Demo 1 — CPU DRA under Kueue quota (`exactly`, cascade)

```bash
kubectl apply -f 03-jobs-exactly-cpu.yaml
kubectl -n dra-unified get jobs,pods -w
```
`dra.cpu` nominalQuota=1 → one job admitted, one suspended, then cascade-admitted
on completion — the §V-E cascade, proving the `dra.cpu` mapping is quota-counted.

## 3. Demo 2 — scheduler-level GPU→CPU fallback (`firstAvailable`)

```bash
kubectl apply -f 04-firstavailable-pods.yaml
kubectl get resourceclaim -n dra-unified \
  -o 'custom-columns=NAME:.metadata.name,DEVICE:.status.allocation.devices.results[*].device'
```
Two identical Pods, same claim: **accel-demo-1 → `gpu-0` (K2200), accel-demo-2 →
`cpudevnuma000` (dra.cpu)**. Same spec, the scheduler falls back. Verified 2026-07-09.

## 4. Demo 3 — the boundary: `firstAvailable` under a Kueue queue

```bash
kubectl apply -f 05-firstavailable-job-kueue.yaml
kubectl -n dra-unified get workloads -o wide
```
Kueue does not admit the Job: the claim's alternatives map to two logical resources,
`dra.gpu.nvidia.com` and `dra.cpu`. The Workload stays `QuotaReserved=False` and the
Job stays suspended; Kueue does not admit it on cpu/memory alone. The reason and
message change between Kueue releases; the dated captures are
`docs/experiments/2026-07-09-unified-dra-cpu-integration.md` (v0.17.3) and
`results-v0.18.3-20260716/03-check3-firstavailable-under-kueue.txt` (v0.18.3); the
runs in `results/` record it on v0.21.1.

## Compiler integration

The `accel-first-available` template is the same `firstAvailable` request the
compiler emits for a GPU-primary/CPU-fallback step:

```bash
python -m orbital_mission_compiler.cli render-kueue \
  --input configs/mission_plans/demo_gpu_fallback_fixed.yaml \
  --output-dir out/dra-fallback --dra-fallback --namespace dra-unified
```
This writes two files: `*-kueue.yaml` holds the `exactly` GPU claim and the Job
admitted on it, and `*-scheduler-fallback.yaml` holds the `firstAvailable` claim
for the non-Kueue route. Without `--dra-fallback` the compiler keeps the §V-D
runtime env-var switch (portable default); the flag opts into the
scheduler-level DRA claim. See
`DRA_DEVICE_CLASS` in `src/orbital_mission_compiler/compiler.py`.

## Limitations (honest)

- Kueue does not admit a `firstAvailable` request whose alternatives map to
  different logical resources, so with one Kueue resource per device class the
  GPU-or-CPU fallback is scheduler-level only. Mapping both classes to one resource
  lets Kueue v0.21.1 admit it and charge it once (E17).
- **No FPGA path**: no FPGA DRA driver exists, so FPGA steps keep the legacy
  static-request path; `DRA_DEVICE_CLASS` deliberately omits FPGA.
- dra-driver-cpu is pre-1.0 (v0.3.1 installed by the script above).
- Single-node, single-NUMA host: the CPU pool is one grouped device.

## Teardown

```bash
kubectl delete -f 05-firstavailable-job-kueue.yaml --ignore-not-found
kubectl delete -f 04-firstavailable-pods.yaml --ignore-not-found
kubectl delete -f 03-jobs-exactly-cpu.yaml --ignore-not-found
kubectl delete -f 02-resourceclaimtemplates.yaml -f 01-namespace-and-queue.yaml --ignore-not-found
# The two deviceClassMappings stay in kueue-manager-config. To drop them, delete
# them with `kubectl edit` and restart deployment/kueue-controller-manager.
# optional: helm uninstall dra-driver-cpu -n kube-system
```
